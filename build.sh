#!/bin/bash
# Compila FORA do SMB e monta o .app de teste em ~/Applications/notchCapital-Teste
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
BUILD="$HOME/Library/Developer/notchCapital-build"
OUT="$HOME/Applications/notchCapital-Teste/notchCapital.app"
# TESTE=1 bash build.sh  → inclui os modos de teste (NOTCH_TESTE_…). Sem isso, a versão normal não os tem.
FLAGS=()
if [ "${TESTE:-0}" = "1" ]; then FLAGS=(-Xswiftc -DNOTCH_TESTES); BUILD="$BUILD-testes"; echo "Build de TESTE (com modos de teste)"; fi
swift build -c release --package-path "$SRC" --scratch-path "$BUILD" ${FLAGS[@]+"${FLAGS[@]}"}
BIN="$(swift build -c release --package-path "$SRC" --scratch-path "$BUILD" ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path)/notchCapital"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$SRC/Resources/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"
cp "$BIN" "$OUT/Contents/MacOS/notchCapital"
cat > "$OUT/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>notchCapital</string>
<key>CFBundleDisplayName</key><string>notchCapital</string>
<key>CFBundleIdentifier</key><string>br.capital.notchCapital.teste</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>notchCapital</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>O notchCapital mostra a sua agenda no notch.</string>
<key>NSAppleEventsUsageDescription</key><string>O notchCapital lê a música tocando e controla o Spotify e o Apple Music.</string>
</dict></plist>
PL
# Assina com o certificado local (identidade estável: permissões não resetam a cada build).
codesign --force --sign "notchCapital Dev Local" "$OUT"
echo "Instalado em $OUT"
