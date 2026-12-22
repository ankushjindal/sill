// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import Foundation
import SillHostCore

/// What `status` says on the control socket (plans/4.2-runner/screen-beta4-plan.md, "Contract notes"). No secret,
/// address or device name in it: any process of this user can read it. Keys a reader does not know it ignores.
struct ScreenStatus: Encodable, Equatable {
    struct Permissions: Encodable, Equatable {
        var screenRecording: Bool
        /// The phone can click and type in every app (ControlPermission: `control` is "all").
        var accessibility: Bool
        /// "all" | "some" | "none". "some": macOS 27.3's "Choose Apps", where the Mac drops what goes to any other app.
        var control: String
        /// The home listener waits for a usable network, which is how a Local Network denial shows (macOS has no
        /// check API; sill:Sources/SillHost/HostStatus.swift:23-24). Darbar Screen has no home listener (H3), so
        /// this stays false; WebRTC's LAN candidates are what would need Local Network.
        var localNetworkLikelyBlocked: Bool
        /// A Screen Recording request was made: the grant reaches ScreenCaptureKit only in a new process
        /// (sill:Sources/SillMenuBar/Permissions.swift:20-22).
        var restartSuggested: Bool
    }

    /// The status line is this object itself, at the top level (Contract notes): `{"t":"status","ok":true,"host",…}`.
    var t = "status"
    var ok = true
    var v = 1
    var pid = Int(getpid())
    var upstream = Upstream.version
    /// The coordinator is up.
    var running: Bool
    var startupError: String?
    /// "off" | "listening" | "portInUse" | "failed" (RemoteStatus.Listener, HostStatus.swift:209-215).
    var door: String
    var port: Int?
    var permissions: Permissions
    /// Devices allowed in (RemoteStatus.paired.count).
    var paired: Int
    /// What is watched now ("Desktop", an app's name, "Test Pattern"), nil when nobody watches.
    var streaming: String?
    var pairingOpen: Bool
    var identityProblem: String?
    /// "up" when the remote door listens (a session can be piped to it), else "down" (Contract v2).
    var host: String
    /// Screen sessions now: peer connections being set up or piping (at most 2).
    var sessions: Int
    // Beyond the contract (the app ignores them):
    /// Devices connected now.
    var connected: Int
    /// Every connected device is away, so the away quality runs (always so through the relay).
    var away: Bool
    /// "starting" | "registering" | "advertising" | "notAdvertised" | "waiting" | "failed": the home listener's state.
    /// Darbar Screen has none (StreamServer's DarbarDoors), so "starting" is the normal value.
    var network: String
    /// "team", "identifier" (no team, DARBAR_SCREEN_KEEPER=dev) or "refused" (no team: pairing and quit are refused):
    /// how the pairing verbs check their caller (CallerCheck).
    var callerCheck: String
}

/// The pairing link for the hub (`offerForHub`): the one place the secret leaves this process.
struct HubOffer: Encodable {
    /// sill://pair?v=1&… (sill:Sources/StreamProtocol/Pairing.swift).
    var url: String
    /// 12 digits.
    var code: String
    var expiresAt: Date
    var port: Int
    var macID: String?
    var upstream = Upstream.version
}

/// A paired phone, for Darbar.app's own list (`devices`). Its name is for that app alone, never in the status.
struct PairedPhone: Encodable {
    /// its key's fingerprint, what `forget` takes
    var id: String
    var name: String
    var pairedAt: Date
    var lastSeen: Date?
}

/// One answer line on the control socket. Every answer carries `t` (the runner reads it) and `ok` (Darbar.app reads it);
/// a failure carries the reason as both `why` and `error`. Shapes (plans/4.2-runner/screen-beta4-plan.md, "Contract notes"):
/// `{"t":"answer","ok":true,"sid","answer"}`, `{"t":"pairing","ok":true,"offer":{…}}`, `{"t":"ok","ok":true}`,
/// `{"t":"ok","ok":true,"removed":N}` (forgetAll, forget), `{"t":"devices","ok":true,"devices":[…]}`,
/// `{"t":"pair","ok":true,"state":"open"|"paired"|"expired"|"stopped"|"closed","name"?}` (pairState; never the code),
/// `{"t":"error","ok":false,"why","error"}`. The status line is
/// `ScreenStatus` itself (`ScreenStatus.line()`).
struct ControlAnswer: Encodable {
    var t: String
    var ok: Bool
    var why: String?
    var error: String?
    var sid: String?
    var answer: String?
    var offer: HubOffer?
    /// Paired devices removed by `forgetAll` or `forget`.
    var removed: Int?
    var devices: [PairedPhone]?
    /// How the pairing that was opened stands, and the phone it paired.
    var state: String?
    var name: String?

