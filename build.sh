#!/bin/zsh
# Builds "Glass Widgets.app": the settings app with every widget inside it.
#
#   ./build.sh                 build into build/
#   ./build.sh --install       build, then copy to /Applications and open it
#   ./build.sh --release       build, then zip it into dist/ for sharing
#
# Signing: ad-hoc by default (fine on your own Mac). To share without Gatekeeper warnings, set
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE="profile-name"   # from: xcrun notarytool store-credentials
# and run ./build.sh --release; the zip is then signed, notarized and stapled.
set -e
cd "$(dirname "$0")"

APP_NAME="Glass Widgets"
EXEC="GlassWidgets"
VERSION="${VERSION:-1.1.3}"
MIN_MACOS="26.0"
SWIFTC=(swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos$MIN_MACOS")

# Assembled and signed in a temporary folder: iCloud-synced folders (Desktop, Documents) keep adding
# Finder metadata that codesign refuses. The signed app is then copied into build/.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME.app"
HELPERS="$APP/Contents/Helpers"
AGENTS="$APP/Contents/Library/LaunchAgents"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$HELPERS" "$AGENTS"

S=Sources
SHARED=($S/Shared/WidgetShared.swift $S/Shared/HubLink.swift)

# name | folder | executable | bundle id | uses the shared look
parts=(
  "Engine|Engine|WidgetEngine|local.widgetengine|1"
  "Quote|Quote|QuoteWidget|local.quotewidget|0"
  "Net|Net|NetWidget|local.netwidget|1"
  "Clock|Clock|ClockWidget|local.clockwidget|1"
  "Sky|Sky|SkyWidget|local.skywidget|1"
  "Sys|Sys|SysWidget|local.syswidget|1"
)

for entry in $parts; do
  IFS='|' read -r name dir exe bid shared <<< "$entry"
  echo "• $exe"
  H="$HELPERS/$exe.app"
  mkdir -p "$H/Contents/MacOS" "$H/Contents/Resources"
  srcs=($S/$dir/*.swift $S/Shared/HubLink.swift)
  [[ $shared == 1 ]] && srcs+=($S/Shared/WidgetShared.swift)
  "${SWIFTC[@]}" $srcs -o "$H/Contents/MacOS/$exe"
  cp Resources/$dir/Info.plist "$H/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$H/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_MACOS" "$H/Contents/Info.plist"
  [[ -d Resources/$dir ]] && find Resources/$dir -type f ! -name Info.plist -exec cp {} "$H/Contents/Resources/" \;
  # Every part shows as Glass Widgets, with its icon, in permission prompts and Privacy & Security.
  cp Resources/Hub/AppIcon.icns "$H/Contents/Resources/"

  # Its login item, managed by macOS through the app (System Settings › General › Login Items).
  cat > "$AGENTS/$bid.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$bid</string>
  <key>BundleProgram</key><string>Contents/Helpers/$exe.app/Contents/MacOS/$exe</string>
  <key>AssociatedBundleIdentifiers</key><array><string>local.widgethub</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
done

echo "• $EXEC (settings app)"
"${SWIFTC[@]}" $S/Hub/*.swift $S/Shared/HubLink.swift -o "$APP/Contents/MacOS/$EXEC"
cp Resources/Hub/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_MACOS" "$APP/Contents/Info.plist"
cp Resources/Hub/AppIcon.icns "$APP/Contents/Resources/"

# Sign inside-out: helpers first, then the app.
if [[ -n "$SIGN_IDENTITY" ]]; then
  SIGN=(codesign --force --timestamp --options runtime --entitlements Resources/entitlements.plist --sign "$SIGN_IDENTITY")
else
  SIGN=(codesign --force --sign -)
fi
xattr -cr "$APP"
for h in "$HELPERS"/*.app; do "${SIGN[@]}" "$h" 2>&1 | grep -v "replacing existing signature" >&2 || true; done
"${SIGN[@]}" "$APP" 2>&1 | grep -v "replacing existing signature" >&2 || true
codesign --verify --deep --strict "$APP"       # stops the build here if signing didn't work
mkdir -p build
rm -rf "build/$APP_NAME.app"
ditto "$STAGE/$APP_NAME.app" "build/$APP_NAME.app"
CLEAN="$STAGE/$APP_NAME.app"     # the signed app, outside iCloud: install and zip from this one
APP="build/$APP_NAME.app"
echo "Built $APP"

case "$1" in
  --install)
    # By bundle ID: every part of the app is named Glass Widgets, so quitting by name is ambiguous.
    osascript -e 'quit app id "local.widgethub"' 2>/dev/null || true
    # Wait until it has really gone: opened while still quitting, macOS just shows the old one.
    for _ in {1..50}; do pgrep -x "$EXEC" >/dev/null || break; sleep 0.1; done
    rm -rf "/Applications/$APP_NAME.app"
    # Copied from build/ (on the iCloud Desktop) it would pick up Finder metadata that breaks the
    # signature, and macOS then refuses to start the widgets' login items.
    ditto --norsrc --noextattr "$CLEAN" "/Applications/$APP_NAME.app"
    codesign --verify --deep --strict "/Applications/$APP_NAME.app"
    open "/Applications/$APP_NAME.app"
    echo "Installed /Applications/$APP_NAME.app"
    ;;
  --release)
    mkdir -p dist
    ZIP="dist/GlassWidgets-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --norsrc --noextattr --keepParent "$CLEAN" "$ZIP"
    if [[ -n "$SIGN_IDENTITY" && -n "$NOTARY_PROFILE" ]]; then
      xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
      xcrun stapler staple "$CLEAN"
      rm -f "$ZIP"; ditto -c -k --norsrc --noextattr --keepParent "$CLEAN" "$ZIP"
    fi
    echo "Release: $ZIP"
    ;;
esac
