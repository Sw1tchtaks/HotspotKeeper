// HotspotKeeper — menu bar утилита, которая держит подключение Mac к Личному
// хотспоту iPhone и при обрыве сама переподключает.
//
// Принцип: приложение НЕ подключается само, пока ты хоть раз сам не подключишься
// к хотспоту. Как только Mac оказывается в подсети хотспота (172.20.10.x) — страж
// «взводится» и дальше:
//   1) keep-alive: ping на шлюз 172.20.10.1, чтобы iPhone не усыплял раздачу;
//   2) авто-переподключение при обрыве — через системный механизм Instant Hotspot:
//      по Bluetooth будит iPhone (класс SFRemoteHotspotSession из приватного
//      Sharing.framework — тот самый, что и меню Wi-Fi), получает живые SSID+пароль
//      и подключается обычным networksetup.
//
// Переподключается ТОЛЬКО когда другой рабочей сети нет. Если Mac ушёл на знакомую
// Wi-Fi (например, домашнюю) — страж уходит в паузу и не мешает.
//
// Геолокация НЕ используется: факт «мы на хотспоте» определяется по подсети.

import AppKit
import Foundation

// MARK: - Конфигурация

let kTargetSSID = "ShiniruPhone"        // имя сети хотспота (для join/детекта)
let kTargetDevice = "ShiniruPhone"      // имя iPhone для пробуждения по Bluetooth
let kHotspotPrefix = "172.20.10."       // подсеть Личного хотспота iPhone
let kGateway = "172.20.10.1"            // шлюз хотспота
let kTickSeconds: Int = 3               // период опроса/keep-alive
let kWakeTimeout: TimeInterval = 25     // ожидание отклика телефона по Bluetooth (с ретраями)
let kBundleID = "com.shiniru.hotspotkeeper"

let logURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("FilesMac/WorkVibecode/Project/HotspotKeeper")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("keeper.log")
}()

// MARK: - Утилиты запуска процессов

@discardableResult
func shell(_ path: String, _ args: [String], timeout: TimeInterval = 5) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "") }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); usleep(200_000); if p.isRunning { p.interrupt() } }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let out = String(data: data, encoding: .utf8) ?? ""
    return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
}

func log(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(msg)\n"
    if let data = line.data(using: .utf8) {
        if let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile(); fh.write(data); try? fh.close()
        } else {
            try? data.write(to: logURL)
        }
    }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
       let size = attrs[.size] as? Int, size > 300_000,
       let all = try? String(contentsOf: logURL, encoding: .utf8) {
        let tail = String(all.suffix(150_000))
        try? tail.data(using: .utf8)?.write(to: logURL)
    }
}

// MARK: - Сетевые проверки

