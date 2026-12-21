// Darbar Screen (Darbar's own file; DARBAR.md). Not part of upstream Sill.
//
// Darbar Screen's executable: Sill's Mac host as a small app with no menu bar item (LSUIElement), kept by Darbar's
// launcher inside Darbar.app. The AppKit start is Sill.app's (sill:Sources/SillMenuBar/main.swift:9-37).
import AppKit
import SillHostCore

setvbuf(stdout, nil, _IOLBF, 0)
// A write to a closed pipe (a socket client that went away) must not end the host.
signal(SIGPIPE, SIG_IGN)

// `--forget-identity` (Darbar's uninstall, review M2; ForgetIdentity.swift): delete this Mac's Sill identity and trust
// list from the keychain, then exit. It runs whoever starts it (it only ever takes access away) and binds nothing.
if CommandLine.arguments.dropFirst().contains("--forget-identity") {
    HostLog.shared.configure(keepLines: 0, fileURL: ScreenPaths.logFile)
    let group = MainActor.assumeIsolated { ScreenHost.entitledKeychainAccessGroup() }
    exit(ForgetIdentity.run(accessGroup: group))
}

// Only a kept copy runs (plans/4.2-runner/screen-beta4-plan.md, "Who keeps the host", item 1): the launcher sets
// DARBAR_SCREEN_KEEPER=launcher, the own login item `own-login`. Opened any other way (Finder, LaunchServices,
// macOS's "Quit & Reopen" after a grant), exit 0 at once, before binding anything: the keeper starts the kept one
// again within about a second. By hand, for a test: DARBAR_SCREEN_KEEPER=dev.
if (ProcessInfo.processInfo.environment["DARBAR_SCREEN_KEEPER"] ?? "").isEmpty {
    print("Darbar Screen runs only under Darbar’s launcher (DARBAR_SCREEN_KEEPER is unset); exiting.")
    exit(0)
}

// Before anything else prints: the host's lines also go to ~/Library/Logs/Darbar/Screen.log.
HostLog.shared.configure(keepLines: 0, fileURL: ScreenPaths.logFile)
// CoreGraphics must be initialized on the main thread before ScreenCaptureKit touches it (main.swift:24-25).
_ = CGMainDisplayID()

let app = NSApplication.shared
// The bundle says LSUIElement; the bare .build binary has no Info.plist to say it.
app.setActivationPolicy(.accessory)
// NSApplication.delegate is weak: a global keeps the delegate alive for the process.
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
