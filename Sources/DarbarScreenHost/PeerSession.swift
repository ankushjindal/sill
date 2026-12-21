// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Foundation
import Network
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

    let sid: String
    private let port: UInt16
    private let queue: DispatchQueue
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var tcp: NWConnection?
    /// Messages from the phone that came before the TCP side existed.
    private var early: [Data] = []
    private var reply: (@Sendable (Outcome) -> Void)?
    private var answered = false
    private var opened = false
    private var ended = false
    private var paused = false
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
            peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer)) { [weak self] error in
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
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: port, using: .tcp)
        tcp = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }              // on `queue` (the connection's)
            switch state {
            case .ready:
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
        for data in early { sendToMac(data) }
        early = []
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

    /// Queue only. Phone → Mac.
    private func sendToMac(_ data: Data) {
        guard let tcp else { early.append(data); return }
        bytesToMac += UInt64(data.count)
        tcp.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.end("writing to the host: \(error.localizedDescription)")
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
        peer?.delegate = nil
        peer?.close()
        peer = nil
        early = []
        let seconds = Int(Date().timeIntervalSince(began))
        print("Screen session \(sid.prefix(8)) ended after \(seconds) s, \(bytesToMac) bytes to the Mac, \(bytesToPhone) to the phone: \(why).")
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
            dataChannel.delegate = self
            if dataChannel.readyState == .open { channelOpened() }
        }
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
