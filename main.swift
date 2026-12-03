// HotspotKeeper — menu bar приложение: держит подключение Mac к Личному хотспоту
// iPhone и при обрыве само переподключает (через системный Instant Hotspot API).
//
// Переподключение: по Bluetooth будим iPhone (SFRemoteHotspotSession из приватного
// Sharing.framework), получаем живые SSID+пароль и подключаемся networksetup.
// Приватный API изолирован в HotspotBridge (Objective-C).
//
// Геолокация НЕ используется: факт «мы на хотспоте» определяется по подсети.

import AppKit
import Foundation

// MARK: - Константы по умолчанию

let kHotspotPrefix = "172.20.10."       // подсеть Личного хотспота iPhone
let kGateway = "172.20.10.1"            // шлюз хотспота
let kBundleID = "com.shiniru.hotspotkeeper"
let kDefaultDevice = "ShiniruPhone"

let logURL: URL = {
    let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("FilesMac/WorkVibecode/Project/HotspotKeeper")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("keeper.log")
}()

// MARK: - Настройки (UserDefaults)

enum SwitchMode: Int {
    case onlyNoNetwork = 0   // переключаться только если нет другой рабочей сети
    case deadInternet  = 1   // ещё и если у текущей Wi-Fi нет интернета
    case aggressive    = 2   // всегда держать телефон (даже поверх рабочей сети)
}

enum S {
    static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: [
            "enabled": true,
            "targetDevice": kDefaultDevice,
            "mode": SwitchMode.onlyNoNetwork.rawValue,
            "deadInternetSeconds": 30,
            "keepAlive": true,
            "tickSeconds": 3,
            "wakeTimeout": 25,
            "wakeAttempts": 3,
            "persistentScan": false,
            "notify": true,
        ])
    }
    static var enabled: Bool { get { d.bool(forKey: "enabled") } set { d.set(newValue, forKey: "enabled") } }
    static var targetDevice: String {
        get { (d.string(forKey: "targetDevice") ?? kDefaultDevice).trimmingCharacters(in: .whitespaces) }
        set { d.set(newValue, forKey: "targetDevice") }
    }
    static var mode: SwitchMode {
        get { SwitchMode(rawValue: d.integer(forKey: "mode")) ?? .onlyNoNetwork }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }
    static var deadInternetSeconds: Int { get { max(5, d.integer(forKey: "deadInternetSeconds")) } set { d.set(newValue, forKey: "deadInternetSeconds") } }
    static var keepAlive: Bool { get { d.bool(forKey: "keepAlive") } set { d.set(newValue, forKey: "keepAlive") } }
    static var tickSeconds: Int { get { min(30, max(1, d.integer(forKey: "tickSeconds"))) } set { d.set(newValue, forKey: "tickSeconds") } }
    static var wakeTimeout: Int { get { min(60, max(5, d.integer(forKey: "wakeTimeout"))) } set { d.set(newValue, forKey: "wakeTimeout") } }
    static var wakeAttempts: Int { get { min(5, max(1, d.integer(forKey: "wakeAttempts"))) } set { d.set(newValue, forKey: "wakeAttempts") } }
    static var persistentScan: Bool { get { d.bool(forKey: "persistentScan") } set { d.set(newValue, forKey: "persistentScan") } }
    static var notify: Bool { get { d.bool(forKey: "notify") } set { d.set(newValue, forKey: "notify") } }
}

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

