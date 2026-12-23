#!/bin/sh
set -e
cd "$(dirname "$0")"
APP=build/NetMeter.app
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 main.swift Panel.swift SpeedTest.swift GlassWindow.swift FrameLog.swift -o "$APP/Contents/MacOS/NetMeter"
cp Info.plist "$APP/Contents/Info.plist"
# A stable identity keeps the Location permission across rebuilds; ad-hoc ("-") loses it.
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "$APP"
