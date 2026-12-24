#!/bin/bash
# Darbar's fork check (DARBAR.md). Fails when an upstream change could silently undo or break our patches to upstream
# files (the iPhone's keepsLoopback, the Mac's DarbarDoors), or our Package.swift lines.
#
#   Darbar/check-patch.sh               check this tree (run after every rebase, before building)
#   Darbar/check-patch.sh <upstream-ref> also check that upstream's own lines still have the shapes we patch
#                                       (e.g. v0.7.0, before cherry-picking our commits onto it)
#
# bash 3.2 (the Mac's own). Exit 0 = all good; 1 = something moved, read the lines it printed.
set -u
cd "$(dirname "$0")/.." || exit 1
FILE="iOSClient/StreamClient+Remote.swift"
fail=0
bad() { echo "check-patch: $*" >&2; fail=1; }

# The keepsLoopback block: from its declaration to the first line that is exactly four spaces and a brace.
block() { awk '/static var keepsLoopback: Bool \{/{on=1} on{print} on&&/^    \}$/{exit}'; }

UPSTREAM_BLOCK='    static var keepsLoopback: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }'
OURS_BLOCK='    static var keepsLoopback: Bool {
        #if DEBUG
        return true
        #else
        return UserDefaults.standard.bool(forKey: "Darbar.screenRelay") // Modified for Darbar: the Screen relay dials 127.0.0.1 (DARBAR.md)
        #endif
    }'

# 1. One definition, in the file we patch, with our line in it.
defs=$(grep -rn "static var keepsLoopback" iOSClient | wc -l | tr -d ' ')
[ "$defs" = 1 ] || bad "expected one keepsLoopback in iOSClient/, found $defs"
[ "$(block < "$FILE")" = "$OURS_BLOCK" ] || bad "$FILE: the keepsLoopback block is not our patched shape:
$(block < "$FILE")"

# 2. It still decides what the client keeps: the filter's parameter and its callers.
grep -q "static func keepable(_ host: String, allowLoopback: Bool)" iOSClient/SavedMacs.swift \
  || bad "SavedMacs.keepable no longer takes allowLoopback: the loopback filter moved"
callers=$(grep -rn "allowLoopback: Self.keepsLoopback" iOSClient | wc -l | tr -d ' ')
[ "$callers" -ge 5 ] || bad "only $callers callers pass Self.keepsLoopback (6 at v0.6.2): a dial path may filter loopback another way"
other=$(grep -rln 'hasPrefix("127.")' iOSClient | grep -v -e SavedMacs.swift -e RemoteDialPolicy.swift -e TrackpadView.swift || true)
[ -z "$other" ] || bad "a new loopback test outside the known files: $other"

# 3. Upstream's own shape, when a ref is given.
if [ $# -ge 1 ]; then
  up=$(git show "$1:$FILE" 2>/dev/null | block)
  [ -n "$up" ] || bad "$1: no keepsLoopback in $FILE"
  [ "$up" = "$UPSTREAM_BLOCK" ] || bad "$1: upstream's keepsLoopback changed shape; re-read it before re-applying our line:
$up"
fi

# 4. Our Package.swift lines.
grep -q '^// Modified for Darbar' Package.swift || bad "Package.swift: the Modified for Darbar comment is gone"
grep -q '.executable(name: "DarbarScreenHost", targets: \["DarbarScreenHost"\])' Package.swift || bad "Package.swift: no DarbarScreenHost product"
grep -q '.executableTarget(name: "DarbarScreenHost",' Package.swift || bad "Package.swift: no DarbarScreenHost target"
grep -q 'github.com/stasel/WebRTC.git", exact: "' Package.swift || bad "Package.swift: WebRTC is not pinned exactly"

# 5. The Mac's doors stay on this Mac (review H3): DarbarDoors in StreamServer.swift closes the home door and puts the
#    remote door on 127.0.0.1 through upstream's TEST ONLY loopback path. Each upstream line that path rests on must
#    keep its shape, here and (with a ref) upstream, or a rebase could quietly put the doors back on the LAN.
SS="Sources/SillHost/StreamServer.swift"
RS="Sources/SillHost/RemoteServer.swift"
KS="Sources/SillHost/KeychainIdentityStore.swift"
# From a line matching $1 to the first line that is exactly four spaces and a brace (a member's end).
member() { START="$1" awk 'index($0, ENVIRON["START"]){on=1} on{print} on&&/^    \}$/{exit}'; }
# Lines of $2 must appear in $1 in this order (each a whole line; others may come between). ENVIRON, not -v: -v
# would read the backslashes in Swift's \(…) as escapes.
in_order() {
  printf '%s\n' "$1" | WANT="$2" awk 'BEGIN{n=split(ENVIRON["WANT"], w, "\n"); i=1} i<=n && $0==w[i]{i++} END{exit (i<=n)}'
}
START_CLOSED='            if case .closed(let why) = homeMode {
                print("Home door unavailable: \(why).")
                if onListenerFailed == nil { exit(1) }   // the CLI, as when its listener fails
                return
            }
            started = true
            listener.start(queue: queue)'
