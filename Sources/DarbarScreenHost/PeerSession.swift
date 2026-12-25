// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Foundation
import Network
import SillHostCore
import WebRTC

/// One Screen session, phone to Mac, direct (plans/4.2-runner/screen-beta4-plan.md, "Contract v2"): the answering side
/// of a WebRTC peer connection whose one data channel, `sill` (ordered, reliable, binary), carries Sill's own TLS
/// stream unchanged. When the channel opens, a TCP connection to this Mac's remote door (127.0.0.1:7455) opens and the
/// two are piped byte for byte. Nothing here parses or sees inside Sill's TLS; the host admits the connection as a relay
/// on this Mac (sill:Sources/SillHost/OriginPolicy.swift:56-60), so pairing and TLS decide who gets in, exactly as for
/// any other device.
///
/// Signalling is non-trickle: the answer goes back once ICE gathering is complete (or after `gatherWait`, with what
/// was gathered), so the runner's one request gets one reply.
///
/// Threading: every state change runs on `queue`. WebRTC calls the delegates on its own signalling thread; they hop
/// here at once. The WebRTC API names used are those of the 159.0.0 headers (RTCPeerConnection.h, RTCDataChannel.h,
/// RTCPeerConnectionFactory.h, RTCConfiguration.h, RTCIceServer.h, RTCSessionDescription.h, RTCMediaConstraints.h).
final class PeerSession: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case answer(String)
        case failed(String)
    }

    static let channelLabel = "sill"
    /// Stop reading the TCP side while the channel holds more than this (Contract v2), and read again below `resumeBelow`.
    static let pauseAbove: UInt64 = 4 * 1024 * 1024
    static let resumeBelow: UInt64 = 1024 * 1024
    /// Longest wait for ICE gathering before answering with what there is (the runner gives the host 10 s).
    static let gatherWait: Double = 6
    /// A peer connection whose channel has not opened this long after the answer is dropped (Contract v2: 30 s).
    static let openWait: Double = 30
    /// One read from the TCP side, one data channel message: well under SCTP's message limit.
    static let readChunk = 64 * 1024
    /// Phone → Mac bounds (review L4). A data channel can't be paused from this side, so past these the session ends:
    /// bytes handed to the TCP side and not yet taken, and bytes held before the TCP side exists.
    static let maxPendingToMac: UInt64 = 4 * 1024 * 1024
    static let maxEarly = 256 * 1024
    /// No byte either way this long, once the channel is open, ends the session; so does its whole length passing
    /// `longest` (the plan's 120 s and 12 h). Sill's own link keepalives count as bytes, so only a dead link idles.
    static let idleLimit: Double = 120
    static let longest: Double = 12 * 60 * 60
    static let watchEvery: Double = 10

    let sid: String
    private let port: UInt16
    private let queue: DispatchQueue
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var tcp: NWConnection?
    /// Messages from the phone that came before the TCP side existed, and their size.
    private var early: [Data] = []
    private var earlyBytes = 0
    /// Phone → Mac bytes given to `tcp.send` whose completion has not come yet.
    private var pendingToMac: UInt64 = 0
    /// When a byte last moved either way (uptime, ns).
    private var lastByteAt = DispatchTime.now().uptimeNanoseconds
    private var reply: (@Sendable (Outcome) -> Void)?
    private var answered = false
    private var opened = false
    private var ended = false
    private var paused = false
    /// The kinds of address the link runs over ("host–host", "srflx–relay"): never an address.
    private var path = "?"
    private var bytesToMac: UInt64 = 0
    private var bytesToPhone: UInt64 = 0
    private let began = Date()
    /// Called once, on `queue`, when the session is over (with why).
    var onEnd: (@Sendable (PeerSession, String) -> Void)?

    init(sid: String, port: UInt16) {
        self.sid = sid
        self.port = port
        queue = DispatchQueue(label: "com.chartmath.darbar.screen.session")
        super.init()
    }

    /// Makes the peer connection, takes the phone's offer and answers through `reply` (once, on `queue`).
    func start(factory: RTCPeerConnectionFactory, offer: String, iceServers: [RTCIceServer],
               reply: @escaping @Sendable (Outcome) -> Void) {
        queue.async { [self] in
            self.reply = reply
            let config = RTCConfiguration()
            config.iceServers = iceServers
            config.sdpSemantics = .unifiedPlan
            config.continualGatheringPolicy = .gatherOnce
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
                end("WebRTC couldn’t make a peer connection")
                return
            }
            self.peer = peer
            // Review L8: never let the phone's offer point this Mac's ICE checks at itself.
            let (cleaned, dropped) = Self.withoutLocalCandidates(offer)
            if dropped > 0 { print("Screen session \(sid.prefix(8)): dropped \(dropped) loopback, link-local, unspecified or named candidate\(dropped == 1 ? "" : "s") from the offer.") }
            peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: cleaned)) { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    if let error { self.end("the phone’s offer was refused: \(error.localizedDescription)"); return }
                    self.makeAnswer(peer, constraints)
                }
            }
        }
    }

    /// Queue only.
    private func makeAnswer(_ peer: RTCPeerConnection, _ constraints: RTCMediaConstraints) {
        guard !ended else { return }
        peer.answer(for: constraints) { [weak self] sdp, error in
            guard let self else { return }
            self.queue.async {
                guard !self.ended else { return }
                guard let sdp, error == nil else {
                    self.end("WebRTC couldn’t make an answer: \(error?.localizedDescription ?? "no description")")
                    return
                }
                peer.setLocalDescription(sdp) { [weak self] error in
                    guard let self else { return }
                    self.queue.async {
                        if let error { self.end("the answer was refused: \(error.localizedDescription)"); return }
                        self.waitForGathering()
                    }
                }
            }
        }
    }

    /// Queue only. Answers now when gathering is complete, else when the delegate says so or `gatherWait` runs out.
    private func waitForGathering() {
        guard let peer, !ended else { return }
        if peer.iceGatheringState == .complete { sendAnswer(); return }
        queue.asyncAfter(deadline: .now() + Self.gatherWait) { [weak self] in self?.sendAnswer() }
    }

    /// Queue only. The local description, with every candidate gathered so far in it.
    private func sendAnswer() {
        guard !answered, !ended, let peer else { return }
        guard let sdp = peer.localDescription?.sdp, !sdp.isEmpty else {
            end("no local description to answer with")
            return
        }
        answered = true
        reply?(.answer(sdp))
        reply = nil
        queue.asyncAfter(deadline: .now() + Self.openWait) { [weak self] in
            guard let self, !self.opened else { return }
            self.end("the data channel didn’t open within \(Int(Self.openWait)) s")
        }
    }

    /// Queue only. The channel is open: dial the remote door, and pipe.
    private func channelOpened() {
        guard !opened, !ended, let port = NWEndpoint.Port(rawValue: port) else { return }
        opened = true
        print("Screen session \(sid.prefix(8)) open after \(Int(Date().timeIntervalSince(began) * 1000)) ms, \(path).")
        // Its first byte is the phone's TLS hello, and comes at once: said when it does not.
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.ended, self.bytesToMac == 0, self.early.isEmpty else { return }
            print("Screen session \(self.sid.prefix(8)): open for 3 s, and nothing from the phone yet (\(self.path)).")
        }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: port, using: .tcp)
        tcp = connection
        // The door counts what this phone owes on its own, not on 127.0.0.1, which every phone comes from (RelayLinks)
        RelayLinks.shared.dials(linkName)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }              // on `queue` (the connection's)
            switch state {
            case .ready:
                let from = Self.localPort(of: connection)
                RelayLinks.shared.connected(self.linkName, port: from)
                if from == nil { print("Screen session \(self.linkName): the system doesn’t say its local port, so the door takes any unknown one on 127.0.0.1 for it.") }
                self.readTCP()
            case .failed(let error):
                self.end("couldn’t reach the host at 127.0.0.1:\(self.port) (\(error.localizedDescription))")
            case .waiting(let error):
                self.end("couldn’t reach the host at 127.0.0.1:\(self.port) (\(error.localizedDescription))")
            case .cancelled:
                self.end("the host's connection closed")
            default:
                break
            }
        }
        connection.start(queue: queue)
        let held = early
        early = []
        earlyBytes = 0
        for data in held { sendToMac(data) }
        // To the phone: this side listens. A text message; the stream's own are binary (an older phone ignores it).
        _ = channel?.sendData(RTCDataBuffer(data: Data("ready".utf8), isBinary: false))
        lastByteAt = DispatchTime.now().uptimeNanoseconds
        watch()
    }

    /// This session as the door knows it: the start of its id, which the log has too.
    private var linkName: String { String(sid.prefix(8)) }

    /// The port this side of a connected TCP connection has.
    private static func localPort(of c: NWConnection) -> UInt16? {
        guard case .hostPort(_, let port)? = c.currentPath?.localEndpoint else { return nil }
        return port.rawValue
    }

    /// Queue only. Every `watchEvery` seconds while the session lasts: the idle limit and the longest session.
    private func watch() {
        queue.asyncAfter(deadline: .now() + Self.watchEvery) { [weak self] in
            guard let self, !self.ended else { return }
            let idle = Double(DispatchTime.now().uptimeNanoseconds &- self.lastByteAt) / 1_000_000_000
            if idle >= Self.idleLimit {
                self.finish("idle: no byte either way for \(Int(Self.idleLimit)) s")
            } else if Date().timeIntervalSince(self.began) >= Self.longest {
                self.finish("the longest session (\(Int(Self.longest / 3600)) h) ran out")
            } else {
                self.watch()
            }
        }
    }

    /// Queue only. Mac → phone, one read at a time, paused while the channel is backed up.
    private func readTCP() {
        guard let tcp, !ended else { return }
        if let channel, channel.bufferedAmount > Self.pauseAbove {
            if !paused { paused = true; recheckBackpressure() }
            return
        }
        tcp.receive(minimumIncompleteLength: 1, maximumLength: Self.readChunk) { [weak self] data, _, isComplete, error in
            guard let self, !self.ended else { return }
            if let data, !data.isEmpty {
                guard let channel = self.channel, channel.sendData(RTCDataBuffer(data: data, isBinary: true)) else {
                    self.end("the data channel refused a message")
                    return
                }
                self.bytesToPhone += UInt64(data.count)
                self.lastByteAt = DispatchTime.now().uptimeNanoseconds
            }
            if isComplete { self.end("the host closed the connection"); return }
            if let error { self.end("reading from the host: \(error.localizedDescription)"); return }
            self.readTCP()
        }
    }

    /// Queue only. While paused, look again every 50 ms as well as on the channel's own callback.
    private func recheckBackpressure() {
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.paused, !self.ended else { return }
            self.resumeIfDrained()
            if self.paused { self.recheckBackpressure() }
        }
    }

    /// Queue only.
    private func resumeIfDrained() {
        guard paused, let channel, channel.bufferedAmount < Self.resumeBelow else { return }
        paused = false
        readTCP()
    }

    /// Queue only. Phone → Mac. Bounded (review L4): the channel can't be told to wait, so a phone that sends faster
    /// than the host reads, or a lot before the TCP side is up, ends the session instead of growing this process.
    private func sendToMac(_ data: Data) {
        guard !ended else { return }
        lastByteAt = DispatchTime.now().uptimeNanoseconds
        guard let tcp else {
            earlyBytes += data.count
            guard earlyBytes <= Self.maxEarly else {
                finish("the phone sent over \(Self.maxEarly / 1024) KiB before the host’s connection was up")
                return
            }
            early.append(data)
            return
        }
        let size = UInt64(data.count)
        pendingToMac += size
        guard pendingToMac <= Self.maxPendingToMac else {
            finish("the phone sent faster than the host reads (over \(Self.maxPendingToMac / 1024 / 1024) MiB waiting)")
            return
        }
        bytesToMac += size
        // The completion comes on the connection's queue, which is `queue` (channelOpened).
        tcp.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.pendingToMac -= min(self.pendingToMac, size)
            if let error { self.finish("writing to the host: \(error.localizedDescription)") }
        })
    }

    /// Closes everything, once: the channel, the TCP side, the peer connection. A session that never answered answers
    /// with the reason. One log line: the session's start of id, how long, bytes each way, why. Never SDP or addresses.
    func end(_ why: String) {
        queue.async { [self] in finish(why) }
    }

    private func finish(_ why: String) {
        guard !ended else { return }
        ended = true
        if !answered { reply?(.failed(why)); reply = nil }
        channel?.delegate = nil
        channel?.close()
        channel = nil
        tcp?.stateUpdateHandler = nil
        tcp?.cancel()
        tcp = nil
        RelayLinks.shared.ended(linkName)
        peer?.delegate = nil
        peer?.close()
        peer = nil
        early = []
        earlyBytes = 0
        let seconds = Int(Date().timeIntervalSince(began))
        print("Screen session \(sid.prefix(8)) ended after \(seconds) s, \(bytesToMac) bytes to the Mac, \(bytesToPhone) to the phone, \(path): \(why).")
        onEnd?(self, why)
        onEnd = nil
    }

    // MARK: RTCPeerConnectionDelegate (called on WebRTC's signalling thread)

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        guard newState == .failed || newState == .closed else { return }
        let words = newState == .failed ? "the connection to the phone failed" : "the connection to the phone closed"
        end(words)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        queue.async { [self] in sendAnswer() }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        queue.async { [self] in
            guard !ended, channel == nil, dataChannel.label == Self.channelLabel else {
                dataChannel.close()                         // a second channel, or one not ours
                return
            }
            channel = dataChannel
            if dataChannel.readyState == .open { channelOpened() }
        }
        // Set here, on WebRTC's own thread, not on the queue a moment later: a message that comes while there is no
        // delegate is dropped, and the phone's first one (its TLS hello) comes with the channel. Lost, both sides waited
        // until they gave up (Ankush, 22 Dec 2:31 PM IST: "0 bytes to the Mac" for 12 s). After the block above, so its
        // messages find `channel` set. The phone also waits for "ready" (channelOpened).
        dataChannel.delegate = self
    }

    /// WebRTC chose a pair of addresses, or another one: its kinds for the log.
    func peerConnection(_ peerConnection: RTCPeerConnection, didChangeLocalCandidate local: RTCIceCandidate,
                        remoteCandidate remote: RTCIceCandidate, lastReceivedMs lastDataReceivedMs: Int32, changeReason reason: String) {
        let kinds = Self.kind(local.sdp) + "–" + Self.kind(remote.sdp)
        queue.async { [self] in
            guard !ended, path != kinds else { return }
            if opened { print("Screen session \(sid.prefix(8)): now over \(kinds) (it was \(path)).") }
            path = kinds
        }
    }

    /// "… typ srflx raddr …" → "srflx"
    private static func kind(_ sdp: String) -> String {
        let w = sdp.split(separator: " ")
        guard let i = w.firstIndex(of: "typ"), i + 1 < w.count else { return "?" }
        return String(w[i + 1])
    }

    // MARK: RTCDataChannelDelegate

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        queue.async { [self] in
            guard dataChannel === channel else { return }
            switch state {
            case .open: channelOpened()
            case .closing, .closed: finish("the phone closed the channel")
            default: break
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        queue.async { [self] in
            guard dataChannel === channel, !ended else { return }
            sendToMac(data)
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didChangeBufferedAmount amount: UInt64) {
        queue.async { [self] in resumeIfDrained() }
    }

    // MARK: The offer's candidates (review L8)

    /// The offer without the `a=candidate` lines whose address is loopback, link-local, unspecified or multicast, or is
    /// not an IP literal at all (an mDNS name could resolve to anything; ScreenKit's native WebRTC sends none), so the
    /// phone can't aim this Mac's connectivity checks at the Mac's own ports. A malformed candidate line goes too.
    /// Lines are split on any line end ("\r\n" is one Character) and joined with SDP's "\r\n".
    static func withoutLocalCandidates(_ sdp: String) -> (sdp: String, dropped: Int) {
        var kept: [Substring] = []
        var dropped = 0
        for line in sdp.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("a=candidate:"), !usableCandidate(line) {
                dropped += 1
                continue
            }
            kept.append(line)
        }
        return (kept.joined(separator: "\r\n"), dropped)
    }

    /// `a=candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type> …` (RFC 8839 §5.1).
    static func usableCandidate(_ line: Substring) -> Bool {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 8, fields[6] == "typ" else { return false }
        return usableAddress(String(fields[4]))
    }

    /// An IPv4 or IPv6 literal (a zone after "%" ignored) that is not loopback, link-local, unspecified or multicast,
    /// IPv4-mapped and -compatible IPv6 judged by their IPv4 part.
    static func usableAddress(_ text: String) -> Bool {
        let host = String(text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return usableIPv4(withUnsafeBytes(of: v4) { Array($0) })
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { Array($0) }
        guard b.count == 16 else { return false }
        if b[0..<10].allSatisfy({ $0 == 0 }) && ((b[10] == 0xff && b[11] == 0xff) || (b[10] == 0 && b[11] == 0)) {
            if b[10] == 0 && b[11..<15].allSatisfy({ $0 == 0 }) { return false }       // :: and ::1 (and ::0.0.0.x)
            return usableIPv4(Array(b[12..<16]))
        }
        if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return false }                    // fe80::/10, link-local
        if b[0] == 0xff { return false }                                            // multicast
        return true
    }

    static func usableIPv4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        if b[0] == 0 || b[0] == 127 { return false }                                // 0.0.0.0/8, loopback
        if b[0] == 169 && b[1] == 254 { return false }                              // link-local
        if b[0] >= 224 { return false }                                             // multicast, reserved, broadcast
        return true
    }

    // MARK: ICE servers

    /// The `iceServers` the runner passes on from brahma, in the W3C shape (`urls` a string or a list, `username`,
    /// `credential`). Only stun:, turn: and turns: URLs. None given: Cloudflare's STUN (Contract v2: always there).
    static func iceServers(_ value: Any?) -> [RTCIceServer] {
        var list: [[String: Any]] = []
        if let many = value as? [[String: Any]] { list = many } else if let one = value as? [String: Any] { list = [one] }
        var servers: [RTCIceServer] = []
        for entry in list {
            var urls: [String] = []
            if let many = entry["urls"] as? [String] { urls = many } else if let one = entry["urls"] as? String { urls = [one] }
            let kept = urls.filter { $0.hasPrefix("stun:") || $0.hasPrefix("turn:") || $0.hasPrefix("turns:") }
            guard !kept.isEmpty else { continue }
            servers.append(RTCIceServer(urlStrings: kept, username: entry["username"] as? String,
                                        credential: entry["credential"] as? String))
        }
        if servers.isEmpty { servers = [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])] }
        return servers
    }
}
