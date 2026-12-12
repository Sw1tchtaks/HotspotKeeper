#!/bin/bash
# Сборка HotspotKeeper.app без Xcode (нужны Command Line Tools: clang + swiftc).
# Objective-C мост (приватный API Instant Hotspot) компилируется clang-ом и
# линкуется в Swift-бинарь через bridging header.
#
# Результат кладётся в Result/ (готовый продукт) и ставится копией в
# ~/Applications (чтобы запускался как обычное приложение из Spotlight/Launchpad).
set -euo pipefail

PROJ="$(cd "$(dirname "$0")" && pwd)"
RES="$HOME/FilesMac/WorkVibecode/Result/HotspotKeeper"
APP="$RES/HotspotKeeper.app"
INSTALL="${INSTALL:-/Applications/HotspotKeeper.app}"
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

assemble() {   # $1 = путь к .app
  local app="$1"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$PROJ/Info.plist" "$app/Contents/Info.plist"
  [ -f "$PROJ/AppIcon.icns" ] && cp "$PROJ/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
  cp "$BUILD/HotspotKeeper" "$app/Contents/MacOS/HotspotKeeper"
  codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1
}

echo "→ Собираю .app в Result"
assemble "$APP"
rm -f "$RES/HotspotKeeper.zip" "$RES/HotspotKeeper.dmg"
mkdir -p "$BUILD/dmg"
ditto "$APP" "$BUILD/dmg/HotspotKeeper.app"
ln -s /Applications "$BUILD/dmg/Applications"
hdiutil create -volname "HotspotKeeper" -srcfolder "$BUILD/dmg" -ov -format UDZO "$RES/HotspotKeeper.dmg" >/dev/null

echo "→ Устанавливаю в /Applications"
assemble "$INSTALL"
# убрать старую копию из ~/Applications, если осталась
rm -rf "$HOME/Applications/HotspotKeeper.app"

echo "✓ Готово:"
echo "   продукт:   $APP"
echo "   установка: $INSTALL"