BIND_LOOPBACK='    static func bindToLoopback(_ params: NWParameters, port: NWEndpoint.Port?) {
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port ?? .any)
    }'
REMOTE_LISTENER='        let l: NWListener
        do {
            if port == 0 {
                if server.loopbackOnly { StreamServer.bindToLoopback(params, port: nil) }   // TEST ONLY
                l = try NWListener(using: params)
            } else {
                guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { failed(.posix(.EINVAL)); return }
                if server.loopbackOnly {   // TEST ONLY: SILL_TEST_LOOPBACK (StreamServer)
                    StreamServer.bindToLoopback(params, port: p)
                    l = try NWListener(using: params)
                } else {
                    l = try NWListener(using: params, on: p)
                }
            }
        } catch {'
# The upstream lines both trees share: $1 names the tree, $2/$3/$4 are StreamServer, RemoteServer, KeychainIdentityStore.
doors_shape() {
  local where="$1" ss="$2" rs="$3" ks="$4"
  local start; start=$(printf '%s\n' "$ss" | member '    func start() {')
  in_order "$start" "$START_CLOSED" \
    || bad "$where $SS: start() no longer returns on a closed home door before it starts the listener:
$start"
  [ "$(printf '%s\n' "$ss" | grep -c 'started = true')" = 1 ] \
    || bad "$where $SS: \`started = true\` is set somewhere besides start(): the home listener may start another way"
  [ "$(printf '%s\n' "$ss" | member '    static func bindToLoopback(')" = "$BIND_LOOPBACK" ] \
    || bad "$where $SS: bindToLoopback changed shape"
  [ "$(printf '%s\n' "$rs" | awk '/let l: NWListener$/{on=1} on{print} on&&/\} catch \{/{exit}')" = "$REMOTE_LISTENER" ] \
    || bad "$where $RS: the remote door's listener no longer binds through loopbackOnly the way we rely on"
  [ "$(printf '%s\n' "$rs" | grep -c 'NWListener(')" = 3 ] || bad "$where $RS: a new NWListener (3 at v0.6.2)"
  [ "$(printf '%s\n' "$ss" | grep -c 'NWListener(')" = 3 ] || bad "$where $SS: a new NWListener (3 at v0.6.2)"
  # ForgetIdentity.swift spells KeychainIdentityStore's item names again (they are internal to SillHostCore).
  for line in '    static let keyTag = Data("me.saffer.sill.remote.host-key".utf8)' \
               '    static let service = "me.saffer.sill.remote"' \
               '    static let recognitionAccount = "recognition-key"' \
               '    static let pairedAccount = "paired-devices"' \
               '    static let requirePairingAccount = "require-pairing"'; do
    printf '%s\n' "$ks" | grep -qxF "$line" || bad "$where $KS: \`$line\` is gone: update ForgetIdentity.swift and DARBAR.md"
  done
}
listeners=$(grep -rl 'NWListener(' Sources/SillHost | sort | tr '\n' ' ')
[ "$listeners" = "$RS $SS " ] || bad "listeners in Sources/SillHost besides the two doors: $listeners"
doors_shape "this tree:" "$(cat "$SS")" "$(cat "$RS")" "$(cat "$KS")"
# Our own lines in StreamServer.swift.
for line in 'package enum DarbarDoors {' \
            '    nonisolated(unsafe) package static var localOnly = false' \
            '    var loopbackOnly: Bool { (testHost && Self.testLoopback) || DarbarDoors.localOnly }   // Modified for Darbar: DarbarDoors' \
            '    init(serviceType: String = "_sill._tcp", advertise: Bool = true, home homeAsked: HomeDoorMode = .plain, testHooks: Bool = true) throws {   // Modified for Darbar: homeAsked'; do
  grep -qxF "$line" "$SS" || bad "$SS: our line is gone or changed: $line"
done
OURS_HOME='        let home: HomeDoorMode = DarbarDoors.localOnly ? .closed(DarbarDoors.homeClosed) : homeAsked   // Modified for Darbar
        homeMode = home
        var door: Door?
        if case .tls(let t) = home { door = Door(.home, queue: queue, identity: t.identity, trust: t.trust, testHost: test) }'
in_order "$(grep -A3 -F '        let home: HomeDoorMode = DarbarDoors.localOnly' "$SS")" "$OURS_HOME" \
  || bad "$SS: the home door is no longer chosen by our line right before homeMode"
[ "$(grep -c 'homeAsked' "$SS")" = 2 ] || bad "$SS: homeAsked is used somewhere besides our two lines"
[ "$(grep -rc 'DarbarDoors.localOnly = true' Sources/DarbarScreenHost | awk -F: '{s+=$2} END{print s}')" = 1 ] \
  || bad "Sources/DarbarScreenHost: DarbarDoors.localOnly = true should be set once (ScreenHost.start)"
if [ $# -ge 1 ]; then
  up_ss=$(git show "$1:$SS" 2>/dev/null); up_rs=$(git show "$1:$RS" 2>/dev/null); up_ks=$(git show "$1:$KS" 2>/dev/null)
  doors_shape "$1:" "$up_ss" "$up_rs" "$up_ks"
  printf '%s\n' "$up_ss" | grep -qxF '    var loopbackOnly: Bool { testHost && Self.testLoopback }' \
    || bad "$1: upstream's loopbackOnly changed; re-read it before re-applying DarbarDoors"
  printf '%s\n' "$up_ss" | grep -qxF '    init(serviceType: String = "_sill._tcp", advertise: Bool = true, home: HomeDoorMode = .plain, testHooks: Bool = true) throws {' \
    || bad "$1: StreamServer.init's signature changed; re-read it before re-applying DarbarDoors"
  in_order "$up_ss" '        homeMode = home
        var door: Door?
        if case .tls(let t) = home { door = Door(.home, queue: queue, identity: t.identity, trust: t.trust, testHost: test) }' \
    || bad "$1: StreamServer.init no longer sets homeMode where we choose the home door"
fi

# 6. Darbar's look and words over the picture (4.2.4): each line calls darbar-app's ios/App/ScreenKit/ScreenLook.swift or
#    ScreenRules/ScreenLookRules.swift, so a rebase that drops one builds and quietly brings Sill's back.
look() { # file, how many times, the text
  n=$(grep -cF -- "$3" "iOSClient/$1")
  [ "$n" = "$2" ] || bad "iOSClient/$1: expected $2 of \`$3\`, found $n"
}
[ "$(awk '/^enum Palette \{/{on=1} on{print} on&&/^\}$/{exit}' iOSClient/StreamScreen.swift | grep -c '= ScreenLook\.')" = 12 ] \
  || bad "iOSClient/StreamScreen.swift: Palette's twelve tones are not all ScreenLook's"
look StreamScreen.swift 1 '.preference(key: ScreenFullKey.self, value: chromeHidden)'
look StreamScreen.swift 1 '+ ScreenTopBar.streamHeight'
look StreamScreen.swift 1 'ScreenCopy.tour(TourPolicy.copy('
look StreamScreen.swift 2 'Text("Text")'
look StreamScreen.swift 0 'Text("Aa")'
look StreamScreen.swift 1 '.overlay { ScreenLockLine(client: client) }'
look StreamScreen.swift 2 'client.wantsKeyboard'
look PortraitStreamScreen.swift 4 'client.wantsKeyboard'
look PictureInPicture.swift 1 '// Modified for Darbar: not offered.'
look ClipboardChip.swift 1 'private var mac: String { "your Mac" }'
look InputOverlay.swift 1 'tapBesidePicture(at: point); return'
LOOK_EX=()
for f in StreamScreen PortraitStreamScreen PictureInPicture ClipboardChip InputOverlay; do
  LOOK_EX+=(":!iOSClient/$f.swift")
done

# 7. Upstream files we must not have touched (anything else in the diff from the tag is ours or a mistake).
if base=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null); then
  touched=$(git diff --name-only "$base" -- . ':!Package.swift' ':!Package.resolved' ':!DARBAR.md' ':!Darbar' \
            ':!Sources/DarbarScreenHost' ":!$FILE" ":!$SS" "${LOOK_EX[@]}")
  [ -z "$touched" ] || bad "upstream files changed since $base besides our patch: $touched"
fi

[ $fail = 0 ] && echo "check-patch: ok"
exit $fail
