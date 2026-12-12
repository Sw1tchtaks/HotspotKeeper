<div align="center">

# 📡 HotspotKeeper

**Автоматическое переподключение Mac и iPad к Личному хотспоту iPhone**

[![macOS](https://img.shields.io/badge/macOS-000000?style=for-the-badge&logo=apple&logoColor=white)](./macOS)
[![iPadOS](https://img.shields.io/badge/iPadOS-0D96F6?style=for-the-badge&logo=apple&logoColor=white)](./iPadOS)
[![Swift](https://img.shields.io/badge/Swift-F05138?style=for-the-badge&logo=swift&logoColor=white)](#)
[![Release](https://img.shields.io/github/v/release/Sw1tchtaks/HotspotKeeper?style=for-the-badge&label=macOS%20релиз&color=2ea44f)](https://github.com/Sw1tchtaks/HotspotKeeper/releases)

</div>

---

Обе утилиты используют системный механизм **Instant Hotspot** (`Sharing.framework` / `SFRemoteHotspotSession`): по Bluetooth LE будят Личный хотспот iPhone, получают актуальные SSID + пароль и восстанавливают соединение без ручного переключения в меню Wi-Fi.

## 📂 Структура репозитория

| Папка | Платформа | Возможности | Документация | Релизы |
| --- | --- | --- | --- | --- |
| [**`macOS/`**](./macOS) | macOS | Menu bar утилита, keep-alive ping шлюза `172.20.10.1`, авто-пауза на других Wi-Fi и во сне | [macOS/README.md](./macOS/README.md) | [Все релизы `v3.x`](https://github.com/Sw1tchtaks/HotspotKeeper/releases) |
| [**`iPadOS/`**](./iPadOS) | iPadOS 17+ | Подключение через `NEHotspotConfiguration`, действие для «Команд» при обрыве Wi-Fi | [iPadOS/README.md](./iPadOS/README.md) | [`ipad-v1.0` (`.ipa`)](https://github.com/Sw1tchtaks/HotspotKeeper/releases/tag/ipad-v1.0) |

## ⚡ Быстрый старт

- **Mac:** скачайте последний релиз для macOS в разделе [Releases](https://github.com/Sw1tchtaks/HotspotKeeper/releases) или соберите из [`macOS/`](./macOS).
- **iPad:** скачайте неподписанный `.ipa` из релиза [`ipad-v1.0`](https://github.com/Sw1tchtaks/HotspotKeeper/releases/tag/ipad-v1.0) и подпишите своим сертификатом (подробности в [`iPadOS/README.md`](./iPadOS/README.md)).