let batteryInfoText = """
Расход батареи — честно, по фактам.

ГЛАВНОЕ: сам факт раздачи
Когда Mac сидит на хотспоте, iPhone работает одновременно сотовым модемом и \
Wi-Fi-роутером — это и есть основной расход. По оценкам пользователей (НЕ \
официальные данные Apple) это примерно 8–20% заряда iPhone в час: зависит от \
модели, объёма трафика и силы сотового сигнала (слабый сигнал = больше). Столько \
же тратит и обычное ручное подключение — от этой программы не зависит.

ЧТО В НАСТРОЙКАХ НА ЧТО ВЛИЯЕТ

• Режим переключения
   – Мягко (только если нет другой сети): минимум расхода — телефон в деле, только \
когда других сетей нет.
   – Если у Wi-Fi пропал интернет: промежуточный.
   – Агрессивно (всегда держать телефон): максимум — Mac остаётся на сотовом \
хотспоте даже при доступном Wi-Fi, то есть iPhone дольше в режиме раздачи, плюс \
чаще попытки переподключения.

• Keep-alive (пинг телефона)
   Держит соединение активным, чтобы iPhone не усыплял раздачу по простою: связь \
надёжнее, но телефон садится чуть быстрее. Без него простаивающий хотспот тратит \
меньше (но выше шанс обрыва по простою). На батарею Mac — пренебрежимо.

• Искать телефон в фоне постоянно
   Постоянное Bluetooth-сканирование — по исследованиям одна из самых «дорогих» \
радиоопераций (≈40–200 мВт у телефонов/носимых). Для Mac с его аккумулятором это \
небольшой, но постоянный расход; на iPhone — незначительный. Экономнее держать \
ВЫКЛ: тогда Bluetooth включается только в момент переподключения. Включай, если \
важна мгновенная реакция на обрыв.

• Как часто проверять связь
   Короткий интервал — чуть чаще просыпается проверка/пинг. Для Mac это копейки; \
заметнее лишь то, как часто при этом идёт keep-alive-пинг.

• Таймаут и число попыток пробуждения
   Работают только в момент обрыва — несколько коротких Bluetooth-запросов. На \
общий расход влияют пренебрежимо.

• Уведомления, автозапуск — на батарею практически не влияют.

КОРОТКО
Дешевле всего: мягкий режим + фоновый поиск выключен (keep-alive по желанию).
Дороже всего: агрессивный режим + постоянный фоновый поиск.

Источники: оценки разряда iPhone — отчёты пользователей (Apple Community, \
MacRumors, travel-гайды), не Apple; стоимость Bluetooth-сканирования — \
рецензируемые исследования энергопотребления BLE.
"""

func notifyUser(_ text: String) {
    guard S.notify else { return }
    let safe = text.replacingOccurrences(of: "\"", with: "'")
    shell("/usr/bin/osascript", ["-e", "display notification \"\(safe)\" with title \"HotspotKeeper\""], timeout: 4)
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

func wifiPowerOn(_ iface: String) -> Bool {
    let r = shell("/usr/sbin/networksetup", ["-getairportpower", iface], timeout: 3)
    return r.out.lowercased().contains(": on")
}

func pingGateway() -> Bool {
    shell("/sbin/ping", ["-c", "1", "-W", "1500", kGateway], timeout: 3).status == 0
}

func hasInternet() -> Bool {
    let r = shell("/usr/bin/curl", ["-s", "-m", "3", "http://captive.apple.com/hotspot-detect.html"], timeout: 5)
    return r.out.contains("Success")
}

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
        shell("/bin/launchctl", ["bootout", "gui/\(uid)/\(kBundleID)"], timeout: 5)
        shell("/bin/launchctl", ["bootstrap", "gui/\(uid)", loginPlistURL.path], timeout: 5)
        log("автозапуск включён (\(exe))")
    } else {
        let uid = String(getuid())
        shell("/bin/launchctl", ["bootout", "gui/\(uid)/\(kBundleID)"], timeout: 5)
        try? FileManager.default.removeItem(at: loginPlistURL)
        log("автозапуск выключен")
    }
}

// MARK: - Состояние

enum KeeperState {
    case waiting, active, reconnecting, paused, stopped
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let worker = DispatchQueue(label: "hotspotkeeper.worker")
    private var timer: DispatchSourceTimer?

    private var iface = "en0"
    private var state: KeeperState = .waiting
    private var lastDetail = ""

    private var armed = false
    private var wakeBridge: HotspotBridge?
    private var monitorBridge: HotspotBridge?
    private var phoneNearby = false
    private var reconnectStartedAt: Date?
    private var lastReconnectAttempt: Date?
    private var reconnectFails = 0
    private var deadInternetSince: Date?

    private var settingsWC: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        S.registerDefaults()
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
        state = S.enabled ? .waiting : .stopped
        let api = HotspotBridge.apiAvailable() ? "есть" : "НЕТ"
        log("HotspotKeeper 3.0 запущен (интерфейс \(iface), цель \(S.targetDevice), API: \(api))")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        refreshUI(state: state, detail: "запуск…")

