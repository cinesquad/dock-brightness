#!/bin/zsh
set -e
cd "$(dirname "$0")"
A="Dock Brightness.app"; rm -rf "$A" ddc.o; mkdir -p "$A/Contents/MacOS"
clang -O2 -fobjc-arc -mmacosx-version-min=14.0 -c ddc.m -o ddc.o
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -import-objc-header ddc.h main.swift ddc.o -framework Cocoa -framework Carbon -framework IOKit -framework ServiceManagement -o "$A/Contents/MacOS/DockBrightness"
cp Info.plist "$A/Contents/"; rm ddc.o
codesign --force --sign - "$A"; echo "built $A"
