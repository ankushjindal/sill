#!/bin/bash
# Does the Mac ever lose the phone's first message? (Ankush, 22 Dec 2026, 2:31 PM IST: connected, 0 bytes for 12 s.)
#   Darbar/race/run.sh [times]            PeerSession as it is in this checkout
#   Darbar/race/run.sh [times] 7deda5b4   as it was at that commit
# A phone's side in this process opens the channel and sends 1471 bytes the moment it opens, as iPhone build 109 does;
# an echo server stands in for the host. Prints how many answers never came. No window, no screen, no installed app.
#   BUSY=40 Darbar/race/run.sh …          with 40 threads taking the processor: a Mac slow to react, as his was at 2:31
# The program is not signed, so the Mac's firewall asks about it once ("Allow"); until then no channel opens at all.
set -euo pipefail
cd "$(dirname "$0")"
F=Sources/race/PeerSession.swift
if [ -n "${2:-}" ]; then git show "$2:Sources/DarbarScreenHost/PeerSession.swift" > "$F"; else cp ../../Sources/DarbarScreenHost/PeerSession.swift "$F"; fi
trap 'rm -f "$F"' EXIT
swift build -c release 2>&1 | tail -3
trap '' PIPE
B="$(swift build -c release --show-bin-path)"
DYLD_FRAMEWORK_PATH="$B" "$B/race" "${1:-200}" "${BUSY:-0}"
