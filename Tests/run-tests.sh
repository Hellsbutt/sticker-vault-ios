#!/usr/bin/env bash
# Runs the pure-logic tests on Linux with the host Swift 6.3 toolchain (same Shared sources the iOS targets compile).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SRC="$(dirname "$HERE")"; TOP="$(dirname "$SRC")"
H="${SV_HOST_SWIFT:-$TOP/theos/swift63/usr}"
OUT="$TOP/work/tests"; mkdir -p "$OUT"
"$H/bin/swiftc" -O -swift-version 5 \
  "$SRC/Shared/SendGesture.swift" "$SRC/Shared/TagText.swift" "$SRC/Shared/Zip.swift" "$SRC/Shared/Models.swift" \
  "$SRC/Shared/VaultMerge.swift" "$SRC/Shared/BackupScope.swift" "$HERE/main.swift" -o "$OUT/svtests"
"$OUT/svtests" "$HERE/fixtures" "$OUT"
