#!/bin/bash
# Сборка HotspotKeeper.app без Xcode (нужны Command Line Tools: clang + swiftc).
# Objective-C мост (приватный API Instant Hotspot) компилируется clang-ом и
# линкуется в Swift-бинарь через bridging header.
set -euo pipefail

PROJ="$HOME/FilesMac/WorkVibecode/Project/HotspotKeeper"
RES="$HOME/FilesMac/WorkVibecode/Result/HotspotKeeper"
APP="$RES/HotspotKeeper.app"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

echo "→ Компилирую Objective-C мост"
clang -c -fobjc-arc -O2 \
  -o "$BUILD/HotspotBridge.o" \
  "$PROJ/HotspotBridge.m"

echo "→ Компилирую Swift и линкую мост"
swiftc -O -framework AppKit \
  -import-objc-header "$PROJ/Bridging.h" \
  -o "$BUILD/HotspotKeeper" \
  "$PROJ/main.swift" "$BUILD/HotspotBridge.o"

echo "→ Собираю .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$PROJ/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$PROJ/AppIcon.icns" ]; then
  cp "$PROJ/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
cp "$BUILD/HotspotKeeper" "$APP/Contents/MacOS/HotspotKeeper"

echo "→ Ad-hoc подпись"
codesign --force --sign - --timestamp=none "$APP"

echo "✓ Готово: $APP"
