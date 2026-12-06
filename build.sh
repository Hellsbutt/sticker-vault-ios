#!/usr/bin/env bash
# Builds StickerVault-ios-<version>.ipa on Linux.
# v3.1: Swift 6.3.2 (Swift 5 language mode) against the iPhoneOS 26.5 SDK so the real Liquid Glass APIs compile in;
# deployment target iOS 17.0 (glass is used behind #available(iOS 26)). ld64 + ldid + compiler-rt come from the theos
# toolchain. Run ./setup-sdk26.sh once first.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TOP="$(dirname "$HERE")"
VERSION="${VERSION:-3.1.6}"
BUILDNUM="${BUILDNUM:-8}"
# Detailed-tagger Core ML packages (too big for git; regenerate with models/convert.py, see models/README.md).
MODELS="${SV_MODELS:-$TOP/models-src}"
L="$TOP/theos/toolchain/linux"; T="$L/iphone/bin"
S="$TOP/theos/swift63/usr"; SDK="$TOP/theos/sdks-new/iPhoneOS26.5.sdk"; R="$TOP/theos/swift63-ios-res"
[ -x "$S/bin/swiftc" ] && [ -d "$SDK" ] && [ -f "$R/module.modulemap" ] || { echo "Run ./setup-sdk26.sh first"; exit 1; }
export PATH="$T:$PATH"
MC="$TOP/work/modcache"; mkdir -p "$MC"
OUT="$TOP/work/out"; rm -rf "$OUT"; mkdir -p "$OUT"
APP="$OUT/Payload/StickerVault.app"
mkdir -p "$APP/PlugIns"
SWIFT=( "$S/bin/swiftc" -target arm64-apple-ios17.0 -sdk "$SDK" -resource-dir "$R" -swift-version 5 -Xfrontend -enable-objc-interop
        -O -whole-module-optimization -parse-as-library -module-cache-path "$MC"
        -ld-path="$T/ld" -Xlinker "$L/iphone/lib/clang/13.0.0/lib/darwin/libclang_rt.ios.a" )

echo "== App"
"${SWIFT[@]}" -module-name StickerVault "$HERE"/Shared/*.swift "$HERE"/App/*.swift -o "$APP/StickerVault" \
  -framework UIKit -framework SwiftUI -framework Vision -framework Photos -framework PhotosUI -framework Network -framework BackgroundTasks -framework CoreML -framework CoreImage -framework AVFoundation \
  -Xfrontend -disable-autolink-framework -Xfrontend FoundationModels -Xlinker -weak_framework -Xlinker FoundationModels
echo "== Keyboard"
KB="$APP/PlugIns/StickerVaultKeyboard.appex"; mkdir -p "$KB"
"${SWIFT[@]}" -application-extension -module-name StickerVaultKeyboard "$HERE"/Shared/*.swift "$HERE"/Keyboard/*.swift -o "$KB/StickerVaultKeyboard" \
  -framework UIKit -framework Foundation -Xlinker -e -Xlinker _NSExtensionMain
echo "== Share"
SH="$APP/PlugIns/StickerVaultShare.appex"; mkdir -p "$SH"
"${SWIFT[@]}" -application-extension -module-name StickerVaultShare "$HERE"/Shared/*.swift "$HERE"/Share/*.swift -o "$SH/StickerVaultShare" \
  -framework UIKit -framework Foundation -framework AVFoundation -framework CoreMedia -framework Photos -Xlinker -e -Xlinker _NSExtensionMain

echo "== Bundles"
sub() { sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILDNUM/g" "$1" > "$2"; }
sub "$HERE/Resources/App-Info.plist" "$APP/Info.plist"
sub "$HERE/Resources/Keyboard-Info.plist" "$KB/Info.plist"
sub "$HERE/Resources/Share-Info.plist" "$SH/Info.plist"
cp "$HERE"/Resources/icons/AppIcon[67]*.png "$APP/"
cp "$HERE/Resources/tagger/JoyTag-tags.txt" "$HERE/Resources/tagger/WDTagger-tags.csv" "$APP/"
# Missing locally (fresh box/clone)? Fetch them from the GitHub release "models-v1" (zipped .mlpackage + sha256).
MODELS_RELEASE="${SV_MODELS_RELEASE:-models-v1}"; MODELS_REPO="${SV_MODELS_REPO:-Hellsbutt/sticker-vault-ios}"
for m in JoyTag WDTagger; do
  if [ ! -d "$MODELS/$m.mlpackage" ] && command -v gh >/dev/null; then
    echo "Fetching $m.mlpackage from $MODELS_REPO release $MODELS_RELEASE"
    mkdir -p "$MODELS"
    gh release download "$MODELS_RELEASE" -R "$MODELS_REPO" -p "$m.mlpackage.zip" -p "models.sha256" -D "$MODELS" --clobber \
      && (cd "$MODELS" && grep " $m.mlpackage.zip\$" models.sha256 | sha256sum -c - && python3 -m zipfile -e "$m.mlpackage.zip" . && rm -f "$m.mlpackage.zip") \
      || echo "WARNING: couldn't fetch $m.mlpackage"
  fi
done
for m in JoyTag WDTagger; do
  if [ -d "$MODELS/$m.mlpackage" ]; then cp -R "$MODELS/$m.mlpackage" "$APP/"; else echo "WARNING: $m.mlpackage missing: detailed tags will be hidden"; fi
done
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
