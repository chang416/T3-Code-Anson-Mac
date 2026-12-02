#!/bin/bash
set -e
cd "$(dirname "$0")"
mkdir -p bin
ARCH="$(uname -m)"
swiftc -O -swift-version 5 -target "${ARCH}-apple-macosx14.0" Sources/*.swift -o bin/mac-pilot.new \
  -framework AppKit -framework ApplicationServices -framework ScreenCaptureKit -framework Vision -framework Carbon
codesign --force --sign - --identifier com.local.mac-pilot bin/mac-pilot.new
mv bin/mac-pilot.new bin/mac-pilot
echo "built $(bin/mac-pilot --version)"
