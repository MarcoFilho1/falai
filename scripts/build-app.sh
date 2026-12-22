#!/bin/zsh
# Monta o Falai.app: compila em release e junta binário + whisper.framework num .app assinado.
# Saída: build/Falai.app
#
#   scripts/build-app.sh            # release
#   scripts/build-app.sh --debug    # debug
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
cd "${0:a:h}/.."

CONFIG=release
[[ "${1:-}" == "--debug" ]] && CONFIG=debug

echo "1/4 Swift ($CONFIG)"
swift build -c "$CONFIG" --product Falai
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "2/4 Falai.app"
APP=build/Falai.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/Falai" "$APP/Contents/MacOS/Falai"
cp -R "$BIN_DIR/whisper.framework" "$APP/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Falai"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# Modelo do item de login: o interruptor "Abrir no login" dos Ajustes usa o mesmo do instalar.sh.
cp scripts/dev.falai.plist.template "$APP/Contents/Resources/"
VERSION="$(git describe --tags --always 2>/dev/null || echo dev)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Falaí</string>
  <key>CFBundleDisplayName</key><string>Falaí</string>
  <key>CFBundleIdentifier</key><string>dev.marcofilho.falai</string>
  <key>CFBundleExecutable</key><string>Falai</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Para transformar sua fala em texto. O áudio fica no seu Mac e não é gravado.</string>
</dict>
</plist>
PLIST

if security find-identity -v -p codesigning | grep -q "Falai Dev"; then
  IDENTITY="Falai Dev"
else
  IDENTITY="-"
fi
echo "3/4 assinatura ($IDENTITY)"
codesign --force --deep --sign "$IDENTITY" "$APP" >/dev/null
echo "4/4 pronto: $PWD/$APP"
