#!/usr/bin/env bash
# Runs the pure-logic tests on Linux with the host Swift 6.3 toolchain (same Shared sources the iOS targets compile).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SRC="$(dirname "$HERE")"; TOP="$(dirname "$SRC")"
H="${SV_HOST_SWIFT:-$TOP/theos/swift63/usr}"
OUT="$TOP/work/tests"; mkdir -p "$OUT"
"$H/bin/swiftc" -O -swift-version 5 \
  "$SRC/Shared/SendGesture.swift" "$SRC/Shared/TagText.swift" "$SRC/Shared/Zip.swift" "$SRC/Shared/Models.swift" \
  "$SRC/Shared/VaultMerge.swift" "$SRC/Shared/BackupScope.swift" "$SRC/Shared/BackupRestore.swift" "$SRC/Shared/AnimPlan.swift" "$SRC/Shared/TagMap.swift" "$SRC/Shared/ThemeMath.swift" "$SRC/Shared/Credits.swift" "$SRC/Shared/RingLogic.swift" "$SRC/Shared/DetailedTags.swift" "$SRC/Shared/ShareIntake.swift" "$HERE/main.swift" -o "$OUT/svtests"
"$OUT/svtests" "$HERE/fixtures" "$OUT"
# Android interop: java.util.zip (what Android 3.2.1 uses) reads the iOS zips, ZIP64 ones included.
J="${SV_JDK:-$HOME/android/jdk-17.0.21.1+2}/bin"
if [ -x "$J/javac" ]; then
  JC="$TOP/work/javacompat"; mkdir -p "$JC"
  "$J/javac" -d "$JC" "$HERE/android-compat/ZipCompat.java"
  for z in "$OUT"/ios-3.1-*.zip; do "$J/java" -cp "$JC" ZipCompat read "$z" >/dev/null || { echo "FAIL java reads $z"; exit 1; }; done
  echo "java.util.zip reads all $(ls "$OUT"/ios-3.1-*.zip | wc -l) iOS zips"
  # SV_BIG=1: Android-style 4.4 GB ZIP64 backup → streaming restore, peak memory reported.
  if [ "${SV_BIG:-0}" = 1 ]; then
    B="$TOP/work/big-android.zip"
    "$J/java" -cp "$JC" ZipCompat make "$HERE/fixtures/android-3.2.1-everything.zip" "$B" 4200 256
    "$OUT/svtests" big "$B"; rc=$?; rm -f "$B"; [ $rc = 0 ] || exit $rc
  fi
fi
