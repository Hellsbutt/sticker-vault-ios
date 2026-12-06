#!/usr/bin/env bash
# One-time setup for the v3.1 Linux build (real Liquid Glass needs the iOS 26 SDK and a Swift 6.x compiler).
# - Swift 6.3.2 RELEASE for Debian 12 (swift.org)            → theos/swift63
# - iPhoneOS26.5.sdk (xybp888/iOS-SDKs release iOS26.5-SDKs) → theos/sdks-new   (theos/sdks stops at 16.5)
# - The old theos toolchain still provides ld64, ldid and libclang_rt.ios.a.
# Idempotent: re-run after a box refresh (needs `sudo apt-get install libncurses6` for swiftc).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; TOP="$(dirname "$HERE")"; TH="$TOP/theos"
S="$TH/swift63/usr"; SDK="$TH/sdks-new/iPhoneOS26.5.sdk"; R="$TH/swift63-ios-res"
if [ ! -x "$S/bin/swiftc" ]; then
  mkdir -p "$TH/swift63" && cd "$TH/swift63"
  curl -fL https://download.swift.org/swift-6.3.2-release/debian12/swift-6.3.2-RELEASE/swift-6.3.2-RELEASE-debian12.tar.gz | tar xz --strip-components=1
fi
if [ ! -d "$SDK" ]; then
  mkdir -p "$TH/sdks-new" && cd "$TH/sdks-new"
  curl -fLO https://github.com/xybp888/iOS-SDKs/releases/download/iOS26.5-SDKs/iPhoneOS26.5.sdk.zip && unzip -q iPhoneOS26.5.sdk.zip
fi
# The SDK ships arm64e-only .swiftinterface files; free-Apple-ID sideloads are plain arm64.
find "$SDK" -name 'arm64e-apple-ios.swiftinterface' | while read -r f; do
  d="$(dirname "$f")"; [ -f "$d/arm64-apple-ios.swiftinterface" ] && continue
  sed 's/-target arm64e-apple-ios/-target arm64-apple-ios/' "$f" > "$d/arm64-apple-ios.swiftinterface"
  [ -f "$d/arm64e-apple-ios.swiftdoc" ] && cp "$d/arm64e-apple-ios.swiftdoc" "$d/arm64-apple-ios.swiftdoc"
done
# The SDK's standalone PrivateFrameworks/UIKitCore.tbd is generated from a dyld cache and lacks the Swift UIKit overlay
# symbols (IndexPath.item, UIAction(title:…)); hide it so ld64 uses the complete UIKitCore document inside UIKit.tbd.
U="$SDK/System/Library/PrivateFrameworks/UIKitCore.framework/UIKitCore.tbd"
[ -f "$U" ] && mv "$U" "$U.generated-off"
# Resource dir without the Linux corelibs headers (os/dispatch/Block/CoreFoundation) that would shadow the SDK.
mkdir -p "$R"
for x in shims clang apinotes migrator; do ln -sfn "$S/lib/swift/$x" "$R/$x"; done
echo 'extern module SwiftShims "shims/module.modulemap"' > "$R/module.modulemap"
echo "SDK 26.5 + Swift $("$S/bin/swiftc" --version 2>/dev/null | head -1)"
