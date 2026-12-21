#!/bin/zsh
# Builds a release Linnet.app into ./build and optionally installs to /Applications.
#   --install  also copy to /Applications
#   --dmg      build the release download instead: universal (Apple Silicon + Intel), ad-hoc signed so no
#              personal signing identity ships, packed as build/Linnet-<version>.dmg. Never installed.
#   --demo     build "Linnet Demo.app" instead: separate bundle id/settings, made-up data,
#              bundled replay CLI (see scripts/demo/README.md). Never installed.
set -e
VERSION=0.1.1; BUILD=2
cd "$(dirname "$0")/.."
DEMO=0; INSTALL=0; DMG=0
for a in "$@"; do
  case "$a" in
    --demo) DEMO=1 ;;
    --install) INSTALL=1 ;;
    --dmg) DMG=1 ;;
  esac
done
ARCHS=()
if [ $DMG = 1 ]; then
  if [ $DEMO = 1 ] || [ $INSTALL = 1 ]; then echo "--dmg can't be combined with --demo or --install" >&2; exit 1; fi
  ARCHS=(--arch arm64 --arch x86_64)
fi
swift build -c release $ARCHS
BIN=$(swift build -c release $ARCHS --show-bin-path)
if [ $DEMO = 1 ]; then
  APP="build/Linnet Demo.app"; NAME="Linnet Demo"; BUNDLE_ID="local.linnet.demo"
else
  APP=build/Linnet.app; [ $DMG = 1 ] && APP=build/dmg/Linnet.app
  NAME="Linnet"; BUNDLE_ID="local.linnet"
fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Linnet" "$APP/Contents/MacOS/Linnet"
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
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
if [ -n "$IDENT" ] && [ $DMG = 0 ]; then codesign --force --sign "$IDENT" "$APP"; else codesign --force --sign - "$APP"; fi
if [ $INSTALL = 1 ] && [ $DEMO = 0 ]; then
  rm -rf "/Applications/Linnet.app"; cp -R "$APP" /Applications/
  echo "Installed to /Applications/Linnet.app"
fi
if [ $DMG = 1 ]; then
  ln -sfn /Applications build/dmg/Applications
  OUT="build/Linnet-$VERSION.dmg"; rm -f "$OUT"
  hdiutil create -quiet -volname "Linnet $VERSION" -srcfolder build/dmg -format UDZO "$OUT"
  rm -rf build/dmg
  APP="$OUT"
fi
echo "Built $APP"
