#!/bin/zsh
# Builds Den.app (release) into build/, and with --install copies it to ~/Applications and opens it.
# Usage: tools/build_app.sh [--install] [--debug]
set -e
ROOT=$(cd ${0:A:h}/.. && pwd); cd $ROOT
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
CONFIG=release; [[ " $* " == *" --debug "* ]] && CONFIG=debug
swift build -c $CONFIG --product Den
swift build -c $CONFIG --product den-hook
BIN=$(swift build -c $CONFIG --show-bin-path)
APP=$ROOT/build/Den.app
rm -rf $APP; mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp $BIN/Den $BIN/den-hook $APP/Contents/MacOS/
mkdir -p $APP/Contents/Resources/bin && cp $ROOT/tools/den $APP/Contents/Resources/bin/den
cp -R $BIN/Den_Den.bundle $APP/Contents/Resources/
VERSION=$(git describe --tags --always 2>/dev/null || echo 0.1)
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Den</string>
  <key>CFBundleDisplayName</key><string>Den</string>
  <key>CFBundleIdentifier</key><string>dev.den.Den</string>
  <key>CFBundleExecutable</key><string>Den</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${DEN_VERSION:-0.1}</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>dev.den.Den</string>
    <key>CFBundleURLSchemes</key><array><string>den</string></array>
  </dict></array>
  <key>NSAppleEventsUsageDescription</key><string>Den runs your command-line tools.</string>
</dict></plist>
PLIST
# App icon from the default pet, drawn by the app's own renderer.
ICON=$ROOT/build/icon; rm -rf $ICON; mkdir -p $ICON/AppIcon.iconset
$APP/Contents/MacOS/Den --render-icon $ICON/icon_1024.png byte
for s in 16 32 128 256 512; do
  sips -z $s $s $ICON/icon_1024.png --out $ICON/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) $ICON/icon_1024.png --out $ICON/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $ICON/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns
codesign --force --deep --sign - $APP >/dev/null 2>&1 || echo "warning: ad-hoc signing failed"
echo "Built $APP"
if [[ " $* " == *" --install "* ]]; then
  mkdir -p ~/Applications
  pkill -x Den 2>/dev/null && sleep 1 || true
  rm -rf ~/Applications/Den.app
  cp -R $APP ~/Applications/Den.app
  # Only the installed copy should own den:// links.
  LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  $LSREG -u $APP >/dev/null 2>&1 || true
  $LSREG -f ~/Applications/Den.app >/dev/null 2>&1 || true
  echo "Installed ~/Applications/Den.app"
  if [[ " $* " == *" --background "* ]]; then open -g ~/Applications/Den.app; else open ~/Applications/Den.app; fi
fi
