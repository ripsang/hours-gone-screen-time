#!/bin/sh
# Build "Hours Gone.app" and a .dmg in app/dist/. Run from anywhere.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
APP_DIR="$ROOT/app"
DIST="$APP_DIR/dist"
NAME="Hours Gone"
APP="$DIST/$NAME.app"
DMG="$DIST/Hours-Gone-Screen-Time-Report.dmg"

cd "$APP_DIR"
# One universal binary: Apple Silicon and Intel.
ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS
BIN=$(swift build -c release $ARCHS --show-bin-path)/ScreenTimeReport

rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp "$APP_DIR/packaging/Info.plist" "$APP/Contents/"
cp "$APP_DIR/packaging/icon.icns" "$ROOT/shared/report.html" \
   "$ROOT/shared/categories.default.json" "$ROOT/shared/app-names.default.json" "$APP/Contents/Resources/"
# A tag such as v0.2.0 (GITHUB_REF_NAME in CI) sets the app version.
# Other builds keep the version in Info.plist.
case "${GITHUB_REF_NAME:-}" in
v[0-9]*)
    PLIST="$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${GITHUB_REF_NAME#v}" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${GITHUB_RUN_NUMBER:-1}" "$PLIST"
    ;;
esac
# Ad-hoc signature: free, but users must right-click > Open the first time.
codesign --force --sign - "$APP"

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
cp "$APP_DIR/packaging/dmg-background.tiff" "$STAGE/.background/background.tiff"

# Build a writable image first, so Finder can save the window layout into it.
RW="$STAGE.rw.dmg"
hdiutil detach "/Volumes/$NAME" -force -quiet 2>/dev/null || true
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE" -ov -format UDRW "$RW"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$RW"
# Finder can need a moment to list the new volume. Wait for it, or the styling fails with error -1728.
for i in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(osascript -e "tell application \"Finder\" to exists disk \"$NAME\"" 2>/dev/null)" = "true" ] && break
    sleep 1
done
# Window 660x400 plus the title bar. Icons sit on the arrow drawn in the background.
if ! osascript <<EOF
tell application "Finder"
    tell disk "$NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 860, 520}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "$NAME.app" of container window to {180, 190}
        set position of item "Applications" of container window to {480, 190}
        -- A Finder that shows hidden files would draw this folder in the window. Move it out of sight.
        try
            set position of item ".background" of container window to {1000, 1000}
        end try
        update without registering applications
        delay 2
        close
    end tell
end tell
EOF
then
    echo "WARNING: Finder styling failed. The dmg has the plain default layout." >&2
fi
# macOS makes .fseventsd on the mounted image. A Finder that shows hidden files would draw it.
rm -rf "/Volumes/$NAME/.fseventsd"
sync
# Detach can fail while Finder still holds the volume, so retry.
for i in 1 2 3 4 5; do
    hdiutil detach "/Volumes/$NAME" -quiet && break
    sleep 2
done
hdiutil convert -quiet "$RW" -ov -format UDZO -o "$DMG"
rm -rf "$STAGE" "$RW"
echo "built $DMG"
du -sh "$APP" "$DMG"