    init(t: String, ok: Bool) {
        self.t = t
        self.ok = ok
    }

    static let done = ControlAnswer(t: "ok", ok: true)

    static func failed(_ why: String) -> ControlAnswer {
        var a = ControlAnswer(t: "error", ok: false)
        a.why = why
        a.error = why
        return a
    }

    static func answered(sid: String, sdp: String) -> ControlAnswer {
        var a = ControlAnswer(t: "answer", ok: true)
        a.sid = sid
        a.answer = sdp
        return a
    }

    static func forgot(_ removed: Int) -> ControlAnswer {
        var a = ControlAnswer(t: "ok", ok: true)
        a.removed = removed
        return a
    }

    static func pairing(_ offer: HubOffer) -> ControlAnswer {
        var a = ControlAnswer(t: "pairing", ok: true)
        a.offer = offer
        return a
    }

    static func devices(_ paired: [PairedDeviceSummary]) -> ControlAnswer {
        var a = ControlAnswer(t: "devices", ok: true)
        a.devices = paired.map { PairedPhone(id: $0.id, name: $0.name, pairedAt: $0.pairedAt, lastSeen: $0.lastSeen) }
        return a
    }

    static func pairState(_ pairing: RemoteStatus.Pairing?) -> ControlAnswer {
        var a = ControlAnswer(t: "pair", ok: true)
        switch pairing {
        case .open?: a.state = "open"
        case .paired(let name)?: a.state = "paired"; a.name = name
        case .expired?: a.state = "expired"
        case .stopped?: a.state = "stopped"
        case .closed?, nil: a.state = "closed"
        }
        return a
    }

    /// The line, ending in "\n".
    func line() -> Data { ControlLine.encode(self) }
}

/// One JSON object per line, UTF-8.
enum ControlLine {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static func encode<T: Encodable>(_ value: T) -> Data {
        var data = (try? encoder.encode(value)) ?? Data(#"{"t":"error","ok":false,"why":"couldn’t encode the answer"}"#.utf8)
        data.append(0x0A)
        return data
    }
}

extension ScreenStatus {
    /// The status line, ending in "\n".
    func line() -> Data { ControlLine.encode(self) }

    /// Built from the host's snapshot. Permissions are read fresh each time (a grant can land while it runs).
    static func make(snapshot s: HostStatusSnapshot, hasCoordinator: Bool, startupError: String?, identityProblem: String?,
                     configuredPort: Int, restartSuggested: Bool, screenRecording: Bool, control: ControlPermission.Grant,
                     sessions: Int) -> ScreenStatus {
        let remote = s.remote
        var door = "off"
        var port: Int? = configuredPort
        switch remote?.listener {
        case .listening(let p)?: door = "listening"; port = p
        case .portInUse(let p)?: door = "portInUse"; port = p
        case .failed?: door = "failed"
        case .off?, nil: door = hasCoordinator || startupError == nil ? "off" : "failed"
        }
        var pairingOpen = false
        if case .open? = remote?.pairing { pairingOpen = true }
        var waiting = false
        if case .waiting = s.network { waiting = true }
        let network: String
        switch s.network {
        case .starting: network = "starting"
        case .registering: network = "registering"
        case .advertising: network = "advertising"
        case .notAdvertised: network = "notAdvertised"
        case .waiting: network = "waiting"
        case .failed: network = "failed"
        }
        return ScreenStatus(running: hasCoordinator, startupError: startupError, door: door, port: port,
                            permissions: Permissions(screenRecording: screenRecording, accessibility: control == .all, control: control.rawValue,
                                                     localNetworkLikelyBlocked: waiting, restartSuggested: restartSuggested),
                            paired: remote?.paired.count ?? 0,
                            streaming: s.devices.isEmpty ? nil : s.stream.map(watched),
                            pairingOpen: pairingOpen,
                            identityProblem: identityProblem ?? remote?.identityProblem,
                            host: door == "listening" ? "up" : "down", sessions: sessions,
                            connected: s.devices.count, away: s.away, network: network, callerCheck: CallerCheck.mode)
    }

    /// "Desktop", "Test Pattern", or a window's app: the part of "Safari — Apple Developer" before the dash
    /// (HostStatus.swift:86), so no window title, which can be private, reaches the socket.
    static func watched(_ stream: HostStatusSnapshot.Stream) -> String {
        switch stream.kind {
        case .desktop: return "Desktop"
        case .testPattern: return "Test Pattern"
        case .window:
            let app = stream.title.components(separatedBy: " — ").first?.trimmingCharacters(in: .whitespaces) ?? ""
            return app.isEmpty ? "a window" : app
        }
    }
}
