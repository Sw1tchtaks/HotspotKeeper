# HotspotKeeper для iPad

Возвращает iPad на Личный хотспот iPhone при обрыве: по Bluetooth будит хотспот
iPhone и подключает к нему iPad. Версия для Mac —
[Sw1tchtaks/HotspotKeeper](https://github.com/Sw1tchtaks/HotspotKeeper).

## Как работает

1. Приватный фреймворк **Sharing** (`SFRemoteHotspotSession`) находит iPhone по
   Bluetooth LE и вызывает `enableHotspotForDevice:` — тот же механизм Instant
   Hotspot, что у меню Wi‑Fi. В ответ приходят имя сети и пароль.
2. `NEHotspotConfiguration` подключает iPad к этой сети.

Весь приватный API — в `HotspotBridge.m`, остальное — SwiftUI (`*.swift`).

## Ограничения iOS (проверено на iPad, iPadOS 26)

- **Окно «Подключиться?»** iOS показывает при каждом подключении из кода — обойти
  нельзя. Поэтому переподключение = одно нажатие.
- **Нет постоянной работы в фоне**: iOS усыпляет приложение через ~20 с после
  сворачивания. Страж запускается автоматизацией **Команд** в момент обрыва.
- Без `apply` iPad к разбуженному хотспоту сам не подключается.

## Автозапуск из Команд

Команды → Автоматизация → «+» → **Wi‑Fi** → сеть хотспота → **«Отключена»** →
«Запускать сразу» → действие **«Переподключить к хотспоту»** (HotspotKeeper).
Запасной вариант — действие «Открыть URL» `hotspotkeeper://reconnect`.

## Установка

В [релизах](https://github.com/Sw1tchtaks/HotspotKeeper-iPad/releases) —
**неподписанный** `.ipa`. Подпиши своим сертификатом разработчика (Sideloadly,
AltStore, Xcode и т.п.). В App ID/профиле нужны возможности:

- **Hotspot Configuration**
- **Access WiFi Information**

Требования: iPadOS/iOS 17+, iPhone и iPad с одним Apple ID или в одной семье,
Bluetooth включён на обоих.

## Сборка

Нужен Xcode (используются `swiftc`, `clang`, `actool`,
`appintentsmetadataprocessor`, Xcode-проект не нужен):

```bash
./build.sh            # → HotspotKeeper-iPad-<версия>-unsigned.ipa
```

Иконка: `swift render_icon.swift` рисует `icon.png` (1024×1024).

## Важно

Используется приватный API Apple: в App Store такое не пропустят, поведение может
измениться с обновлением iOS. Используйте на свой риск.
