#!/usr/bin/env bash
# Runs the pure-logic tests on Linux with the toolchain's host Swift (same sources the iOS targets compile).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SRC="$(dirname "$HERE")"; TOP="$(dirname "$SRC")"
H="$TOP/theos/toolchain/linux/host"
OUT="$TOP/work/tests"; mkdir -p "$OUT"
PATH="$H/bin:$PATH" "$H/bin/swiftc" -O "$SRC/Shared/SendGesture.swift" "$SRC/Shared/TagText.swift" "$SRC/Shared/Zip.swift" "$SRC/Shared/Models.swift" "$SRC/Shared/VaultMerge.swift" "$HERE/main.swift" -use-ld=lld -o "$OUT/svtests"
LD_LIBRARY_PATH="$H/lib/swift/linux" "$OUT/svtests"
