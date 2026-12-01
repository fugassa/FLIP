#!/bin/bash
# Costruisce mac/build/FLIP.app: motore .NET autonomo (nessun runtime da installare) e interfaccia Swift.
# Uso: mac/build-app.sh            -> FLIP.app
#      mac/build-app.sh --open     -> la costruisce e la apre
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC="$ROOT/mac"
BUILD="$MAC/build"
APP="$BUILD/FLIP.app"
VERSION="$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' "$ROOT/src/Flip.Mac/Flip.Mac.csproj" | head -1)"
DOTNET="$(command -v dotnet || echo "$HOME/.dotnet/dotnet")"
ARCH="$(uname -m)"
RID="osx-$([ "$ARCH" = arm64 ] && echo arm64 || echo x64)"

echo "==> FLIP $VERSION per $RID"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> Motore di conversione"
DOTNET_CLI_TELEMETRY_OPTOUT=1 "$DOTNET" publish "$ROOT/src/Flip.Mac/Flip.Mac.csproj" \
    -c Release -r "$RID" --self-contained true -p:DebugType=none -p:GenerateDocumentationFile=false \
    -o "$APP/Contents/Resources/engine" --nologo -v quiet

echo "==> Interfaccia"
swiftc -O -target "$ARCH-apple-macos13.0" -sdk "$(xcrun --show-sdk-path)" \
    -o "$APP/Contents/MacOS/FLIP" "$MAC"/Sources/FlipApp/*.swift
# Lettore PDF (riconoscimento documenti): richiede l'SDK di macOS 26 o successivo, sennò si salta.
if [ "$(xcrun --show-sdk-version | cut -d. -f1)" -ge 26 ]; then
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos26.0" -sdk "$(xcrun --show-sdk-path)" \
    -o "$APP/Contents/MacOS/flip-pdf" mac/Sources/FlipPDF/main.swift
fi

echo "==> Info.plist e icona"
sed "s/__VERSION__/$VERSION/g" "$MAC/Resources/Info.plist" > "$APP/Contents/Info.plist"
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
# L'icona di Windows arriva fino a 256 px: le misure più grandi si ricavano da quella.
sips -s format png "$ROOT/src/Flip/Flip.ico" --out "$BUILD/icon-256.png" >/dev/null
for size in 16 32 64 128 256 512; do
    sips -z $size $size "$BUILD/icon-256.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double "$BUILD/icon-256.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET" "$BUILD/icon-256.png"

echo "==> Firma locale"
# Firma ad-hoc: basta per usarla su questo Mac. Per distribuirla servono un Developer ID e la notarizzazione.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1
codesign --verify --deep "$APP"

echo "==> Pronta: $APP ($(du -sh "$APP" | cut -f1))"
if [ "${1:-}" = "--open" ]; then open "$APP"; fi
