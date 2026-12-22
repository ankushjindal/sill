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
| `Sources/SillHost/StreamServer.swift` | `DarbarDoors.localOnly` (a `package` switch only Darbar Screen sets, before its coordinator): the home door becomes `.closed` (no listener, so no LAN door and no Bonjour) and `loopbackOnly` is true, so the remote door listens on 127.0.0.1 alone through upstream's TEST ONLY loopback path (`RemoteServer.startListener`). Three marked lines and the small enum at the top. It only narrows who reaches a door (review H3) |
| `Sources/SillHost/DoorPolicy.swift`, `Door.swift`, `RemoteServer.swift`, `RemoteAccess.swift` | what a phone owes is its link session's, not 127.0.0.1's, and a pairing window opened on this Mac lifts the backoff of loopback sources ("What one phone owes", below). Nothing changes for a network address |
| `Tests/checks/door-policy` | the cases and mutants of that |

Our own files:

| Path | What |
|---|---|
| `Sources/DarbarScreenHost/main.swift` | AppKit start (as `Sources/SillMenuBar/main.swift`); exits 0 unless `DARBAR_SCREEN_KEEPER` is set |
| `AppDelegate.swift` | control socket, `HostShutdown`, the quit path (as SillMenuBar's, minus the updater) |
| `ScreenHost.swift` | the coordinator, wired as `SillMenuBar/AppModel.swift` does (testHooks false, hostVersion = `Upstream.version`, promptForPermissions false); the control socket's verbs; sessions; pairing; permissions; App Nap hold |
| `ScreenDefaults.swift` | our settings over `HostConfig.app`: remote door on, port 7455, internet off, away 8 Mbps at Retina, virtual display and Send Audio off |
| `Sources/SillHost/RelayLinks.swift` | which local port is which link session's, for the door |
| `PeerSession.swift` | one WebRTC answerer per Screen session: data channel `sill` ⇄ TCP 127.0.0.1:7455, with backpressure |
| `ControlServer.swift`, `CallerCheck.swift` | `~/Darbar/.runner/screen-ctl/ctl.sock` (dir 0700, socket 0600), JSON lines; the code-signature check for `showPairing`, `offerForHub`, `pairHere`, `pairState`, `pairCancel`, `devices`, `quit` (refused outright by a build with no team, unless `DARBAR_SCREEN_KEEPER=dev`) |
| `ForgetIdentity.swift` | `DarbarScreenHost --forget-identity`: deletes this Mac's Sill identity and trust list from the keychain (below), for Darbar's uninstall |
| `ScreenStatus.swift` | the status and answer lines |
| `ControlPermission.swift` | the permission to click and type, by its name on this macOS, and whether it covers every app (macOS 27.3 split it). Untried on a 27.3 Mac |
| `PairWindow.swift`, `PermissionsWindow.swift`, `DevicesWindow.swift` | the three small windows (AppKit, no SwiftUI) |
| `Upstream.swift`, `Log.swift` | the upstream version; log to `~/Library/Logs/Darbar/Screen.log` |
| `Darbar/check-patch.sh` | fails when our patches or the upstream lines they rest on move (below) |

Nothing else upstream is edited. The wire is untouched: ScreenKit works with a stock Sill.app. Darbar Screen has no
home door and its remote door is on 127.0.0.1, so a stock Sill client reaches it only through Darbar's WebRTC pipe
(ScreenKit), never by Bonjour or an address.

## The doors (review H3)

Darbar Screen keeps both of Sill's doors on the Mac: no home listener, no Bonjour, the remote door (7455) bound to
127.0.0.1. Every session is a WebRTC data channel (phone and Mac direct; brahma only introduces them) that
`PeerSession` pipes to 127.0.0.1:7455, where Sill admits it as a relay and pairing decides who gets in. `homePairing`
stays true on purpose: false would ask Sill for its plain home door (plain TCP, no pairing), so if our patch were lost
the fallback is Sill.app's paired TLS door, not an open one. `lsof -iTCP -sTCP:LISTEN -P | grep DarbarScr` should show
`127.0.0.1:7455` and nothing else.

## What one phone owes (22 Dec 2026)

Sill backs an address off for 300 s after five refused connections in a minute. Every phone reaches our door from
127.0.0.1, so a phone that had just been removed was refused five times and locked every phone out, pairing too. Now:
- `PeerSession` says in `RelayLinks` that it dials, and from which local port; `Door.accept` asks whose port a loopback
  connection comes from (only with `DarbarDoors.localOnly`), and a link session is a source of its own
  (`DoorPolicy.source(_:scope:link:)`: "link e1da15b4").
- Another program on this Mac that dials 7455 still counts by 127.0.0.1, five refusals and 300 s, and locks no phone out.
  A port that stays unknown for 0.3 s while a link dials counts as that link (log: "the system doesn’t say its local port").
- `RemoteAccess.openPairing(requestedBy: nil)`, the window a person opens on this Mac, forgives loopback sources
  (`Places.forgiveThisMac`). Never a network address: those count, and stay backed off, as upstream has it.

## The phones and the code in Darbar.app's window (4.2.1)

Answered only for Darbar.app (`CallerCheck`), each one line; the code is in `pairHere`'s answer and nowhere else:
- `{"t":"devices"}` → `{"t":"devices","ok":true,"devices":[{"id","name","pairedAt","lastSeen"?}]}`; Remove is `forget`.
- `{"t":"pairHere"}` → `{"t":"pairing","ok":true,"offer":{"url","code","expiresAt",…}}`: as `offerForHub`, with our own
  window left shut.
- `{"t":"pairState"}` → `{"t":"pair","ok":true,"state":"open"|"paired"|"expired"|"stopped"|"closed","name"?}`.
- `{"t":"pairCancel"}` → `{"t":"ok","ok":true}`: the code dies.
`showPairing` and `showDevices` still open our windows, for an older Darbar.app.

## The control socket's forget verbs (review M1)

Any process of this user (peer uid checked, like `offer` and `status`; no signature check, since the runner is bun):
- `{"t":"forgetAll"}` → `{"t":"ok","ok":true,"removed":N}`: every paired device leaves the trust list, an open pairing
  window closes, every Screen session ends.
- `{"t":"forget","device":"<fingerprint>"}` → `{"t":"ok","ok":true,"removed":0|1}`: one device. The id is the device
  key's fingerprint (base64url SHA-256 of its SubjectPublicKeyInfo, 43 characters), Sill's own stable device id.
- Either fails with `{"t":"error","ok":false,"why",…}` while the host is starting or when the keychain won't save.

## Uninstall: the keychain items (review M2)

`DarbarScreenHost --forget-identity` (run with Darbar Screen stopped) deletes, exit 0 when all are gone. The items are
Sill's own names (`KeychainIdentityStore`), so on a Mac where a non-entitled Sill.app also ran they are shared with it:
- generic passwords, service **`me.saffer.sill.remote`**, accounts **`recognition-key`**, **`paired-devices`**,
  **`require-pairing`**;
- a private key (class key, not a password), application tag **`me.saffer.sill.remote.host-key`**, label
  **`Sill Remote Access`**.

It deletes them in the login keychain (every build without our provisioning profile) and, when the binary holds the
`keychain-access-groups` entitlement, in the data-protection keychain under our group. The fallback for uninstall.sh,
login keychain only:
```
for a in recognition-key paired-devices require-pairing; do
  security delete-generic-password -s me.saffer.sill.remote -a "$a" >/dev/null 2>&1
done
```
`security` has no command for the key by application tag, and it can't reach data-protection items at all (only the
entitled binary can): with the key left, a reinstall keeps the Mac ID but trusts no phone, since the trust list is gone.

