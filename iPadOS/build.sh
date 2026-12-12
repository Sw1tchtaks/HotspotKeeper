#!/bin/bash
# Сборка неподписанного .ipa HotspotKeeper для iPad (swiftc + clang + actool),
# без Xcode-проекта. Подпись — при установке своим сертификатом
# (в профиле: Hotspot Configuration + Access WiFi Information).
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
PROJ="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$HOME/FilesMac/WorkVibecode/Result/HotspotKeeper-iPad}"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios17.0"
APPBIN="HotspotKeeper"
VER="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PROJ/Info.plist")"
APP="$BUILD/Payload/$APPBIN.app"
mkdir -p "$APP"

echo "→ HotspotKeeper для iPad $VER, SDK: $(basename "$SDK")"

echo "→ Objective-C мост (приватный API)"
xcrun -sdk iphoneos clang -c -fobjc-arc -arch arm64 \
  -isysroot "$SDK" -mios-version-min=17.0 \
  -o "$BUILD/HotspotBridge.o" "$PROJ/HotspotBridge.m"

echo "→ Swift + линковка"
cat > "$BUILD/protocols.json" <<'JSON'
["AppIntent","AppEntity","TransientAppEntity","AppEnum","EntityQuery","AppShortcutsProvider","AppShortcutProviding","DynamicOptionsProvider","AppIntentsPackage","_IntentValue","_AssistantIntentsProvider"]
JSON
SWIFT_SRCS=("$PROJ/App.swift" "$PROJ/Keeper.swift" "$PROJ/SettingsView.swift")
xcrun -sdk iphoneos swiftc \
  -sdk "$SDK" -target "$TARGET" -module-name "$APPBIN" -wmo -O \
  -import-objc-header "$PROJ/Bridging-Header.h" \
  -emit-const-values-path "$BUILD/$APPBIN.swiftconstvalues" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$BUILD/protocols.json" \
  -framework SwiftUI -framework UIKit -framework Foundation -framework NetworkExtension -framework AppIntents \
  -o "$APP/$APPBIN" \
  "${SWIFT_SRCS[@]}" "$BUILD/HotspotBridge.o"

echo "→ Иконка (actool)"
xcrun actool "$PROJ/Assets.xcassets" --compile "$APP" \
  --platform iphoneos --minimum-deployment-target 17.0 \
  --target-device ipad --target-device iphone \
  --app-icon AppIcon --output-partial-info-plist "$BUILD/icon.plist" \
  --output-format human-readable-text --notices --warnings >/dev/null

cp "$PROJ/Info.plist" "$APP/Info.plist"
/usr/libexec/PlistBuddy -c "Merge $BUILD/icon.plist" "$APP/Info.plist" >/dev/null

echo "→ Метаданные App Intents (действие для Команд)"
printf '%s\n' "${SWIFT_SRCS[@]}" > "$BUILD/sources.txt"
echo "$BUILD/$APPBIN.swiftconstvalues" > "$BUILD/constvals.txt"
xcrun appintentsmetadataprocessor \
  --output "$APP" \
  --toolchain-dir "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain" \
  --module-name "$APPBIN" --sdk-root "$SDK" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
  --platform-family iOS --deployment-target 17.0 --target-triple "$TARGET" \
  --source-file-list "$BUILD/sources.txt" \
  --swift-const-vals-list "$BUILD/constvals.txt" \
  --binary-file "$APP/$APPBIN" >/dev/null 2>&1 || true
[ -f "$APP/Metadata.appintents/extract.actionsdata" ] || { echo "✗ Metadata.appintents не создан"; exit 1; }

echo "→ Ad-hoc подпись с entitlements (переподпись возьмёт их из бинарника)"
codesign -f -s - --entitlements "$PROJ/Entitlements.plist" "$APP" 2>/dev/null

mkdir -p "$OUT"
IPA="$OUT/HotspotKeeper-iPad-$VER-unsigned.ipa"
rm -f "$IPA"
( cd "$BUILD" && zip -qry "$IPA" Payload )
echo "✓ $IPA"
ls -lh "$IPA"
