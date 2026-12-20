#!/bin/bash
# Double-click to build "USB Installer Creator.app" (universal x86_64 + arm64, macOS 11+).
# Copyright (c) 2026 chris1111. All rights reserved.

cd "$(dirname "$0")" || exit 1

APP_NAME="USB Installer Creator"
BUILD="build"
APP="$BUILD/$APP_NAME.app"

echo "Checking localizations..."
for f in Resources/*.lproj/Localizable.strings; do
    plutil -lint -s "$f" || { echo "Invalid strings file: $f"; exit 1; }
done

echo "Building $APP_NAME..."
rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD/obj"

swiftc -O -target x86_64-apple-macos11.0 Sources/main.swift -o "$BUILD/obj/x86_64" || { echo "x86_64 build failed"; exit 1; }
if swiftc -O -target arm64-apple-macos11.0 Sources/main.swift -o "$BUILD/obj/arm64"; then
    lipo -create "$BUILD/obj/x86_64" "$BUILD/obj/arm64" -output "$APP/Contents/MacOS/$APP_NAME" || exit 1
else
    echo "arm64 build failed, building x86_64 only"
    cp "$BUILD/obj/x86_64" "$APP/Contents/MacOS/$APP_NAME"
fi

cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp -R Resources/. "$APP/Contents/Resources/"
rm -rf "$BUILD/obj"

codesign --force --deep --sign - "$APP" || exit 1

echo "Done: $(pwd)/$APP"
# Open the build folder, except when running in GitHub Actions (CI).
if [ -z "$CI" ]; then
    open "$BUILD"
fi
