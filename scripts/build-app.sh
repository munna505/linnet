#!/bin/zsh
# Builds a release Linnet.app into ./build and optionally installs to /Applications.
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Linnet.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Linnet "$APP/Contents/MacOS/Linnet"
if [ ! -f Resources/AppIcon.icns ]; then
  T=$(mktemp -d); swift scripts/make-icon.swift "$T/AppIcon.iconset"
  iconutil -c icns "$T/AppIcon.iconset" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/Fonts "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Linnet</string>
  <key>CFBundleDisplayName</key><string>Linnet</string>
  <key>CFBundleIdentifier</key><string>local.linnet</string>
  <key>CFBundleExecutable</key><string>Linnet</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>ATSApplicationFontsPath</key><string>Fonts</string>
  <key>NSMicrophoneUsageDescription</key><string>Linnet uses the microphone for voice dictation in the chat box.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Linnet converts your speech to text in the chat box.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Folder</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string></array>
  </dict></array>
</dict></plist>
PLIST
# Sign with a stable identity so macOS permissions (Screen Recording etc.) survive rebuilds.
IDENT=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | awk '{print $2}')
if [ -n "$IDENT" ]; then codesign --force --sign "$IDENT" "$APP"; else codesign --force --sign - "$APP"; fi
if [ "$1" = "--install" ]; then
  rm -rf "/Applications/Linnet.app"; cp -R "$APP" /Applications/
  echo "Installed to /Applications/Linnet.app"
fi
echo "Built $APP"