        applyMonitoring()
        startTimer()

        if CommandLine.arguments.contains("--open-settings") {
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
        }
    }

    // MARK: Таймер
    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: worker)
        t.schedule(deadline: .now() + 1, repeating: .seconds(S.tickSeconds))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    // вызывается из окна настроек при изменении
    func settingsChanged() {
        startTimer()          // период мог измениться
        applyMonitoring()     // фоновый скан мог включиться/выключиться
        if S.enabled, state == .stopped { worker.async { self.state = .waiting } }
        if !S.enabled { worker.async { self.state = .stopped } }
        refreshUI(state: state, detail: lastDetail)
    }

    private func applyMonitoring() {
        if S.persistentScan && S.enabled {
            if monitorBridge == nil && HotspotBridge.apiAvailable() {
                let b = HotspotBridge()
                monitorBridge = b
                b.startMonitoring(S.targetDevice) { [weak self] present, _ in
                    self?.phoneNearby = present
                }
                log("фоновый поиск телефона включён")
            }
        } else {
            if let b = monitorBridge {
                b.stopMonitoring()
                monitorBridge = nil
                phoneNearby = false
                log("фоновый поиск телефона выключен")
            }
        }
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

    // MARK: Основной цикл
    private func tick() {
        if !S.enabled { if state != .stopped { state = .stopped; pushUI("выключен") }; return }
        if state == .stopped { state = .waiting }

        if state == .reconnecting {
            if let s = reconnectStartedAt, Date().timeIntervalSince(s) > 50 {
                log("переподключение зависло — сброс")
                reconnectStartedAt = nil
                state = .waiting
            } else { return }
        }

        let ip = currentIP(iface)
        let hot = ip?.hasPrefix(kHotspotPrefix) ?? false
        let hasOtherNet = (ip != nil) && !hot
        let mode = S.mode
        var detail = ""

        if hot {
            // мы на хотспоте
            if state != .active { log("на хотспоте — страж взведён") }
            state = .active; armed = true; reconnectFails = 0; deadInternetSince = nil
            if S.keepAlive { _ = pingGateway() }
            detail = "держу \(S.targetDevice)"
            pushUI(detail); return
        }

        // мы НЕ на хотспоте
        guard armed else {
            state = .waiting
            pushUI("ожидание — подключись к \(S.targetDevice)")
            return
        }

        var shouldReconnect = false
        switch mode {
        case .aggressive:
            shouldReconnect = true
        case .onlyNoNetwork:
            if hasOtherNet { state = .paused; detail = "пауза (на другой сети)" }
            else { shouldReconnect = true }
        case .deadInternet:
            if hasOtherNet {
                if hasInternet() {
                    deadInternetSince = nil
                    state = .paused; detail = "пауза (есть интернет)"
                } else {
                    if deadInternetSince == nil { deadInternetSince = Date() }
                    let dead = Date().timeIntervalSince(deadInternetSince ?? Date())
                    if dead >= Double(S.deadInternetSeconds) { shouldReconnect = true }
                    else { detail = "сеть без интернета (\(Int(dead))с)…" }
                }
            } else { shouldReconnect = true }
        }

        if shouldReconnect {
            let cooldown = reconnectCooldown()
            if let last = lastReconnectAttempt, Date().timeIntervalSince(last) < cooldown {
                if state != .paused { state = .waiting }
                pushUI("жду повтора…")
            } else {
                startReconnect(reason: "нет связи с \(S.targetDevice)")
            }
            return
        }

        pushUI(detail.isEmpty ? "ожидание" : detail)
    }

    // MARK: Переподключение
    private func startReconnect(reason: String) {
        guard state != .reconnecting else { return }
        state = .reconnecting
        reconnectStartedAt = Date()
        lastReconnectAttempt = Date()
        log("\(reason) — бужу \(S.targetDevice) по Bluetooth…")
        pushUI("бужу телефон…")

        // освобождаем сессию фонового скана, чтобы не конфликтовать
        monitorBridge?.stopMonitoring()

        guard HotspotBridge.apiAvailable() else {
            log("API недоступен — пробую прямое подключение")
            _ = joinWiFi(iface, ssid: S.targetDevice, password: nil)
            finishReconnect()
            return
        }

        let b = HotspotBridge()
        wakeBridge = b
        let tmo = TimeInterval(S.wakeTimeout)
        let att = S.wakeAttempts
        DispatchQueue.main.async { [weak self] in
            b.wakeTarget(S.targetDevice, timeout: tmo, attempts: att) { ssid, pw, err in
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
            log("не удалось разбудить: \(err ?? "нет ответа") — пробую прямое подключение")
            pushUI("пробую напрямую…")
            _ = joinWiFi(iface, ssid: S.targetDevice, password: nil)
        }
        finishReconnect()
    }

    private func finishReconnect() {
        wakeBridge = nil
        reconnectStartedAt = nil

        var hot = false
        for _ in 0..<6 {
            if currentIP(iface)?.hasPrefix(kHotspotPrefix) ?? false { hot = true; break }
            usleep(1_000_000)
        }

        if hot {
            state = .active; armed = true; reconnectFails = 0; deadInternetSince = nil
            log("на хотспоте — страж взведён")
            notifyUser("Подключился к \(S.targetDevice)")
            pushUI("держу \(S.targetDevice)")
        } else {
            reconnectFails += 1
            let ip = currentIP(iface)
            let hasOther = (ip != nil) && !(ip!.hasPrefix(kHotspotPrefix))
            if hasOther && S.mode != .aggressive {
                state = .paused
                log("не переподключился, Mac на другой сети (\(ip ?? "?")) — пауза")
                pushUI("пауза (на другой сети)")
            } else {
                state = .waiting
                log("не переподключился — повтор позже")
                pushUI("жду повтора…")
            }
        }
        applyMonitoring()   // вернуть фоновый скан, если он включён
    }

    // MARK: UI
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
        case .active:       return "● Подключён к телефону — \(detail)"
        case .reconnecting: return "↻ \(detail)"
        case .waiting:      return "○ Жду подключения к \(S.targetDevice)"
        case .paused:       return "⏸ \(detail.isEmpty ? "Пауза" : detail)"
        case .stopped:      return "◼ Выключено"
        }
    }

    private func buildMenu(state: KeeperState, detail: String) -> NSMenu {
        let menu = NSMenu()

        let status = NSMenuItem(title: statusLine(state, detail), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if S.persistentScan {
            let near = NSMenuItem(title: phoneNearby ? "   телефон рядом (Bluetooth)" : "   телефон не виден", action: nil, keyEquivalent: "")
            near.isEnabled = false
            menu.addItem(near)
        }
        menu.addItem(.separator())

        let onItem = NSMenuItem(title: "Автоматически держать связь", action: #selector(toggleEnabled), keyEquivalent: "")
        onItem.target = self
        onItem.state = S.enabled ? .on : .off
        menu.addItem(onItem)

        let reconnectItem = NSMenuItem(title: "Подключиться к телефону сейчас",
                                       action: #selector(forceReconnect), keyEquivalent: "r")
        reconnectItem.target = self
        reconnectItem.isEnabled = (state != .reconnecting)
        menu.addItem(reconnectItem)

        let diagItem = NSMenuItem(title: "Проверить телефон (Bluetooth)…",
                                  action: #selector(diagnoseDevices), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let logItem = NSMenuItem(title: "Показать журнал", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let aboutItem = NSMenuItem(title: "О программе…", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Выйти из HotspotKeeper", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    // MARK: Действия меню
    @objc private func toggleEnabled() {
        S.enabled.toggle()
        log(S.enabled ? "страж включён" : "страж выключен")
        worker.async { [weak self] in
            guard let self else { return }
            self.state = S.enabled ? .waiting : .stopped
            self.applyMonitoring()
            self.pushUI(S.enabled ? "ожидание" : "выключено")
        }
    }

    @objc private func forceReconnect() {
        worker.async { [weak self] in
            guard let self else { return }
            if !S.enabled { S.enabled = true; self.applyMonitoring() }
            guard self.state != .reconnecting else { return }
            self.armed = true
            self.reconnectFails = 0
            self.lastReconnectAttempt = nil
            self.startReconnect(reason: "ручной запуск")
        }
    }

    @objc private func diagnoseDevices() {
        guard HotspotBridge.apiAvailable() else {
            showInfo("На этой macOS нет SFRemoteHotspotSession — пробуждение по Bluetooth недоступно.")
            return
        }
        let b = HotspotBridge()
        wakeBridge = b
        b.listDevices(for: 4) { [weak self] names in
            guard let self = self else { return }
            self.wakeBridge = nil
            let msg: String
            if names.isEmpty {
                msg = "Поблизости не нашёл устройств с тем же Apple ID.\n\nПроверь: Bluetooth включён на Mac и iPhone, оба в одном Apple ID, Режим модема включён, iPhone разблокирован."
            } else {
                msg = "Нашёл по Bluetooth:\n• " + names.joined(separator: "\n• ") + "\n\nЦель: \(S.targetDevice)"
            }
            self.showInfo(msg)
        }
    }

    @objc private func openSettings() {
        if settingsWC == nil {
            settingsWC = SettingsWindowController { [weak self] in self?.settingsChanged() }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWC?.showWindow(nil)
        settingsWC?.window?.makeKeyAndOrderFront(nil)
    }

    private func showInfo(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "HotspotKeeper"
        alert.informativeText = text
        alert.addButton(withTitle: "ОК")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func openLog() { NSWorkspace.shared.open(logURL) }

    @objc private func showAbout() {
        showInfo("""
        HotspotKeeper 3.0

        Держит подключение Mac к Личному хотспоту iPhone (\(S.targetDevice)) и при обрыве \
        переподключает сам — по Bluetooth будит iPhone (системный Instant Hotspot API), \
        получает SSID и пароль и подключается.

        Настрой поведение в «Настройки…»: когда переподключаться (мягко / при пропаже \
        интернета / агрессивно), keep-alive, таймауты, фоновый поиск, автозапуск, уведомления.

        Геолокация не используется.
        """)
    }

    @objc private func quit() {
        log("выход по команде пользователя")
        monitorBridge?.stopMonitoring()
        NSApp.terminate(nil)
    }
}

// MARK: - Окно настроек

/// Перевёрнутая вью, чтобы контент в NSScrollView начинался сверху.
final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class SettingsWindowController: NSWindowController {
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 640),
                         styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "Настройки HotspotKeeper"
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 500, height: 420)
        w.center()
        super.init(window: w)
        buildUI()
    }
    required init?(coder: NSCoder) { fatalError() }

    // --- хелперы построения (HIG: подписи справа, секции-боксы) ---
    private func makeLabel(_ t: String) -> NSTextField {
        let l = NSTextField(labelWithString: t)
        l.font = .systemFont(ofSize: 13)
        l.alignment = .right
        l.widthAnchor.constraint(equalToConstant: 160).isActive = true
        return l
    }
    private func formRow(_ text: String, _ control: NSView) -> NSView {
        let row = NSStackView(views: [makeLabel(text), control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }
    private func numberRow(_ title: String, _ stepper: NSStepper, _ valueLabel: NSTextField) -> NSView {
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true
        let box = NSStackView(views: [valueLabel, stepper])
        box.spacing = 6; box.alignment = .centerY
        return formRow(title, box)
    }
    private func hint(_ t: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: t)
        l.font = .systemFont(ofSize: 11)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 400
        return l
    }
    private func indented(_ v: NSView, _ inset: CGFloat = 170) -> NSView {
        let pad = NSView()
        pad.widthAnchor.constraint(equalToConstant: inset).isActive = true
        pad.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [pad, v])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 0
        return row
    }

    private var deadSecLabel: NSTextField!
    private var modePopup: NSPopUpButton!
    private var deadSecStepper: NSStepper!
    private var deadSecRow: NSView!

    private func buildUI() {
        guard let win = window else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        func addSection(_ title: String, _ rows: [NSView]) {
            let box = NSBox()
            box.title = title
            box.titlePosition = .atTop
            box.contentViewMargins = NSSize(width: 14, height: 10)
            let inner = NSStackView(views: rows)
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 8
            inner.translatesAutoresizingMaskIntoConstraints = false
            box.contentView = inner
            stack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        // Батарея
        let battBtn = NSButton(title: "🔋 Влияние на батарею…", target: self, action: #selector(showBatteryInfo))
        battBtn.bezelStyle = .rounded
        addSection("Батарея", [
            hint("Главный расход — сам хотспот (iPhone ≈ 8–20% в час; это оценки пользователей, не данные Apple). Под каждой настройкой ниже видно, что она добавляет."),
            battBtn,
        ])

        // Телефон
        targetField = NSTextField(string: S.targetDevice)
        targetField.placeholderString = "имя iPhone"
        targetField.target = self; targetField.action = #selector(targetChanged(_:))
        targetField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        addSection("Телефон", [
            formRow("Имя iPhone:", targetField),
            indented(hint("Как в списке Bluetooth / имя устройства.")),
        ])

        // Когда переподключаться
        modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        modePopup.addItems(withTitles: [
            "Только если нет другой сети",
            "Если у Wi-Fi пропал интернет",
            "Всегда держать телефон",
        ])
        modePopup.selectItem(at: S.mode.rawValue)
        modePopup.target = self; modePopup.action = #selector(modeChanged(_:))

        deadSecStepper = NSStepper()
        deadSecStepper.minValue = 5; deadSecStepper.maxValue = 300; deadSecStepper.increment = 5
        deadSecStepper.integerValue = S.deadInternetSeconds
        deadSecStepper.target = self; deadSecStepper.action = #selector(deadSecChanged(_:))
        deadSecLabel = NSTextField(labelWithString: "\(S.deadInternetSeconds) с")
        deadSecRow = numberRow("Ждать без интернета:", deadSecStepper, deadSecLabel)

        addSection("Когда переподключаться", [
            formRow("Режим:", modePopup),
            indented(hint("Мягко: не трогаем, пока есть любая рабочая сеть (домашний Wi-Fi важнее). Агрессивно: держим телефон даже поверх рабочей сети.")),
            indented(hint("🔋 Мягко — меньше всего расхода; агрессивно — больше всего.")),
            deadSecRow,
        ])

        // Удержание связи
        keepAliveCheck = NSButton(checkboxWithTitle: "Пинговать телефон (keep-alive)", target: self, action: #selector(keepAliveChanged(_:)))
        keepAliveCheck.state = S.keepAlive ? .on : .off
        tickStepper = NSStepper(); tickStepper.minValue = 1; tickStepper.maxValue = 30; tickStepper.integerValue = S.tickSeconds
        tickStepper.target = self; tickStepper.action = #selector(tickChanged(_:))
        tickLabel = NSTextField(labelWithString: "\(S.tickSeconds) с")
        addSection("Удержание связи", [
            keepAliveCheck,
            indented(hint("🔋 iPhone садится чуть быстрее (раздача не засыпает), зато надёжнее против обрывов по простою."), 20),
            numberRow("Проверять каждые:", tickStepper, tickLabel),
        ])

        // Переподключение
        wakeTimeoutStepper = NSStepper(); wakeTimeoutStepper.minValue = 5; wakeTimeoutStepper.maxValue = 60; wakeTimeoutStepper.increment = 5
        wakeTimeoutStepper.integerValue = S.wakeTimeout
        wakeTimeoutStepper.target = self; wakeTimeoutStepper.action = #selector(wakeTimeoutChanged(_:))
        wakeTimeoutLabel = NSTextField(labelWithString: "\(S.wakeTimeout) с")
        wakeAttemptsStepper = NSStepper(); wakeAttemptsStepper.minValue = 1; wakeAttemptsStepper.maxValue = 5; wakeAttemptsStepper.integerValue = S.wakeAttempts
        wakeAttemptsStepper.target = self; wakeAttemptsStepper.action = #selector(wakeAttemptsChanged(_:))
        wakeAttemptsLabel = NSTextField(labelWithString: "\(S.wakeAttempts)")
        persistentCheck = NSButton(checkboxWithTitle: "Искать телефон в фоне постоянно (ловит быстрее)", target: self, action: #selector(persistentChanged(_:)))
        persistentCheck.state = S.persistentScan ? .on : .off
        addSection("Переподключение", [
            numberRow("Ждать ответ телефона:", wakeTimeoutStepper, wakeTimeoutLabel),
            numberRow("Попыток пробуждения:", wakeAttemptsStepper, wakeAttemptsLabel),
            persistentCheck,
            indented(hint("🔋 Постоянный Bluetooth-скан — небольшой, но постоянный расход на Mac. Выкл — экономнее (ищем только при обрыве)."), 20),
        ])

        // Прочее
        notifyCheck = NSButton(checkboxWithTitle: "Показывать уведомления о переподключении", target: self, action: #selector(notifyChanged(_:)))
        notifyCheck.state = S.notify ? .on : .off
        loginCheck = NSButton(checkboxWithTitle: "Запускать при входе в систему", target: self, action: #selector(loginChanged(_:)))
        loginCheck.state = isLoginEnabled() ? .on : .off
        addSection("Прочее", [notifyCheck, loginCheck])

        // прокручиваемая обёртка (на случай невысокого экрана)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        scroll.documentView = doc

        let container = NSView()
        container.addSubview(scroll)
        win.contentView = container

        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -18),
        ])
        updateDeadSecEnabled()
    }

    private var targetField: NSTextField!
    private var keepAliveCheck: NSButton!
    private var tickStepper: NSStepper!
    private var tickLabel: NSTextField!
    private var wakeTimeoutStepper: NSStepper!
    private var wakeTimeoutLabel: NSTextField!
    private var wakeAttemptsStepper: NSStepper!
    private var wakeAttemptsLabel: NSTextField!
    private var persistentCheck: NSButton!
    private var notifyCheck: NSButton!
    private var loginCheck: NSButton!

    private func updateDeadSecEnabled() {
        let on = (S.mode == .deadInternet)
        deadSecStepper.isEnabled = on
        deadSecLabel.textColor = on ? .labelColor : .secondaryLabelColor
    }

    @objc private func showBatteryInfo() {
        let alert = NSAlert()
        alert.messageText = "Влияние на батарею"
        let w: CGFloat = 430, h: CGFloat = 380
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = NSFont.systemFont(ofSize: 11)
        tv.textContainerInset = NSSize(width: 8, height: 8)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
        tv.string = batteryInfoText
        scroll.documentView = tv
        alert.accessoryView = scroll
        alert.addButton(withTitle: "ОК")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // --- действия ---
    @objc private func targetChanged(_ s: NSTextField) {
        let v = s.stringValue.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { S.targetDevice = v }
        onChange()
    }
    @objc private func modeChanged(_ s: NSPopUpButton) {
        S.mode = SwitchMode(rawValue: s.indexOfSelectedItem) ?? .onlyNoNetwork
        updateDeadSecEnabled(); onChange()
    }
    @objc private func deadSecChanged(_ s: NSStepper) { S.deadInternetSeconds = s.integerValue; deadSecLabel.stringValue = "\(s.integerValue) с"; onChange() }
    @objc private func keepAliveChanged(_ s: NSButton) { S.keepAlive = (s.state == .on); onChange() }
    @objc private func tickChanged(_ s: NSStepper) { S.tickSeconds = s.integerValue; tickLabel.stringValue = "\(s.integerValue) с"; onChange() }
    @objc private func wakeTimeoutChanged(_ s: NSStepper) { S.wakeTimeout = s.integerValue; wakeTimeoutLabel.stringValue = "\(s.integerValue) с"; onChange() }
    @objc private func wakeAttemptsChanged(_ s: NSStepper) { S.wakeAttempts = s.integerValue; wakeAttemptsLabel.stringValue = "\(s.integerValue)"; onChange() }
    @objc private func persistentChanged(_ s: NSButton) { S.persistentScan = (s.state == .on); onChange() }
    @objc private func notifyChanged(_ s: NSButton) { S.notify = (s.state == .on); onChange() }
    @objc private func loginChanged(_ s: NSButton) { setLoginEnabled(s.state == .on); onChange() }
}

// MARK: - Точка входа

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
