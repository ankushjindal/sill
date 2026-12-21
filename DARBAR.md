# Darbar's fork of Sill

This is Sill (https://github.com/Saffsanity/sill, Apache-2.0, by Noah Saffer) with Darbar's changes on top. Darbar
ships Sill's Mac host as **Darbar Screen**, a small app with no menu bar item inside Darbar.app, and Sill's iPhone
client inside the Darbar iPhone app (ScreenKit, in darbar-app). Plans: kai2-home `plans/4.2/sill.md` and
`plans/4.2-runner/screen-beta4-plan.md` ("Contract v2", "Contract notes (builders)").

Base: tag **v0.6.2** (`6542a7ac`, merged as `4e00c805`). Branch `darbar/screen`.

## What we changed

Upstream files (each marked "Modified for Darbar"):

| File | Change |
|---|---|
| `Package.swift` | the `DarbarScreenHost` product and executable target; the WebRTC package (`stasel/WebRTC`, exact `159.0.0`) as a dependency of that target only |
| `iOSClient/StreamClient+Remote.swift` | one line: `keepsLoopback` is also true when the app sets the `UserDefaults` bool `Darbar.screenRelay`, so a release build keeps and dials 127.0.0.1 (ScreenKit's local listener). DEBUG builds were already true |

Our own files:

| Path | What |
|---|---|
| `Sources/DarbarScreenHost/main.swift` | AppKit start (as `Sources/SillMenuBar/main.swift`); exits 0 unless `DARBAR_SCREEN_KEEPER` is set |
| `AppDelegate.swift` | control socket, `HostShutdown`, the quit path (as SillMenuBar's, minus the updater) |
| `ScreenHost.swift` | the coordinator, wired as `SillMenuBar/AppModel.swift` does (testHooks false, hostVersion = `Upstream.version`, promptForPermissions false); the control socket's verbs; sessions; pairing; permissions; App Nap hold |
| `ScreenDefaults.swift` | our settings over `HostConfig.app`: remote door on, port 7455, internet off, away 8 Mbps at Retina, virtual display and Send Audio off |
| `PeerSession.swift` | one WebRTC answerer per Screen session: data channel `sill` ⇄ TCP 127.0.0.1:7455, with backpressure |
| `ControlServer.swift`, `CallerCheck.swift` | `~/Darbar/.runner/screen-ctl/ctl.sock` (dir 0700, socket 0600), JSON lines; the code-signature check for `showPairing`, `offerForHub`, `quit` |
| `ScreenStatus.swift` | the status and answer lines |
| `PairWindow.swift`, `PermissionsWindow.swift`, `DevicesWindow.swift` | the three small windows (AppKit, no SwiftUI) |
| `Upstream.swift`, `Log.swift` | the upstream version; log to `~/Library/Logs/Darbar/Screen.log` |
| `Darbar/check-patch.sh` | fails when our patch or its surroundings move (below) |

Nothing else upstream is edited. The wire is untouched: Darbar Screen works with the App Store Sill app, and ScreenKit
works with a stock Sill.app.

## Build (on the Mac)

```
swift build -c release --arch arm64 --product DarbarScreenHost
DARBAR_SCREEN_KEEPER=dev .build/arm64-apple-macosx/release/DarbarScreenHost     # a test run from Terminal
```

The first build resolves WebRTC (network) and writes `Package.resolved`: commit it. The bare binary keeps its identity in
memory (pairings last one run) and its TCC grants belong to Terminal; the real thing is the bundle.

Bundling (darbar-app `mac/scripts`, not here): `Darbar Screen.app`, bundle id `com.chartmath.darbar.screen`, executable
`DarbarScreenHost`. Info.plist as `Packaging/Info.plist` lines 28-46: `LSUIElement` true, `LSMinimumSystemVersion` 14.0,
`NSPrincipalClass` NSApplication, `NSBonjourServices` [`_sill._tcp`], `NSLocalNetworkUsageDescription` (our words; WebRTC
gathers LAN candidates too, so the first session may ask), `NSSupportsAutomaticTermination` and
`NSSupportsSuddenTermination` false. Optional `DarbarScreenCallers` (array) overrides who may ask for pairing
(default `com.chartmath.darbar.mac`). Copy `.build/arm64-apple-macosx/release/WebRTC.framework` to
`Contents/Frameworks/`, `install_name_tool -add_rpath @executable_path/../Frameworks` on the executable, and sign the
framework with our identity before the app (hardened runtime's library validation refuses a framework signed by
someone else). Fix the SDK version with `vtool` as `Scripts/make-app.sh:97-100` does. Ship `LICENSE` (Sill) and WebRTC's
`LICENSE` (in the xcframework zip) in `Contents/Resources`.

## Monthly rebase

1. `git fetch upstream --tags`; read the release's notes (`Scripts/steps.sh list`).
2. `Darbar/check-patch.sh vX.Y.Z`: is upstream's `keepsLoopback` still the shape we patch? If not, read the new code
   before going on.
3. `git checkout -b darbar/vX.Y.Z vX.Y.Z`, cherry-pick our commits. Expected conflicts: `Package.swift` only.
4. Set `Upstream.version`. Run `Darbar/check-patch.sh` (no argument): it checks our patched block, the loopback
   filter's callers, our Package.swift lines, and that no other upstream file changed.
5. `swift build -c release --product DarbarScreenHost`. Usual breaks: `StreamCoordinator.init`, `RemoteAccess`
   callbacks, `HostStatusSnapshot`/`RemoteStatus` fields.
6. Read the diff of `Sources/SillHost/HostConfig.swift`: a new knob keeps upstream's default unless it uses private API
   or changes the Mac's screens (then off in `ScreenDefaults`). Read `Sources/SillMenuBar/AppModel.swift` `start()` and
   `AppDelegate.swift`: that is the wiring `ScreenHost` and our `AppDelegate` copy. Mirror new `Packaging/Info.plist`
   keys into the bundle script.
7. WebRTC: move the pin only on purpose, together with ScreenKit's pin in darbar-app (both sides should run the same).
8. Smoke test: our host + App Store Sill at home; our host + Darbar's Screen over WebRTC.
