#!/bin/bash
# Builds installers for other Macs (Apple silicon and Intel, macOS 14 or later):
#   dist/Outliner-<version>.pkg  installer that puts Outliner.app into /Applications
#   dist/Outliner-<version>.dmg  disk image to drag Outliner.app into Applications
set -euo pipefail
export COPYFILE_DISABLE=1
cd "$(dirname "$0")/.."

./scripts/build-app.sh --universal
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p dist
rm -f "dist/Outliner-$VERSION.pkg" "dist/Outliner-$VERSION.dmg"

# --- .pkg --------------------------------------------------------------------
# The manual as PDF (disk image) and HTML (installer Read Me), rendered by the app itself.
build/Outliner.app/Contents/MacOS/Outliner --export-manual "$WORK/manual" Resources/Manual

mkdir -p "$WORK/root/Applications" "$WORK/resources"
cp "$WORK/manual/Outliner Manual.html" "$WORK/resources/readme.html"
cp -R build/Outliner.app "$WORK/root/Applications/"
pkgbuild --analyze --root "$WORK/root" "$WORK/components.plist" >/dev/null
# Always install into /Applications, even if another copy exists elsewhere.
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/components.plist"
COPYFILE_DISABLE=1 pkgbuild --root "$WORK/root" --component-plist "$WORK/components.plist" --install-location / \
    --identifier "$ID" --version "$VERSION" "$WORK/Outliner-component.pkg" >/dev/null

cat > "$WORK/resources/welcome.html" <<HTML
<html><body style="font-family: -apple-system; font-size: 13px">
<h2>Outliner $VERSION</h2>
<p>This installs <b>Outliner</b> into your Applications folder.</p>
<p>Outliner is an outliner for Markdown documents. When it starts for the first time it creates the folder
<i>Documents/Outliner</i> with a manual. Choose another folder any time in <b>Outliner › Settings</b>.</p>
<p>Requires macOS 14 or later, Apple silicon or Intel.</p>
<p>The next step shows the complete <b>manual</b>. It is also inside the app: <b>Help › Outliner Manual</b>.</p>
</body></html>
HTML
cat > "$WORK/resources/conclusion.html" <<HTML
<html><body style="font-family: -apple-system; font-size: 13px">
<h2>Outliner is installed</h2>
<p>Open it from the Applications folder or with Spotlight.</p>
<p><b>First start:</b> Outliner is not from the App Store. If macOS says it cannot check the app,
open <b>System Settings › Privacy &amp; Security</b>, scroll down and click <b>Open Anyway</b>.</p>
</body></html>
HTML
productbuild --synthesize --package "$WORK/Outliner-component.pkg" "$WORK/distribution.xml" >/dev/null
python3 - "$WORK/distribution.xml" "$VERSION" <<'PY'
import sys
p, version = sys.argv[1], sys.argv[2]
s = open(p).read()
extra = (f'    <title>Outliner {version}</title>\n'
         '    <welcome file="welcome.html" mime-type="text/html"/>\n'
         '    <readme file="readme.html" mime-type="text/html"/>\n'
         '    <conclusion file="conclusion.html" mime-type="text/html"/>\n'
         '    <domains enable_localSystem="true" enable_currentUserHome="false" enable_anywhere="false"/>\n'
         '    <os-version min="14.0"/>\n')
s = s.replace('<installer-gui-script minSpecVersion="1">', '<installer-gui-script minSpecVersion="1">\n' + extra, 1)
open(p, 'w').write(s)
PY
productbuild --distribution "$WORK/distribution.xml" --resources "$WORK/resources" \
    --package-path "$WORK" "dist/Outliner-$VERSION.pkg" >/dev/null

# --- .dmg --------------------------------------------------------------------
mkdir -p "$WORK/dmg"
cp -R build/Outliner.app "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
cp "$WORK/manual/Outliner Manual.pdf" "$WORK/dmg/"
cat > "$WORK/dmg/Read Me.txt" <<TXT
Outliner $VERSION — Markdown outliner for macOS 14 or later (Apple silicon and Intel)

Install: drag Outliner onto the Applications folder.

First start: Outliner is not from the App Store. If macOS says it cannot check the app,
open System Settings > Privacy & Security, scroll down and click "Open Anyway".

On first launch Outliner creates the folder Documents/Outliner with a manual inside.
Help > Outliner Manual opens it at any time. "Outliner Manual.pdf" here is the same manual to read or print.
TXT
hdiutil create -quiet -volname "Outliner $VERSION" -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO \
    "dist/Outliner-$VERSION.dmg"

echo
echo "Packages:"
ls -lh dist/Outliner-$VERSION.pkg dist/Outliner-$VERSION.dmg | awk '{print "  " $9 "  (" $5 ")"}'
