#!/usr/bin/env bash
# Builds StickerVault-ios-<version>.ipa on Linux (theos toolchain: Swift 5.8 + ld64, iPhoneOS16.5 SDK).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TOP="$(dirname "$HERE")"
VERSION="${VERSION:-3.0}"
BUILDNUM="${BUILDNUM:-1}"
L="$TOP/theos/toolchain/linux"; T="$L/iphone/bin"; SDK="$TOP/theos/sdks/iPhoneOS16.5.sdk"
export PATH="$T:$PATH"
OUT="$TOP/work/out"; rm -rf "$OUT"; mkdir -p "$OUT"
APP="$OUT/Payload/StickerVault.app"
mkdir -p "$APP/PlugIns"
SWIFT=( "$T/swiftc" -target arm64-apple-ios16.0 -sdk "$SDK" -resource-dir "$L/iphone/lib/swift" -O -whole-module-optimization -parse-as-library )

echo "== App"
"${SWIFT[@]}" -module-name StickerVault "$HERE"/Shared/*.swift "$HERE"/App/*.swift -o "$APP/StickerVault" \
  -framework SwiftUI -framework Vision -framework Photos -framework PhotosUI -framework Network
echo "== Keyboard"
KB="$APP/PlugIns/StickerVaultKeyboard.appex"; mkdir -p "$KB"
"${SWIFT[@]}" -application-extension -module-name StickerVaultKeyboard "$HERE"/Shared/*.swift "$HERE"/Keyboard/*.swift -o "$KB/StickerVaultKeyboard" \
  -Xlinker -e -Xlinker _NSExtensionMain
echo "== Share"
SH="$APP/PlugIns/StickerVaultShare.appex"; mkdir -p "$SH"
"${SWIFT[@]}" -application-extension -module-name StickerVaultShare "$HERE"/Shared/*.swift "$HERE"/Share/*.swift -o "$SH/StickerVaultShare" \
  -Xlinker -e -Xlinker _NSExtensionMain

echo "== Bundles"
sub() { sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILDNUM/g" "$1" > "$2"; }
sub "$HERE/Resources/App-Info.plist" "$APP/Info.plist"
sub "$HERE/Resources/Keyboard-Info.plist" "$KB/Info.plist"
sub "$HERE/Resources/Share-Info.plist" "$SH/Info.plist"
cp "$HERE"/Resources/icons/AppIcon[67]*.png "$APP/"
cp "$HERE/Resources/words.txt" "$HERE/Resources/SCOWL-LICENSE.txt" "$KB/"
for b in "$APP" "$KB" "$SH"; do printf 'APPL????' > "$b/PkgInfo"; done
printf 'XPC!????' > "$KB/PkgInfo"; printf 'XPC!????' > "$SH/PkgInfo"

echo "== Pseudo-sign (ldid) with entitlements; SideStore/iloader re-sign with the real certificate"
ldid -S"$HERE/Resources/Extension.entitlements" "$KB/StickerVaultKeyboard"
ldid -S"$HERE/Resources/Extension.entitlements" "$SH/StickerVaultShare"
ldid -S"$HERE/Resources/App.entitlements" "$APP/StickerVault"

IPA="$TOP/StickerVault-ios-$VERSION.ipa"; rm -f "$IPA"
(cd "$OUT" && python3 - "$IPA" <<'PY'
import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for d, _, fs in os.walk("Payload"):
        for f in sorted(fs):
            p = os.path.join(d, f); i = zipfile.ZipInfo.from_file(p, p)
            i.external_attr = (0o755 if os.access(p, os.X_OK) else 0o644) << 16; i.compress_type = zipfile.ZIP_DEFLATED
            with open(p, "rb") as fh: z.writestr(i, fh.read())
PY
)
ls -la "$IPA"; sha256sum "$IPA"
