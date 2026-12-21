// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
import AppKit
import ApplicationServices
import CoreGraphics
import Observation
import Security
import SillHostCore
import StreamProtocol
import WebRTC

/// The host for Darbar Screen, wired the way Sill.app wires its own (sill:Sources/SillMenuBar/AppModel.swift:131-189),
/// minus the updater (Darbar.app's update carries the engine), the menu bar item and Settings. It also answers the
/// control socket (`handle`): the phone's WebRTC offers, which become `PeerSession`s piped to the remote door, the
/// status, and our three small windows: Pair, Permissions, Devices.
///
/// Main actor. Never `MainActor.assumeIsolated` in anything the core calls back into (sill:CLAUDE.md): the core's
/// callbacks here (offers, settings, observation) already arrive on the main actor.
@MainActor
final class ScreenHost {
    private(set) var coordinator: StreamCoordinator?
    /// The coordinator could not be created (the listener refused its parameters). The process keeps running so
    /// the status channel can say why.
    private(set) var startupError: String?
    private(set) var config = ScreenDefaults.config()
    /// A Screen Recording request was made in this run: a grant takes effect only in a new process.
    private(set) var restartSuggested = false
    /// Made before the coordinator, so the status can say why there is no identity while it starts.
    private var madeRemote: RemoteAccess?
    var remote: RemoteAccess? { coordinator?.remote ?? madeRemote }

    private var pairWindow: PairWindowController?
    private var permissionsWindow: PermissionsWindowController?
    private var devicesWindow: DevicesWindowController?