## Build (on the Mac)

```
swift build -c release --arch arm64 --product DarbarScreenHost
DARBAR_SCREEN_KEEPER=dev .build/arm64-apple-macosx/release/DarbarScreenHost     # a test run from Terminal
```

The first build resolves WebRTC (network) and writes `Package.resolved`: commit it. The bare binary keeps its identity in
memory (pairings last one run) and its TCC grants belong to Terminal; the real thing is the bundle.

Bundling (darbar-app `mac/scripts`, not here): `Darbar Screen.app` in `Darbar.app/Contents/Helpers/`, bundle id
`com.chartmath.darbar.screen`, executable `DarbarScreenHost`. Info.plist as `Packaging/Info.plist` lines 28-46, minus
Bonjour: `LSUIElement` true, `LSMinimumSystemVersion` 14.0, `NSPrincipalClass` NSApplication, **no**
`NSBonjourServices` (no home door, nothing advertised), `NSLocalNetworkUsageDescription` kept (our words; WebRTC gathers
LAN candidates, so the first session may ask), `NSSupportsAutomaticTermination` and `NSSupportsSuddenTermination` false. Optional `DarbarScreenCallers` (array) overrides who may ask for pairing
(default `com.chartmath.darbar.mac`). Copy `.build/arm64-apple-macosx/release/WebRTC.framework` to
`Contents/Frameworks/`, `install_name_tool -add_rpath @executable_path/../Frameworks` on the executable, and sign the
framework with our identity before the app (hardened runtime's library validation refuses a framework signed by
someone else). Fix the SDK version with `vtool` as `Scripts/make-app.sh:97-100` does. Ship `LICENSE` (Sill) and WebRTC's
`LICENSE` (in the xcframework zip) in `Contents/Resources`.

## Monthly rebase

1. `git fetch upstream --tags`; read the release's notes (`Scripts/steps.sh list`).
2. `Darbar/check-patch.sh vX.Y.Z`: are upstream's `keepsLoopback`, `StreamServer.init`/`loopbackOnly`/`start()`,
   `bindToLoopback`, the remote door's listener and the keychain item names still the shapes we rely on? If not, read
   the new code before going on.
3. `git checkout -b darbar/vX.Y.Z vX.Y.Z`, cherry-pick our commits. Expected conflicts: `Package.swift` only.
4. Set `Upstream.version`. Run `Darbar/check-patch.sh` (no argument): it checks our patched lines in both files, the
   loopback filter's callers, the doors' listeners, our Package.swift lines, and that no other upstream file changed.
5. `swift build -c release --product DarbarScreenHost`. Usual breaks: `StreamCoordinator.init`, `RemoteAccess`
   callbacks, `HostStatusSnapshot`/`RemoteStatus` fields.
6. Read the diff of `Sources/SillHost/HostConfig.swift`: a new knob keeps upstream's default unless it uses private API
   or changes the Mac's screens (then off in `ScreenDefaults`). Read `Sources/SillMenuBar/AppModel.swift` `start()` and
   `AppDelegate.swift`: that is the wiring `ScreenHost` and our `AppDelegate` copy. Mirror new `Packaging/Info.plist`
   keys into the bundle script.
7. WebRTC: move the pin only on purpose, together with ScreenKit's pin in darbar-app (both sides should run the same).
8. Smoke test: our host + Darbar's Screen over WebRTC; `lsof` shows only `127.0.0.1:7455`; `dns-sd -B _sill._tcp`
   does not list this Mac.
