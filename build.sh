#!/bin/sh
# sh build.sh          app for this Mac, in build/
# sh build.sh release  zip for sharing, in build/release/
set -e
cd "$(dirname "$0")"
MIN=$(plutil -extract LSMinimumSystemVersion raw Info.plist)

compile() {  # arch, output
    swiftc -O -swift-version 5 -target "$1-apple-macos$MIN" \
        main.swift Panel.swift SpeedTest.swift GlassWindow.swift FrameLog.swift -o "$2"
}

if [ "$1" = release ]; then
    OUT=build/release
    APP=$OUT/NetMeter.app
    rm -rf "$OUT"
    mkdir -p "$APP/Contents/MacOS"
    compile arm64 "$OUT/arm64" & ARM=$!
    compile x86_64 "$OUT/x86_64" & INTEL=$!
    wait $ARM
    wait $INTEL
    lipo -create "$OUT/arm64" "$OUT/x86_64" -output "$APP/Contents/MacOS/NetMeter"
    rm "$OUT/arm64" "$OUT/x86_64"
    cp Info.plist "$APP/Contents/Info.plist"
    # ad-hoc on purpose: a development certificate would publish its owner's email
    codesign --force --sign - "$APP"
    ZIP=NetMeter-$(plutil -extract CFBundleShortVersionString raw Info.plist).zip
    ditto -c -k --norsrc --keepParent "$APP" "$OUT/$ZIP"
    (cd "$OUT" && shasum -a 256 "$ZIP" > SHA256SUMS.txt)
    echo "$OUT/$ZIP"
    exit
fi

APP=build/NetMeter.app
mkdir -p "$APP/Contents/MacOS"
compile "$(uname -m)" "$APP/Contents/MacOS/NetMeter"
cp Info.plist "$APP/Contents/Info.plist"
# A stable identity keeps the Location permission across rebuilds; ad-hoc ("-") loses it.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "$APP"
