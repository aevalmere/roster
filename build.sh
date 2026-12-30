#!/bin/zsh
# Builds dist/Roster.app and dist/Roster.zip for Apple silicon and Intel.
# Needs Apple's Command Line Tools: xcode-select --install
set -e
cd "${0:A:h}"
VERSION="${VERSION:-2.0.0}"
BUILD="${BUILD_DIR:-$PWD/.build}"
A="dist/Roster.app"; T=$(mktemp -d)
rm -rf dist; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$T/i.iconset"
for arch in ${=ARCHS:-arm64 x86_64}; do
  swift build -c release --product Roster --triple "$arch-apple-macosx14.0" --scratch-path "$BUILD/$arch" --force-resolved-versions
  cp "$BUILD/$arch/release/Roster" "$T/Roster-$arch"
done
lipo -create "$T"/Roster-* -output "$A/Contents/MacOS/Roster"
strip -Sx "$A/Contents/MacOS/Roster"
swiftc scripts/icon.swift -o "$T/icon"; "$T/icon" "$T/i.iconset"
iconutil -c icns "$T/i.iconset" -o "$A/Contents/Resources/AppIcon.icns"
cp scripts/roster LICENSE THIRD_PARTY_NOTICES.txt "$A/Contents/Resources/"
chmod 755 "$A/Contents/Resources/roster"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Roster</string>
<key>CFBundleIdentifier</key><string>io.github.aevalmere.roster</string>
<key>CFBundleExecutable</key><string>Roster</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDocumentsFolderUsageDescription</key><string>Sessions need this to work on projects in your Documents folder.</string>
<key>NSDesktopFolderUsageDescription</key><string>Sessions need this to work on projects on your Desktop.</string>
<key>NSDownloadsFolderUsageDescription</key><string>Sessions need this to work on files in your Downloads folder.</string>
</dict></plist>
P
codesign --force -s - "$A"
ditto -c -k --keepParent "$A" dist/Roster.zip
(cd dist && shasum -a 256 Roster.zip > Roster.zip.sha256)
rm -rf "$T"
echo "Built $A"
