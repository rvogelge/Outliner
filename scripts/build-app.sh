#!/bin/bash
# Builds build/Outliner.app.
#   --universal  Apple silicon + Intel binary (used for packages)
#   --install    also copy the app to ~/Applications
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=0; INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --universal) UNIVERSAL=1 ;;
        --install) INSTALL=1 ;;
    esac
done

if [[ $UNIVERSAL == 1 ]]; then
    BINS=()
    for arch in arm64 x86_64; do
        swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch"
        BINS+=("$(swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch" --show-bin-path)/Outliner")
    done
    mkdir -p .build/universal
    lipo -create -output .build/universal/Outliner "${BINS[@]}"
    BINARY=.build/universal/Outliner
else
    swift build -c release
    BINARY=.build/release/Outliner
fi
if [[ ! -f Resources/AppIcon.icns || Resources/AppIcon.png -nt Resources/AppIcon.icns ]]; then
    swift scripts/make-icon.swift Resources/AppIcon.png Resources/AppIcon.icns
fi

APP=build/Outliner.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Outliner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Manual "$APP/Contents/Resources/Manual"
xattr -cr "$APP"
codesign --force --deep --sign - "$APP" >/dev/null
echo "Built $PWD/$APP ($(lipo -archs "$APP/Contents/MacOS/Outliner"))"

if [[ $INSTALL == 1 ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Outliner.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "Installed to ~/Applications/Outliner.app"
fi
