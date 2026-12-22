// See run.sh.
import Foundation
import Network
import WebRTC

let times = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 200
/// Threads that only take the processor, so that others wait for their turn.
let busy = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 0
for _ in 0..<busy {
    let t = Thread { var x = 1.0; while true { x = (x * 1.0000001).truncatingRemainder(dividingBy: 1e6); if x < 0 { print(x) } } }
    t.qualityOfService = .userInteractive
    t.start()
}
_ = RTCInitializeSSL()
let factory = RTCPeerConnectionFactory()

/// The host's place: everything back as it came.
final class Echo: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "echo")
    init() throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }
    func start() -> UInt16 {
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { up.signal() } }
        listener.newConnectionHandler = { [queue] c in c.start(queue: queue); Echo.pump(c) }
        listener.start(queue: queue)
        up.wait()
        return listener.port!.rawValue
    }
    static func pump(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, done, e in
            if let d, !d.isEmpty { c.send(content: d, completion: .contentProcessed { _ in }) }
            if done || e != nil { c.cancel() } else { pump(c) }
        }
    }
}

/// The phone's side, as build 109: its first bytes go the moment the channel opens.
final class Phone: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    let gathered = DispatchSemaphore(value: 0), answered = DispatchSemaphore(value: 0), opened = DispatchSemaphore(value: 0)
    var pc: RTCPeerConnection!, dc: RTCDataChannel!
    private var sent = false
    func dataChannelDidChangeState(_ d: RTCDataChannel) {
        guard d.readyState == .open, !sent else { return }
        sent = true
        d.sendData(RTCDataBuffer(data: Data(repeating: 7, count: 1471), isBinary: true))
        opened.signal()
    }
    func dataChannel(_ d: RTCDataChannel, didReceiveMessageWith b: RTCDataBuffer) { if b.isBinary { answered.signal() } }
    func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceGatheringState) { if s == .complete { gathered.signal() } }
    func peerConnection(_ p: RTCPeerConnection, didChange s: RTCSignalingState) {}
    func peerConnection(_ p: RTCPeerConnection, didAdd s: RTCMediaStream) {}
    func peerConnection(_ p: RTCPeerConnection, didRemove s: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ p: RTCPeerConnection) {}
    func peerConnection(_ p: RTCPeerConnection, didChange s: RTCIceConnectionState) {}
    func peerConnection(_ p: RTCPeerConnection, didGenerate c: RTCIceCandidate) {}
    func peerConnection(_ p: RTCPeerConnection, didRemove c: [RTCIceCandidate]) {}
    func peerConnection(_ p: RTCPeerConnection, didOpen d: RTCDataChannel) {}
}

let echo = try Echo(), port = echo.start()
let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
var lost = 0, never = 0
for i in 1...times {
    let phone = Phone(), config = RTCConfiguration()
    config.sdpSemantics = .unifiedPlan
    phone.pc = factory.peerConnection(with: config, constraints: none, delegate: phone)!
    phone.dc = phone.pc.dataChannel(forLabel: "sill", configuration: RTCDataChannelConfiguration())!
    phone.dc.delegate = phone
    phone.pc.offer(for: none) { sdp, _ in if let sdp { phone.pc.setLocalDescription(sdp) { _ in } } }
    guard phone.gathered.wait(timeout: .now() + 5) == .success else { never += 1; continue }
    let mac = PeerSession(sid: String(format: "%032d", i), port: port)
    mac.start(factory: factory, offer: phone.pc.localDescription!.sdp, iceServers: []) { out in
        if case .answer(let s) = out { phone.pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: s)) { _ in } }
    }
    if phone.opened.wait(timeout: .now() + 8) != .success { never += 1 }
    else if phone.answered.wait(timeout: .now() + 3) != .success { lost += 1 }
    mac.end("test over")
    phone.dc.delegate = nil; phone.pc.close()
}
print("RESULT \(times) sessions, \(busy) busy threads: \(lost) lost the first message, \(never) never opened")
exit(lost == 0 && never == 0 ? 0 : 1)
