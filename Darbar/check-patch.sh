#!/bin/bash
# Darbar's fork check (DARBAR.md). Fails when an upstream change could silently undo or break our one patch to an
# upstream file, or our Package.swift lines.
#
#   Darbar/check-patch.sh               check this tree (run after every rebase, before building)
#   Darbar/check-patch.sh <upstream-ref> also check that upstream's own keepsLoopback still has the shape we patch
#                                       (e.g. v0.7.0, before cherry-picking our commit onto it)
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

# 5. Upstream files we must not have touched (anything else in the diff from the tag is ours or a mistake).
if base=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null); then
  touched=$(git diff --name-only "$base" -- . ':!Package.swift' ':!Package.resolved' ':!DARBAR.md' ':!Darbar' \
            ':!Sources/DarbarScreenHost' ":!$FILE")
  [ -z "$touched" ] || bad "upstream files changed since $base besides our patch: $touched"
fi

[ $fail = 0 ] && echo "check-patch: ok"
exit $fail
