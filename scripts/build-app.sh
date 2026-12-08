#!/bin/zsh
# Builds a release Linnet.app into ./build and optionally installs to /Applications.
#   --install  also copy to /Applications
#   --demo     build "Linnet Demo.app" instead: separate bundle id/settings, made-up data,
#              bundled replay CLI (see scripts/demo/README.md). Never installed.
set -e
cd "$(dirname "$0")/.."
DEMO=0; INSTALL=0
for a in "$@"; do
  case "$a" in
    --demo) DEMO=1 ;;
    --install) INSTALL=1 ;;
  esac
done
swift build -c release
if [ $DEMO = 1 ]; then
  APP="build/Linnet Demo.app"; NAME="Linnet Demo"; BUNDLE_ID="local.linnet.demo"
else
  APP=build/Linnet.app; NAME="Linnet"; BUNDLE_ID="local.linnet"
fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Linnet "$APP/Contents/MacOS/Linnet"
if [ $DEMO = 1 ]; then
  cp scripts/demo/fake-claude "$APP/Contents/Resources/fake-claude"
  chmod +x "$APP/Contents/Resources/fake-claude"
fi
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
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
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
if [ $INSTALL = 1 ] && [ $DEMO = 0 ]; then
  rm -rf "/Applications/Linnet.app"; cp -R "$APP" /Applications/
  echo "Installed to /Applications/Linnet.app"
fi
echo "Built $APP"