func wifiInterface() -> String {
    let r = shell("/usr/sbin/networksetup", ["-listallhardwareports"], timeout: 4)
    let lines = r.out.components(separatedBy: "\n")
    for (i, l) in lines.enumerated() where l.contains("Hardware Port: Wi-Fi") && i + 1 < lines.count {
        let dev = lines[i + 1]
        if let range = dev.range(of: "Device: ") {
            return String(dev[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
    }
    return "en0"
}

func currentIP(_ iface: String) -> String? {
    let r = shell("/usr/sbin/ipconfig", ["getifaddr", iface], timeout: 2)
    return (r.status == 0 && !r.out.isEmpty) ? r.out : nil
}

func pingGateway() -> Bool {
    let r = shell("/sbin/ping", ["-c", "1", "-W", "1500", kGateway], timeout: 3)
    return r.status == 0
}

// Подключение к Wi-Fi сети обычным networksetup (с живым паролем от телефона).
@discardableResult
func joinWiFi(_ iface: String, ssid: String, password: String?) -> Bool {
    guard !ssid.isEmpty else { return false }
    var args = ["-setairportnetwork", iface, ssid]
    if let p = password, !p.isEmpty { args.append(p) }
    let r = shell("/usr/sbin/networksetup", args, timeout: 15)
    if r.status != 0 { return false }
    let low = r.out.lowercased()
    if low.contains("could not find") || low.contains("failed to join") || low.contains("error:") {
        return false
    }
    return true
}

// MARK: - Автозапуск при входе (LaunchAgent)

let loginPlistURL: URL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(kBundleID).plist")

func isLoginEnabled() -> Bool {
    FileManager.default.fileExists(atPath: loginPlistURL.path)
}

func setLoginEnabled(_ on: Bool) {
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    if on {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(kBundleID)</string>
            <key>ProgramArguments</key>
            <array><string>\(exe)</string></array>
            <key>RunAtLoad</key><true/>
            <key>ProcessType</key><string>Background</string>
        </dict>
        </plist>
        """
        try? FileManager.default.createDirectory(at: loginPlistURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? plist.data(using: .utf8)?.write(to: loginPlistURL)
        let uid = String(getuid())
        shell("/bin/launchctl", ["bootstrap", "gui/\(uid)", loginPlistURL.path], timeout: 5)
        log("автозапуск включён")
    } else {
        let uid = String(getuid())
        shell("/bin/launchctl", ["bootout", "gui/\(uid)/\(kBundleID)"], timeout: 5)
        try? FileManager.default.removeItem(at: loginPlistURL)
        log("автозапуск выключен")
    }
}

// MARK: - Состояние стража

enum KeeperState {
    case waiting        // ждём, пока пользователь сам подключится к хотспоту
    case active         // на хотспоте, держим соединение
    case reconnecting   // идёт пробуждение/переподключение
    case paused         // Mac на другой сети — не мешаем
    case stopped        // выключен пользователем
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let worker = DispatchQueue(label: "hotspotkeeper.worker")
    private var timer: DispatchSourceTimer?

    private var iface = "en0"
    private var state: KeeperState = .waiting
    private var lastDetail = ""

    private var armed = false                  // взвелись ли (был ручной коннект)
    private var bridge: HotspotBridge?         // держим мост живым на время операции
    private var reconnectStartedAt: Date?
    private var lastReconnectAttempt: Date?
    private var reconnectFails = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let bid = Bundle.main.bundleIdentifier ?? kBundleID
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            log("уже запущен другой экземпляр — выходим")
            NSApp.terminate(nil)
            return
        }

        iface = wifiInterface()
        let api = HotspotBridge.apiAvailable() ? "есть" : "НЕТ"
        log("HotspotKeeper запущен (интерфейс \(iface), цель \(kTargetSSID), SFRemoteHotspotSession: \(api))")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        refreshUI(state: state, detail: "запуск…")

        startTimer()
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: worker)
        t.schedule(deadline: .now() + 1, repeating: .seconds(kTickSeconds))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func reconnectCooldown() -> TimeInterval {
        switch reconnectFails {
        case 0: return 5
        case 1: return 10
        case 2: return 20
        case 3: return 40
        default: return 60
        }
    }

    private func pushUI(_ detail: String) {
        lastDetail = detail
        let s = state
        DispatchQueue.main.async { [weak self] in self?.refreshUI(state: s, detail: detail) }
    }

    // MARK: Основной цикл (worker-очередь, можно блокировать)
    private func tick() {
        if state == .stopped { return }

        // сторож зависшего переподключения
        if state == .reconnecting {
            if let s = reconnectStartedAt, Date().timeIntervalSince(s) > 45 {
                log("переподключение зависло — сброс")
                reconnectStartedAt = nil
                bridge = nil
                state = .waiting
            } else {
                return
            }
        }

        let ip = currentIP(iface)
        let hot = ip?.hasPrefix(kHotspotPrefix) ?? false
        let hasOtherNet = (ip != nil) && !hot
        var detail = ""

        switch state {
        case .stopped, .reconnecting:
            return
        case .waiting:
            if hot {
                state = .active; armed = true; reconnectFails = 0
                log("на хотспоте — страж взведён")
                detail = "держу \(kTargetSSID)"
            } else {
                detail = "ожидание"
            }
        case .paused:
            if hot {
                state = .active; armed = true; reconnectFails = 0
                log("снова на хотспоте — страж взведён")
                detail = "держу \(kTargetSSID)"
            } else {
                detail = "пауза"
            }
        case .active:
            if hot {
                _ = pingGateway()      // keep-alive против усыпления раздачи
                reconnectFails = 0
                detail = "держу \(kTargetSSID)"
            } else if hasOtherNet {
                state = .paused
                log("Mac на другой сети (\(ip ?? "?")) — пауза")
                detail = "пауза"
            } else {
                // потеряли хотспот и другой рабочей сети нет
                if armed {
                    let cooldown = reconnectCooldown()
                    if let last = lastReconnectAttempt, Date().timeIntervalSince(last) < cooldown {
                        detail = "жду повтора…"
                    } else {
                        startReconnect(force: false, reason: "связь с \(kTargetSSID) потеряна")
                        return
                    }
                } else {
                    state = .waiting
                    detail = "ожидание"
                }
            }
        }

        pushUI(detail)
    }

    // MARK: Переподключение (worker)
    private func startReconnect(force: Bool, reason: String) {
        guard state != .reconnecting else { return }
        state = .reconnecting
        reconnectStartedAt = Date()
        lastReconnectAttempt = Date()
        log("\(reason) — бужу \(kTargetDevice) по Bluetooth…")
        pushUI("бужу телефон…")

        guard HotspotBridge.apiAvailable() else {
            log("SFRemoteHotspotSession недоступен — пробую прямое подключение")
            _ = joinWiFi(iface, ssid: kTargetSSID, password: nil)
            finishReconnect()
            return
        }

        let b = HotspotBridge()
        bridge = b
        DispatchQueue.main.async { [weak self] in
            b.wakeTarget(kTargetDevice, timeout: kWakeTimeout) { ssid, pw, err in
                guard let self = self else { return }
                self.worker.async { self.handleWake(ssid: ssid, pw: pw, err: err) }
            }
        }
    }

    private func handleWake(ssid: String?, pw: String?, err: String?) {
        if let ssid = ssid, !ssid.isEmpty {
            log("телефон включил раздачу: \(ssid) — подключаюсь")
            pushUI("подключаюсь к \(ssid)…")
            let ok = joinWiFi(iface, ssid: ssid, password: pw)
            log(ok ? "команда подключения к \(ssid) отправлена" : "подключение к \(ssid) не подтвердилось")
        } else {
            log("не удалось разбудить по Bluetooth: \(err ?? "нет ответа") — пробую прямое подключение")
            pushUI("пробую напрямую…")
            _ = joinWiFi(iface, ssid: kTargetSSID, password: nil)
        }
        finishReconnect()
    }

    private func finishReconnect() {
        bridge = nil
        reconnectStartedAt = nil

        var hot = false
        for _ in 0..<6 {
            if currentIP(iface)?.hasPrefix(kHotspotPrefix) ?? false { hot = true; break }
            usleep(1_000_000)
        }

        if hot {
            state = .active; armed = true; reconnectFails = 0
            log("на хотспоте — страж взведён")
            pushUI("держу \(kTargetSSID)")
        } else {
            reconnectFails += 1
            let ip = currentIP(iface)
            let hasOther = (ip != nil) && !(ip!.hasPrefix(kHotspotPrefix))
            if hasOther {
                state = .paused
                log("переподключиться не вышло, Mac на другой сети (\(ip ?? "?")) — пауза")
                pushUI("пауза")
            } else {
                state = armed ? .active : .waiting   // tick повторит с бэкоффом
                log("переподключиться не вышло — повтор позже")
                pushUI("жду повтора…")
            }
        }
    }

    // MARK: UI (главный поток)
    private func refreshUI(state: KeeperState, detail: String) {
        lastDetail = detail
        let symbol: String
        switch state {
        case .active:       symbol = "antenna.radiowaves.left.and.right"
        case .reconnecting: symbol = "arrow.triangle.2.circlepath"
        case .waiting:      symbol = "antenna.radiowaves.left.and.right.slash"
        case .paused:       symbol = "pause.circle"
        case .stopped:      symbol = "power"
        }
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "HotspotKeeper") {
            img.isTemplate = true
            statusItem.button?.image = img
        }
        statusItem.button?.toolTip = "HotspotKeeper — \(detail)"
        statusItem.menu = buildMenu(state: state, detail: detail)
    }

    private func statusLine(_ state: KeeperState, _ detail: String) -> String {
        switch state {
        case .active:       return "● Активен — \(detail)"
        case .reconnecting: return "↻ \(detail)"
        case .waiting:      return "○ Ожидание — подключись к \(kTargetSSID)"
        case .paused:       return "⏸ Пауза — Mac на другой сети"
        case .stopped:      return "◼ Выключен"
        }
    }

    private func buildMenu(state: KeeperState, detail: String) -> NSMenu {
        let menu = NSMenu()

        let status = NSMenuItem(title: statusLine(state, detail), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let onItem = NSMenuItem(title: "Страж включён", action: #selector(toggleEnabled), keyEquivalent: "")
        onItem.target = self
        onItem.state = (state == .stopped) ? .off : .on
        menu.addItem(onItem)

        let reconnectItem = NSMenuItem(title: "Переподключиться сейчас",
                                       action: #selector(forceReconnect), keyEquivalent: "r")
        reconnectItem.target = self
        reconnectItem.isEnabled = (state != .stopped && state != .reconnecting)
        menu.addItem(reconnectItem)

        let diagItem = NSMenuItem(title: "Проверить: найти телефон…",
                                  action: #selector(diagnoseDevices), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        let loginItem = NSMenuItem(title: "Запускать при входе в систему",
                                   action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = isLoginEnabled() ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let logItem = NSMenuItem(title: "Открыть журнал", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let aboutItem = NSMenuItem(title: "О программе HotspotKeeper…", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Выйти", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: Действия меню
    @objc private func toggleEnabled() {
        worker.async { [weak self] in
            guard let self else { return }
            if self.state == .stopped {
                self.state = .waiting; log("страж включён")
            } else {
                self.state = .stopped; log("страж выключен")
            }
            self.pushUI(self.state == .stopped ? "выключен" : "ожидание")
        }
    }

    @objc private func forceReconnect() {
        worker.async { [weak self] in
            guard let self else { return }
            if self.state == .stopped { self.state = .waiting }
            guard self.state != .reconnecting else { return }
            self.armed = true
            self.reconnectFails = 0
            self.startReconnect(force: true, reason: "ручной запуск")
        }
    }

    @objc private func diagnoseDevices() {
        guard HotspotBridge.apiAvailable() else {
            showInfo("На этой macOS нет SFRemoteHotspotSession — пробуждение по Bluetooth недоступно.")
            return
        }
        let b = HotspotBridge()
        bridge = b
        pushUI("ищу телефон…")
        b.listDevices(for: 4) { [weak self] names in
            guard let self else { return }
            self.bridge = nil
            let msg: String
            if names.isEmpty {
                msg = "Поблизости не нашёл устройств с тем же Apple ID.\n\nПроверь: Bluetooth включён на Mac и iPhone, оба в одном Apple ID, Режим модема включён."
            } else {
                msg = "Нашёл по Bluetooth:\n• " + names.joined(separator: "\n• ")
                    + "\n\nЦель стража: \(kTargetDevice)"
            }
            self.showInfo(msg)
        }
    }

    private func showInfo(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "HotspotKeeper"
        alert.informativeText = text
        alert.addButton(withTitle: "ОК")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func toggleLogin() {
        let enable = !isLoginEnabled()
        setLoginEnabled(enable)
        refreshUI(state: state, detail: lastDetail)
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(logURL)
    }

    @objc private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "HotspotKeeper 2.0"
        alert.informativeText = """
        Держит подключение Mac к Личному хотспоту iPhone (\(kTargetSSID)) и при обрыве \
        переподключает сам.

        Страж взводится, когда ты сам подключишься к хотспоту. Пока ты на нём — шлёт \
        keep-alive на шлюз, чтобы iPhone реже усыплял раздачу.

        При обрыве (и если другой рабочей сети нет) страж по Bluetooth будит iPhone \
        системным механизмом Instant Hotspot (SFRemoteHotspotSession), получает SSID и \
        пароль и переподключается. Если ты ушёл на знакомую Wi-Fi — страж не мешает.

        Нужно: Bluetooth на Mac и iPhone, один Apple ID, включённый Режим модема. \
        Геолокация не используется.
        """
        alert.addButton(withTitle: "ОК")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() {
        log("выход по команде пользователя")
        NSApp.terminate(nil)
    }
}

// MARK: - Точка входа

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