    /// Screen sessions by sid (Contract v2: at most `maxSessions`).
    private var sessions: [String: PeerSession] = [:]
    static let maxSessions = 2
    /// One factory for the life of the process, made at the first offer.
    private lazy var factory: RTCPeerConnectionFactory = {
        _ = RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()
    /// Screen Recording as last seen, for the exit that lets a grant take effect (`watchGrant`).
    private var screenRecordingAtStart = CGPreflightScreenCaptureAccess()

    /// Connections that asked for `status` with `watch` and get a fresh line on each change.
    private var watchers: [ObjectIdentifier: ControlClient] = [:]
    private var lastPushed: Data?
    private var pushTimer: Timer?

    /// `offerForHub` calls waiting for the host's offer (it waits up to 3 s for the door's port and addresses,
    /// sill:Sources/SillHost/RemoteAccess.swift:835-874).
    private struct HubWaiter {
        let id: UUID
        let client: ControlClient
        let timeout: Task<Void, Never>
    }
    private var hubWaiters: [HubWaiter] = []
    static let hubWait: Double = 10

    private enum NapHold { case none, connected, remote }
    private var napActivity: NSObjectProtocol?
    private var napHold = NapHold.none

    /// Inside Darbar Screen.app, not the bare .build binary.
    static let bundled = Bundle.main.bundleURL.pathExtension == "app"
    /// The keychain-access-groups suffix our provisioning profile names (sill.md §2, Keychain).
    static let accessGroupSuffix = ".com.chartmath.darbar.screen"

    // MARK: Start

    /// Starts the host under the AppKit loop that is already running, asking for no permission at launch
    /// (promptForPermissions false: no Accessibility alert, no window list before Screen Recording;
    /// sill:Sources/SillHost/StreamCoordinator.swift:841-846). Never exits on an error.
    func start() {
        // The lock notifications: the ask rule's second witness that this Mac is locked (AppModel.swift:136-138).
        SessionLock.shared.watchNotifications()
        watchGrant()
        Task { @MainActor in
            do {
                // The identity before the coordinator: its TXT record and the TLS home door use it (AppModel.swift:141-145).
                let remote = makeRemoteAccess()
                madeRemote = remote
                // Require pairing as the identity store keeps it, never from defaults or arguments (AppModel.swift:282-294).
                config.requirePairing = remote.storedRequirePairing()
                // testHooks false: no SILL_TEST_… hook about who gets in (StreamCoordinator.swift:395-402).
                // hostVersion: the upstream version, never Darbar's (Upstream.swift).
                let c = try StreamCoordinator(config: config, synthetic: false, appKitLoop: true, remote: remote,
                                              homePairing: true, testHooks: false, hostVersion: Upstream.version)
                c.keepRunningOnListenerFailure()            // StreamCoordinator.swift:1074-1080; call before start
                coordinator = c
                // A device's change lands on our config, as Sill.app lays it over its settings (AppModel.swift:164-167),
                // but kept for this run only, and never turning on private API or peer-to-peer Wi-Fi.
                c.onDeviceSettingsChange = { [weak self] change, away in
                    guard let self else { return ScreenDefaults.config() }
                    var next = away ? self.config.applyingAway(change) : self.config.applying(change)
                    next.virtualDisplay = self.config.virtualDisplay
                    next.directWireless = false
                    self.config = next
                    return next
                }
                observe()
                await c.start(preselect: nil, promptForPermissions: false)
                Stats.shared.startPrinting()
                let door: String = config.remoteAccess ? "on, port \(config.remotePort)" : "off"
                let scale: String = config.awayCaptureScale >= 1.5 ? "Retina" : "points"
                let check: String = CallerCheck.ownTeam == nil ? "identifier only (no team: a test build)" : "team and identifier"
                print("Darbar Screen (Sill \(Upstream.version)) running from \(Bundle.main.bundlePath); remote door \(door); away quality \(HostConfig.mbps(config.awayBitrate)) Mbps at \(scale); pairing callers checked by \(check).")
            } catch {
                startupError = "\(error)"
                print("Darbar Screen couldn’t start: \(error)")
            }
            statusChanged()
        }
    }

    /// The Mac's identity and trust list (AppModel.swift:217-230, 235-260): the data-protection keychain under our
    /// access group when this copy holds the entitlement (a Developer ID build with its provisioning profile), else
    /// the login keychain. The bare .build binary keeps them in memory: its ad hoc signature changes with every
    /// build, and the login keychain would ask about it each time.
    private func makeRemoteAccess() -> RemoteAccess {
        let store: IdentityStore
        if let group = Self.entitledKeychainAccessGroup() {
            print("Remote access: the identity is in the data-protection keychain (access group \(group)).")
            store = KeychainIdentityStore(accessGroup: group)
        } else if Self.bundled {
            print("Remote access: the identity is in the login keychain (no keychain-access-groups entitlement: a build without our provisioning profile).")
            store = KeychainIdentityStore()
        } else {
            print("Remote access: the identity is in memory (the bare binary, not Darbar Screen.app); pairings last this run only.")
            store = MemoryIdentityStore()
        }
        let remote = RemoteAccess(store: store)
        if let problem = remote.identityProblem { print("Remote access unavailable: \(problem)") }
        remote.onPairingOffer = { [weak self] offer in self?.offered(offer) }
        return remote
    }

    /// The keychain-access-groups entitlement this binary holds, from its own signature: the group ending in our
    /// suffix, else the first (as AppModel.swift:267-275 does for Sill's suffix). Nil without a profile.
    static func entitledKeychainAccessGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) else { return nil }
        if let groups = value as? [String], !groups.isEmpty {
            return groups.first { $0.hasSuffix(accessGroupSuffix) } ?? groups.first
        }
        if let group = value as? String, !group.isEmpty { return group }
        return nil
    }

    // MARK: Status

    var snapshot: HostStatusSnapshot { coordinator?.status.snapshot ?? HostStatusSnapshot() }

    func currentStatus() -> ScreenStatus {
        ScreenStatus.make(snapshot: snapshot, hasCoordinator: coordinator != nil, startupError: startupError,
                          identityProblem: remote?.identityProblem, configuredPort: config.remotePort,
                          restartSuggested: restartSuggested, screenRecording: CGPreflightScreenCaptureAccess(),
                          accessibility: AXIsProcessTrusted(), sessions: sessions.count)
    }

    /// Re-reads after every change of the host's snapshot: observation fires once, before the change lands, so
    /// each change hops to the next main-actor turn and re-arms (AppModel.swift:376-386).
    private func observe() {
        withObservationTracking {
            _ = coordinator?.status.snapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.statusChanged()
                self?.observe()
            }
        }
    }

    private func statusChanged() {
        let s = snapshot
        pairWindow?.follow(s.remote?.pairing)
        devicesWindow?.refresh()
        permissionsWindow?.refresh()
        holdAppNapOff(devices: s.devices.count, remote: s.remoteDeviceCount)
        pushStatus()
    }

    /// A fresh status line to every watcher, when it says something new.
    private func pushStatus() {
        guard !watchers.isEmpty else { lastPushed = nil; return }
        let line = currentStatus().line()
        guard line != lastPushed else { return }
        lastPushed = line
        for client in watchers.values { client.send(line) }
    }

    /// Permissions change with no event from the host: while anyone watches, look every 2 s.
    private func updatePushTimer() {
        if watchers.isEmpty {
            pushTimer?.invalidate()
            pushTimer = nil
        } else if pushTimer == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pushStatus() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pushTimer = timer
        }
    }

    /// App Nap would coalesce this windowless app's timers, among them the link keepalives, so while a device is
    /// connected the host holds a latency-critical activity; from away (every relay session) also one that keeps the
    /// Mac from idle sleep, since nobody could wake it. As AppModel.swift:432-460.
    private func holdAppNapOff(devices: Int, remote: Int) {
        let want: NapHold = remote > 0 ? .remote : (devices > 0 ? .connected : .none)
        guard want != napHold else { return }
        if let activity = napActivity {
            ProcessInfo.processInfo.endActivity(activity)
            napActivity = nil
        }
        napHold = want
        switch want {
        case .remote:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                                reason: "Darbar Screen is serving a device connected from away")
        case .connected:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                reason: "Darbar Screen is serving a connected device")
        case .none:
            break
        }
    }

    // MARK: The status channel

    /// One request line: from the runner (`offer`, `status`) or Darbar.app (`status` and the window verbs). The verb is
    /// `t` (Contract v2) or `verb` (Darbar.app's first contract); both name the same verbs. See CallerCheck for the
    /// verbs that check who asks.
    func handle(_ client: ControlClient, _ line: Data) {
        guard let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let verb = (request["t"] as? String) ?? (request["verb"] as? String) else {
            client.send(ControlAnswer.failed("A request is one JSON object with a \"t\".").line())
            return
        }
        switch verb {
        case "offer":
            takeOffer(client, request)
        case "status":
            client.send(currentStatus().line())
            if request["watch"] as? Bool == true {
                watchers[ObjectIdentifier(client)] = client
                updatePushTimer()
            }
        case "requestScreenRecording":
            requestScreenRecording()
            client.send(ControlAnswer.done.line())
        case "requestAccessibility":
            requestAccessibility()
            client.send(ControlAnswer.done.line())
        case "showPermissions":
            showPermissions()
            client.send(ControlAnswer.done.line())
        case "showDevices":
            showDevices()
            client.send(ControlAnswer.done.line())
        case "showPairing":
            guard client.trusted else { return refuse(client, verb) }
            client.send((openPairing().map(ControlAnswer.failed) ?? ControlAnswer.done).line())
        case "offerForHub":
            guard client.trusted else { return refuse(client, verb) }
            offerForHub(client)
        case "quit":
            guard client.trusted else { return refuse(client, verb) }
            client.send(ControlAnswer.done.line())
            print("Quit asked for on the control socket (pid \(client.pid)).")
            terminateSoon()
        default:
            client.send(ControlAnswer.failed("Darbar Screen doesn’t know \"\(verb)\".").line())
        }
    }

    // MARK: Sessions (Contract v2)

    /// `{"t":"offer","sid","offer","iceServers"}` from the runner: a new PeerSession answers it, and its data channel is
    /// piped to the remote door. The answer, or why not, goes back on this connection as one line.
    private func takeOffer(_ client: ControlClient, _ request: [String: Any]) {
        guard let sid = request["sid"] as? String, Self.validSID(sid),
              let offer = request["offer"] as? String, !offer.isEmpty else {
            client.send(ControlAnswer.failed("An offer needs a sid (hex) and an offer (SDP).").line())
            return
        }
        guard sessions[sid] == nil else {
            client.send(ControlAnswer.failed("Session \(sid.prefix(8)) is already open.").line())
            return
        }
        guard sessions.count < Self.maxSessions else {
            client.send(ControlAnswer.failed("This Mac already has \(Self.maxSessions) Screen sessions.").line())
            return
        }
        let s = snapshot
        guard coordinator != nil, case .listening(let port)? = s.remote?.listener, let doorPort = UInt16(exactly: port) else {
            client.send(ControlAnswer.failed("The host is down: \(startupError ?? "its remote door isn’t listening").").line())
            return
        }
        let session = PeerSession(sid: sid, port: doorPort)
        session.onEnd = { [weak self] ended, _ in
            guard let host = self else { return }
            Task { @MainActor in host.sessionEnded(ended) }
        }
        sessions[sid] = session
        print("Screen session \(sid.prefix(8)): an offer from pid \(client.pid); answering.")
        session.start(factory: factory, offer: offer, iceServers: PeerSession.iceServers(request["iceServers"])) { outcome in
            switch outcome {
            case .answer(let sdp): client.send(ControlAnswer.answered(sid: sid, sdp: sdp).line())
            case .failed(let why): client.send(ControlAnswer.failed(why).line())
            }
        }
        statusChanged()
    }

    private func sessionEnded(_ session: PeerSession) {
        guard sessions[session.sid] === session else { return }
        sessions[session.sid] = nil
        statusChanged()
    }

    /// brahma mints 32 hex characters; take 8 to 64 of [0-9a-f].
    static func validSID(_ sid: String) -> Bool {
        (8...64).contains(sid.count) && sid.allSatisfy { $0.isHexDigit }
    }

    /// A Screen Recording grant reaches ScreenCaptureKit only in a new process (sill:Sources/SillMenuBar/Permissions.swift:
    /// 20-22). When one lands while this runs, exit 0 (when no session pipes): the keeper starts Darbar Screen again in
    /// about a second (plans/4.2-runner/screen-beta4-plan.md, "Who keeps the host", item 2).
    private func watchGrant() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.screenRecordingAtStart, self.sessions.isEmpty, CGPreflightScreenCaptureAccess() else { return }
                self.screenRecordingAtStart = true
                print("Screen Recording was allowed: restarting so it takes effect.")
                self.terminateSoon()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    func closed(_ client: ControlClient) {
        let key = ObjectIdentifier(client)
        if watchers.removeValue(forKey: key) != nil { updatePushTimer() }
        hubWaiters.removeAll { waiter in
            guard waiter.client === client else { return false }
            waiter.timeout.cancel()
            return true
        }
    }

    private func refuse(_ client: ControlClient, _ verb: String) {
        print("Refused \(verb) from pid \(client.pid): its code signature isn’t Darbar.app’s (\(CallerCheck.mode) check).")
        client.send(ControlAnswer.failed("Only Darbar.app may ask for \(verb).").line())
    }

    // MARK: Pairing

    /// Opens a pairing window on this Mac (5 minutes, one device), or brings the open one back with its code; the
    /// offer arrives in `offered` (RemoteAccess.swift:331-341). Nil when asked; otherwise why not.
    @discardableResult
    func openPairing() -> String? {
        guard let remote = coordinator?.remote else { return startupError ?? "Darbar Screen is still starting." }
        guard remote.identity != nil else { return "No identity: \(remote.identityProblem ?? "the keychain failed")." }
        remote.openPairing(requestedBy: nil)
        return nil
    }

    /// The pairing link for the hub, which carries it to the owner's phone (sill.md §3, "Pairing by a link the hub
    /// carries"; rules 1-4). It opens the same window as `showPairing`, so the person at the Mac sees a code and can
    /// cancel it. The link and the code go only into this one answer, never into a log line.
    private func offerForHub(_ client: ControlClient) {
        if let problem = openPairing() {
            client.send(ControlAnswer.failed(problem).line())
            return
        }
        let id = UUID()
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.hubWait))
            guard !Task.isCancelled, let self else { return }
            guard let i = self.hubWaiters.firstIndex(where: { $0.id == id }) else { return }
            let waiter = self.hubWaiters.remove(at: i)
            waiter.client.send(ControlAnswer.failed("No pairing offer came within \(Int(Self.hubWait)) s.").line())
        }
        hubWaiters.append(HubWaiter(id: id, client: client, timeout: timeout))
    }

    /// An offer from the host: the Pair window shows it, and a waiting `offerForHub` gets it. One a device opened by
    /// asking at the home door (`byDevice`) is never handed to the hub: its link names no address.
    private func offered(_ offer: RemoteAccess.PairingOffer) {
        let window = pairWindow ?? PairWindowController(onClose: { [weak self] in self?.remote?.cancelPairing() })
        pairWindow = window
        window.show(offer)
        guard !offer.byDevice, !hubWaiters.isEmpty else { return }
        let waiting = hubWaiters
        hubWaiters = []
        let answer = ControlAnswer.pairing(HubOffer(url: offer.url, code: offer.code, expiresAt: offer.expiresAt,
                                                    port: offer.port, macID: remote?.identity?.macID)).line()
        for waiter in waiting {
            waiter.timeout.cancel()
            waiter.client.send(answer)
            print("Pairing: the link went to Darbar.app (pid \(waiter.client.pid)); it lasts until \(offer.expiresAt).")
        }
    }

    /// The Devices window's Remove. Nil when done; otherwise why the device is still paired (RemoteAccess.swift:458-490).
    func removeDevice(_ id: String) -> String? {
        guard let remote = coordinator?.remote else { return "Darbar Screen is still starting." }
        return remote.remove(fingerprint: id)
    }

    // MARK: Permissions (asked from this process: the grant is this process's)

    /// The system's alert the first time, then the Screen Recording pane (sill:Sources/SillMenuBar/Permissions.swift:48-59).
    func requestScreenRecording() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        let d = UserDefaults.standard
        if d.bool(forKey: ScreenDefaults.Key.askedScreenRecording) {
            openPrivacyPane("Privacy_ScreenCapture")
        } else {
            d.set(true, forKey: ScreenDefaults.Key.askedScreenRecording)
            _ = CGRequestScreenCaptureAccess()
        }
        restartSuggested = true
        statusChanged()
    }

    /// The system's alert once, then the Accessibility pane; a grant takes effect at once (Permissions.swift:61-72).
    func requestAccessibility() {
        guard !AXIsProcessTrusted() else { return }
        let d = UserDefaults.standard
        if d.bool(forKey: ScreenDefaults.Key.askedAccessibility) {
            openPrivacyPane("Privacy_Accessibility")
        } else {
            d.set(true, forKey: ScreenDefaults.Key.askedAccessibility)
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        statusChanged()
    }

    /// System Settings › Privacy & Security, at `anchor` (Permissions.swift:88-94).
    func openPrivacyPane(_ anchor: String) {
        let root = "x-apple.systempreferences:com.apple.preference.security"
        if let url = URL(string: "\(root)?\(anchor)"), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: root) { NSWorkspace.shared.open(url) }
    }

    // MARK: Windows

    func showPermissions() {
        let window = permissionsWindow ?? PermissionsWindowController(host: self)
        permissionsWindow = window
        window.show()
    }

    func showDevices() {
        let window = devicesWindow ?? DevicesWindowController(host: self)
        devicesWindow = window
        window.show()
    }

    // MARK: Quit

    /// NSApp.terminate on a run-loop Timer, never from a Task or a main-queue block: it can answer
    /// .terminateLater, a nested loop that would stall every host hop (sill:Sources/SillMenuBar/AppDelegate.swift:8-15).
    /// An exit 0: the keeper (the launcher, or the LaunchAgent's KeepAlive) starts Darbar Screen again while Screen is on.
    func terminateSoon() {
        let timer = Timer(timeInterval: 0.2, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}
