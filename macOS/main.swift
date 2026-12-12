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
// Числовой ID репозитория HotspotKeeper: не меняется при переименовании аккаунта,
// и занявший старый ник не сможет подсунуть своё обновление.
let kRepoID = 1484438982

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

struct ReleaseInfo: Equatable {
    let version: String
    let page: URL
    let assetURL: URL?
}

let kUpdateIntervals = [0, 1, 6, 24]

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
            "knownWifiGrace": 3,
            "persistentScan": false,
            "notify": true,
            "holdOnLidClosed": false,
            "updateCheckHours": 6,
            "lastUpdateCheckAt": 0.0,
            "notifiedUpdateVersion": "",
            "justUpdatedToVersion": "",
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
    static var knownWifiGrace: Int { get { min(30, max(0, d.integer(forKey: "knownWifiGrace"))) } set { d.set(newValue, forKey: "knownWifiGrace") } }
    static var persistentScan: Bool { get { d.bool(forKey: "persistentScan") } set { d.set(newValue, forKey: "persistentScan") } }
    static var notify: Bool { get { d.bool(forKey: "notify") } set { d.set(newValue, forKey: "notify") } }
    static var holdOnLidClosed: Bool { get { d.bool(forKey: "holdOnLidClosed") } set { d.set(newValue, forKey: "holdOnLidClosed") } }
    static var updateCheckHours: Int { get { max(0, d.integer(forKey: "updateCheckHours")) } set { d.set(newValue, forKey: "updateCheckHours") } }
    static var lastUpdateCheckAt: Double { get { d.double(forKey: "lastUpdateCheckAt") } set { d.set(newValue, forKey: "lastUpdateCheckAt") } }
    static var notifiedUpdateVersion: String { get { d.string(forKey: "notifiedUpdateVersion") ?? "" } set { d.set(newValue, forKey: "notifiedUpdateVersion") } }
    static var justUpdatedToVersion: String { get { d.string(forKey: "justUpdatedToVersion") ?? "" } set { d.set(newValue, forKey: "justUpdatedToVersion") } }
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
Главный расход — сам хотспот: iPhone работает модемом и роутером сразу, \
≈ 8–20% заряда в час (оценки пользователей, не Apple). От программы не зависит.

Что добавляют настройки:

• Режим «Всегда» — больше всего (iPhone дольше раздаёт).
• Keep-alive — iPhone садится чуть быстрее, зато связь надёжнее.
• Фоновый поиск телефона — постоянный Bluetooth-скан, небольшой расход Mac; \
выкл — экономнее.
• Интервал, таймаут, попытки, уведомления — незначительно.

Дешевле всего: «Нет другой сети» + фоновый поиск выключен.
"""

func appVersion() -> String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
}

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
    private var sleepWifiOff = false   // мы выключили Wi-Fi на время сна (чтобы телефон погасил раздачу)
    private var sleepTicks = 0         // счётчик тиков во сне (страховка от зависшего флага)
    private var wifiOffTicks = 0   // дебаунс ручного выключения Wi-Fi
    private var wakeBridge: HotspotBridge?
    private var monitorBridge: HotspotBridge?
    private var phoneNearby = false
    private var reconnectStartedAt: Date?
    private var lastReconnectAttempt: Date?
    private var reconnectFails = 0
    private var deadInternetSince: Date?
    private var noNetworkSince: Date?    // с какого момента вообще нет сети (грейс для знакомой Wi-Fi)

    private var settingsWC: SettingsWindowController?
    private var availableUpdate: ReleaseInfo?
    private var isCheckingUpdate = false
    private var isUpdating = false
    private var updateProgressText = ""
    private var updateTimer: Timer?
    private var lastUpdateAttemptAt: Date?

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
        log("HotspotKeeper \(appVersion()) запущен (интерфейс \(iface), цель \(S.targetDevice), API: \(api))")

        if !S.justUpdatedToVersion.isEmpty {
            let targetVer = S.justUpdatedToVersion
            S.justUpdatedToVersion = ""
            if targetVer == appVersion() {
                log("успешно обновлено до версии \(targetVer)")
                notifyUser("Обновлено до версии \(targetVer)")
            }
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        refreshUI(state: state, detail: "запуск…")

        applyMonitoring()
        startTimer()
        startUpdateTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.maybeCheckUpdatesInBackground()
        }

        // Сон/пробуждение: перед сном отпускаем телефон (выключаем Wi-Fi), после — включаем.
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(self, selector: #selector(onWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsnc.addObserver(self, selector: #selector(onDidWake), name: NSWorkspace.didWakeNotification, object: nil)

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
        maybeCheckUpdatesInBackground()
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

        // Во сне (мы выключили Wi-Fi) — НИЧЕГО не делаем: не будим и не держим хотспот,
        // даже если DarkWake/Power Nap снова включит Wi-Fi. Снимет флаг didWake при пробуждении.
        if sleepWifiOff {
            sleepTicks += 1
            if sleepTicks >= 4 { onDidWake() }   // идут тики — значит, не спим: сон отменился, восстановим
            return
        }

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
            state = .active; armed = true; reconnectFails = 0; deadInternetSince = nil; wifiOffTicks = 0; noNetworkSince = nil
            if S.keepAlive { _ = pingGateway() }
            detail = "держу \(S.targetDevice)"
            pushUI(detail); return
        }

        // мы НЕ на хотспоте

        // Ручное отключение: пользователь сам выключил Wi-Fi → не переподключаем
        // и разоружаемся. Сон по крышке Wi-Fi не выключает (питание остаётся «on»),
        // поэтому пробуждение с подъёмом раздачи работает как раньше. Разоружаемся
        // только при УСТОЙЧИВОМ выключении (дебаунс), чтобы миг при пробуждении не считался ручным.
        if !wifiPowerOn(iface) {
            wifiOffTicks += 1
            if wifiOffTicks >= 2, armed {
                log("Wi-Fi выключен вручную — ты отключился сам, не переподключаю")
                armed = false
            }
            deadInternetSince = nil
            noNetworkSince = nil
            state = .waiting
            pushUI("Wi-Fi выключен — не мешаю")
            return
        }
        wifiOffTicks = 0

        guard armed else {
            state = .waiting
            pushUI("ожидание — подключись к \(S.targetDevice)")
            return
        }

        var shouldReconnect = false
        switch mode {
        case .aggressive:
            shouldReconnect = true   // «Всегда» — без паузы
        case .onlyNoNetwork:
            if hasOtherNet { noNetworkSince = nil; state = .paused; detail = "пауза (на другой сети)" }
            else if knownWifiGracePassed() { shouldReconnect = true }
            else { state = .waiting; detail = graceDetail() }
        case .deadInternet:
            if hasOtherNet {
                noNetworkSince = nil
                if hasInternet() {
                    deadInternetSince = nil
                    state = .paused; detail = "пауза (есть интернет)"
                } else {
                    if deadInternetSince == nil { deadInternetSince = Date() }
                    let dead = Date().timeIntervalSince(deadInternetSince ?? Date())
                    if dead >= Double(S.deadInternetSeconds) { shouldReconnect = true }
                    else { detail = "сеть без интернета (\(Int(dead))с)…" }
                }
            } else if knownWifiGracePassed() { shouldReconnect = true }
            else { state = .waiting; detail = graceDetail() }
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

    // Полностью нет сети: даём macOS шанс подключиться к знакомой Wi-Fi перед хотспотом.
    private func knownWifiGracePassed() -> Bool {
        if noNetworkSince == nil { noNetworkSince = Date() }
        return Date().timeIntervalSince(noNetworkSince ?? Date()) >= Double(S.knownWifiGrace)
    }
    private func graceDetail() -> String {
        let w = Int(Date().timeIntervalSince(noNetworkSince ?? Date()))
        return "жду Wi-Fi (\(max(0, w))с)…"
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
        case .active:       return "Подключён к \(S.targetDevice)"
        case .reconnecting: return detail.isEmpty ? "Переподключаюсь…" : detail
        case .waiting:      return "Жду подключения к \(S.targetDevice)"
        case .paused:       return detail.isEmpty ? "Пауза" : detail
        case .stopped:      return "Выключено"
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

        let onItem = NSMenuItem(title: "Автоподключение", action: #selector(toggleEnabled), keyEquivalent: "")
        onItem.target = self
        onItem.state = S.enabled ? .on : .off
        menu.addItem(onItem)

        let reconnectItem = NSMenuItem(title: "Подключиться сейчас",
                                       action: #selector(forceReconnect), keyEquivalent: "r")
        reconnectItem.target = self
        reconnectItem.isEnabled = (state != .reconnecting)
        menu.addItem(reconnectItem)

        menu.addItem(.separator())

        if isUpdating {
            let upd = NSMenuItem(title: updateProgressText.isEmpty ? "Обновляю…" : updateProgressText,
                                 action: nil, keyEquivalent: "")
            upd.isEnabled = false
            if let img = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Обновление") {
                img.isTemplate = true
                upd.image = img
            }
            menu.addItem(upd)
        } else if let upd = availableUpdate {
            let title = upd.assetURL != nil
                ? "Вышло обновление \(upd.version) — Обновить"
                : "Вышло обновление \(upd.version) — Скачать…"
            let item = NSMenuItem(title: title, action: #selector(installAvailableUpdate), keyEquivalent: "")
            item.target = self
            if let img = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: "Обновление") {
                img.isTemplate = true
                item.image = img
            }
            menu.addItem(item)
        }

        let settingsItem = NSMenuItem(title: "Настройки", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Выйти", action: #selector(quit), keyEquivalent: "q")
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
            settingsWC = SettingsWindowController(
                onChange: { [weak self] in self?.settingsChanged() },
                onCheckPhone: { [weak self] in self?.diagnoseDevices() },
                onOpenLog: { [weak self] in self?.openLog() },
                onAbout: { [weak self] in self?.showAbout() },
                onCheckUpdate: { [weak self] in self?.checkForUpdate(manual: true) },
                onInstallUpdate: { [weak self] in self?.installAvailableUpdate() })
        }
        settingsWC?.refreshUpdateUI(available: availableUpdate, checking: isCheckingUpdate,
                                    updating: isUpdating, progress: updateProgressText)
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

    // Перед сном: если мы на хотспоте — выключаем Wi-Fi, чтобы Mac перестал быть
    // клиентом и iPhone погасил раздачу. При пробуждении включаем обратно.
    @objc private func onWillSleep() {
        guard S.enabled, !S.holdOnLidClosed else { return }
        // Только если мы реально на хотспоте и подключились к нему сами (armed).
        let hot = currentIP(iface)?.hasPrefix(kHotspotPrefix) ?? false
        if hot && armed && wifiPowerOn(iface) {
            log("уход в сон — отпускаю телефон (выключаю Wi-Fi)")
            shell("/usr/sbin/networksetup", ["-setairportpower", iface, "off"], timeout: 6)
            sleepWifiOff = true
            sleepTicks = 0
        }
    }
    @objc private func onDidWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            self?.maybeCheckUpdatesInBackground()
        }
        guard sleepWifiOff else { return }
        log("пробуждение — включаю Wi-Fi")
        shell("/usr/sbin/networksetup", ["-setairportpower", iface, "on"], timeout: 6)
        sleepWifiOff = false
        lastReconnectAttempt = nil   // переподключиться без кулдауна
        noNetworkSince = nil
    }

    private func versionIsNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Самый новый релиз для Mac. В репозитории лежат и релизы для iPad
    /// (теги ipad-v…), поэтому берём только теги вида v3.14.
    private func newestMacRelease(_ list: [[String: Any]]) -> ReleaseInfo? {
        var best: ReleaseInfo?
        for r in list where r["draft"] as? Bool != true && r["prerelease"] as? Bool != true {
            guard let tag = r["tag_name"] as? String,
                  tag.range(of: #"^v\d+(\.\d+)*$"#, options: .regularExpression) != nil,
                  let page = (r["html_url"] as? String).flatMap({ URL(string: $0) }) else { continue }
            let v = String(tag.dropFirst())
            var dmgExact: URL?, dmgAny: URL?, zipExact: URL?, zipAny: URL?
            if let assets = r["assets"] as? [[String: Any]] {
                for a in assets {
                    guard let name = a["name"] as? String,
                          let raw = a["browser_download_url"] as? String,
                          let u = URL(string: raw) else { continue }
                    let low = name.lowercased()
                    if low == "hotspotkeeper.dmg" { dmgExact = u }
                    else if low.hasSuffix(".dmg") && !low.contains("ipad") && dmgAny == nil { dmgAny = u }
                    else if low == "hotspotkeeper.zip" { zipExact = u }
                    else if low.hasSuffix(".zip") && !low.contains("ipad") && zipAny == nil { zipAny = u }
                }
            }
            let assetURL = dmgExact ?? dmgAny ?? zipExact ?? zipAny
            if best == nil || versionIsNewer(v, than: best!.version) {
                best = ReleaseInfo(version: v, page: page, assetURL: assetURL)
            }
        }
        return best
    }

    private func syncUpdateUI() {
        refreshUI(state: state, detail: lastDetail)
        settingsWC?.refreshUpdateUI(available: availableUpdate, checking: isCheckingUpdate,
                                    updating: isUpdating, progress: updateProgressText)
    }

    private func startUpdateTimer() {
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            self?.maybeCheckUpdatesInBackground()
        }
    }

    private func maybeCheckUpdatesInBackground() {
        let hours = S.updateCheckHours
        guard hours > 0, !isCheckingUpdate, !isUpdating else { return }
        if let att = lastUpdateAttemptAt, Date().timeIntervalSince(att) < 10 * 60 { return }
        let last = S.lastUpdateCheckAt
        if last > 0 && Date().timeIntervalSince1970 - last < Double(hours * 3600) { return }
        checkForUpdate(manual: false)
    }

    private func checkForUpdate(manual: Bool = true) {
        if isUpdating { return }
        if isCheckingUpdate { return }
        let current = appVersion()
        guard let url = URL(string: "https://api.github.com/repositories/\(kRepoID)/releases?per_page=100") else { return }
        isCheckingUpdate = true
        lastUpdateAttemptAt = Date()
        settingsWC?.refreshUpdateUI(available: availableUpdate, checking: true, updating: false, progress: "")

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isCheckingUpdate = false
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code),
                      let data = data,
                      let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                      let rel = self.newestMacRelease(list) else {
                    self.syncUpdateUI()
                    if manual {
                        self.showInfo("Не удалось проверить обновления.\n\(err?.localizedDescription ?? "нет ответа от GitHub")")
                    }
                    return
                }
                S.lastUpdateCheckAt = Date().timeIntervalSince1970
                let latest = rel.version
                if self.versionIsNewer(latest, than: current) {
                    self.availableUpdate = rel
                    self.syncUpdateUI()
                    if manual {
                        let a = NSAlert()
                        a.messageText = "Доступна версия \(latest)"
                        if rel.assetURL != nil {
                            a.informativeText = "Установлена \(current). Скачать и установить обновление автоматически?"
                            a.addButton(withTitle: "Обновить"); a.addButton(withTitle: "Позже")
                            NSApp.activate(ignoringOtherApps: true)
                            if a.runModal() == .alertFirstButtonReturn {
                                self.startSelfUpdate(rel)
                            }
                        } else {
                            a.informativeText = "Установлена \(current). Открыть страницу загрузки?"
                            a.addButton(withTitle: "Открыть"); a.addButton(withTitle: "Позже")
                            NSApp.activate(ignoringOtherApps: true)
                            if a.runModal() == .alertFirstButtonReturn {
                                NSWorkspace.shared.open(rel.page)
                            }
                        }
                    } else if S.notifiedUpdateVersion != latest {
                        log("найдено обновление \(latest) (установлена \(current))")
                        notifyUser("Доступно обновление HotspotKeeper \(latest)")
                        S.notifiedUpdateVersion = latest
                    }
                } else {
                    self.availableUpdate = nil
                    self.syncUpdateUI()
                    if manual {
                        self.showInfo("У тебя последняя версия (\(current)).")
                    }
                }
            }
        }.resume()
    }

    @objc private func installAvailableUpdate() {
        guard !isUpdating else { return }
        guard let rel = availableUpdate else { checkForUpdate(manual: true); return }
        startSelfUpdate(rel)
    }

    private func failUpdate(_ message: String, page: URL, stageDir: URL?) {
        if let dir = stageDir { try? FileManager.default.removeItem(at: dir) }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isUpdating = false
            self.updateProgressText = ""
            self.syncUpdateUI()
            log("ошибка обновления: \(message)")
            let a = NSAlert()
            a.messageText = "Не удалось обновить HotspotKeeper"
            a.informativeText = "\(message)\n\nМожно скачать новую версию вручную на GitHub."
            a.addButton(withTitle: "Открыть GitHub")
            a.addButton(withTitle: "Закрыть")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(page)
            }
        }
    }

    private func findExtractedApp(in dir: URL) -> URL? {
        let direct = dir.appendingPathComponent("HotspotKeeper.app")
        if FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for item in items where item.lastPathComponent != "__MACOSX" {
            if item.pathExtension == "app" { return item }
            if let sub = try? FileManager.default.contentsOfDirectory(
                at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
               let app = sub.first(where: { $0.pathExtension == "app" }) {
                return app
            }
        }
        return nil
    }

    private func extractUpdateApp(from assetPath: URL, in stageDir: URL) -> URL? {
        let fm = FileManager.default
        let unpackDir = stageDir.appendingPathComponent("unpack")
        try? fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        if assetPath.pathExtension.lowercased() == "dmg" {
            let mountDir = stageDir.appendingPathComponent("mount")
            try? fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
            let att = shell("/usr/bin/hdiutil",
                            ["attach", assetPath.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path],
                            timeout: 30)
            guard att.status == 0 else { return nil }
            defer { _ = shell("/usr/bin/hdiutil", ["detach", mountDir.path, "-force"], timeout: 15) }
            guard let mountedApp = findExtractedApp(in: mountDir) else { return nil }
            let copied = unpackDir.appendingPathComponent(mountedApp.lastPathComponent)
            let cp = shell("/usr/bin/ditto", [mountedApp.path, copied.path], timeout: 30)
            return cp.status == 0 ? copied : nil
        }

        let unzip = shell("/usr/bin/ditto", ["-xk", assetPath.path, unpackDir.path], timeout: 30)
        guard unzip.status == 0 else { return nil }
        return findExtractedApp(in: unpackDir)
    }

    private func startSelfUpdate(_ rel: ReleaseInfo) {
        guard !isUpdating else { return }
        guard let assetURL = rel.assetURL else {
            NSWorkspace.shared.open(rel.page)
            return
        }
        let targetApp = Bundle.main.bundleURL
        guard targetApp.pathExtension == "app" else {
            failUpdate("Текущий запуск не из .app бандла.", page: rel.page, stageDir: nil)
            return
        }
        if targetApp.path.contains("/AppTranslocation/") {
            failUpdate("Приложение запущено из временной папки (App Translocation). Перемести HotspotKeeper.app в «Программы» и повтори.", page: rel.page, stageDir: nil)
            return
        }
        let fm = FileManager.default
        let parentDir = targetApp.deletingLastPathComponent()
        if !fm.isWritableFile(atPath: parentDir.path) || (fm.fileExists(atPath: targetApp.path) && !fm.isWritableFile(atPath: targetApp.path)) {
            failUpdate("Нет прав на перезапись \(targetApp.path).", page: rel.page, stageDir: nil)
            return
        }

        isUpdating = true
        updateProgressText = "Скачиваю \(rel.version)…"
        syncUpdateUI()
        log("начинаю обновление до \(rel.version) (\(assetURL.absoluteString))")

        let req = URLRequest(url: assetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        URLSession.shared.downloadTask(with: req) { [weak self] tempURL, resp, err in
            guard let self = self else { return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let tempURL = tempURL, (200..<300).contains(code) else {
                self.failUpdate(err?.localizedDescription ?? "ошибка скачивания (HTTP \(code))", page: rel.page, stageDir: nil)
                return
            }
            let size = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? Int) ?? 0
            guard size > 10_000 else {
                self.failUpdate("Скачанный файл обновления повреждён или пуст.", page: rel.page, stageDir: nil)
                return
            }

            let ext = assetURL.pathExtension.lowercased() == "dmg" ? "dmg" : "zip"
            let stageDir = fm.temporaryDirectory.appendingPathComponent("HotspotKeeperUpdate-\(UUID().uuidString)")
            let assetPath = stageDir.appendingPathComponent("HotspotKeeper.\(ext)")
            do {
                try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
                try fm.moveItem(at: tempURL, to: assetPath)
            } catch {
                self.failUpdate("Не удалось сохранить обновление: \(error.localizedDescription)", page: rel.page, stageDir: stageDir)
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                DispatchQueue.main.async {
                    self.updateProgressText = "Распаковываю \(rel.version)…"
                    self.syncUpdateUI()
                }
                guard let newApp = self.extractUpdateApp(from: assetPath, in: stageDir) else {
                    self.failUpdate("Не удалось открыть образ обновления.", page: rel.page, stageDir: stageDir)
                    return
                }

                let infoURL = newApp.appendingPathComponent("Contents/Info.plist")
                let expectedBID = Bundle.main.bundleIdentifier ?? kBundleID
                guard let dict = NSDictionary(contentsOf: infoURL),
                      let bid = dict["CFBundleIdentifier"] as? String, bid == expectedBID,
                      let exeName = dict["CFBundleExecutable"] as? String, !exeName.isEmpty else {
                    self.failUpdate("Скачанный файл не похож на HotspotKeeper.", page: rel.page, stageDir: stageDir)
                    return
                }
                let exePath = newApp.appendingPathComponent("Contents/MacOS/\(exeName)").path
                guard fm.isExecutableFile(atPath: exePath) else {
                    self.failUpdate("Исполняемый файл в обновлении повреждён.", page: rel.page, stageDir: stageDir)
                    return
                }

                _ = shell("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path], timeout: 10)
                let verify = shell("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path], timeout: 15)
                if verify.status != 0 {
                    self.failUpdate("Проверка подписи обновления не прошла.", page: rel.page, stageDir: stageDir)
                    return
                }

                let scriptPath = stageDir.appendingPathComponent("apply_update.sh").path
                let script = """
                #!/bin/sh
                set -eu
                PID="$1"
                NEW_APP="$2"
                TARGET="$3"
                STAGE="$4"
                BACKUP="${TARGET}.update-backup.$$"

                i=0
                while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 75 ]; do
                  sleep 0.2
                  i=$((i + 1))
                done
                sleep 0.3

                rm -rf "$BACKUP"
                if [ -e "$TARGET" ]; then
                  mv "$TARGET" "$BACKUP"
                fi

                if mv "$NEW_APP" "$TARGET" 2>/dev/null || /usr/bin/ditto "$NEW_APP" "$TARGET"; then
                  /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
                  rm -rf "$BACKUP"
                else
                  rm -rf "$TARGET"
                  [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET" || true
                  rm -rf "$STAGE"
                  exit 1
                fi

                rm -rf "$STAGE"
                /usr/bin/open -n "$TARGET"
                """
                do {
                    try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
                } catch {
                    self.failUpdate("Не удалось подготовить скрипт обновления.", page: rel.page, stageDir: stageDir)
                    return
                }

                DispatchQueue.main.async {
                    self.updateProgressText = "Перезапуск…"
                    self.syncUpdateUI()
                    S.justUpdatedToVersion = rel.version
                    S.d.synchronize()

                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
                    p.arguments = [
                        "-MPOSIX=setsid",
                        "-e", "my $pid = fork(); die $! unless defined $pid; exit 0 if $pid; setsid(); exec @ARGV or die $!",
                        "/bin/sh", scriptPath,
                        String(ProcessInfo.processInfo.processIdentifier),
                        newApp.path, targetApp.path, stageDir.path
                    ]
                    p.standardInput = FileHandle.nullDevice
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    do {
                        try p.run()
                        p.waitUntilExit()
                        guard p.terminationStatus == 0 else {
                            S.justUpdatedToVersion = ""
                            self.failUpdate("Не удалось запустить установщик обновления.", page: rel.page, stageDir: stageDir)
                            return
                        }
                    } catch {
                        S.justUpdatedToVersion = ""
                        self.failUpdate("Не удалось запустить установщик: \(error.localizedDescription)", page: rel.page, stageDir: stageDir)
                        return
                    }

                    log("перезапуск для завершения обновления до \(rel.version)")
                    self.monitorBridge?.stopMonitoring()
                    NSApp.terminate(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exit(0) }
                }
            }
        }.resume()
    }

    @objc private func showAbout() {
        showInfo("""
        HotspotKeeper \(appVersion())

        Держит подключение Mac к Личному хотспоту iPhone (\(S.targetDevice)) и при обрыве \
        переподключает сам — по Bluetooth будит iPhone (системный Instant Hotspot API), \
        получает SSID и пароль и подключается.

        Настрой поведение в «Настройки…»: когда переподключаться, keep-alive, \
        таймауты, фоновый поиск, автозапуск, уведомления.

        Если выключишь Wi-Fi сам — страж считает это ручным отключением и не \
        переподключает, пока ты снова не подключишься к хотспоту вручную.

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

/// Аккуратный степпер-«пилюля»: [ −  значение  + ] в скруглённой подложке.
final class StepperPill: NSView {
    private let minV, maxV, stepV: Int
    private let suffix: String
    private let onChange: (Int) -> Void
    private let valueField = NSTextField(labelWithString: "")
    private var minusBtn: NSButton!
    private var plusBtn: NSButton!
    private(set) var value: Int

    var isEnabled: Bool = true { didSet { refresh() } }

    init(value: Int, min: Int, max: Int, step: Int, suffix: String, onChange: @escaping (Int) -> Void) {
        self.minV = min; self.maxV = max; self.stepV = step
        self.suffix = suffix; self.onChange = onChange
        self.value = Swift.min(max, Swift.max(min, value))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        applyColors()

        valueField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        valueField.alignment = .center
        valueField.isBezeled = false
        valueField.drawsBackground = false
        valueField.isEditable = false
        valueField.translatesAutoresizingMaskIntoConstraints = false

        minusBtn = makeBtn("minus", #selector(dec))
        plusBtn = makeBtn("plus", #selector(inc))

        let stack = NSStackView(views: [minusBtn, valueField, plusBtn])
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 28),
            valueField.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { applyColors() }
    private func applyColors() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bg = dark ? NSColor(white: 0x2E / 255.0, alpha: 1)   // как фон списка «Режим»
                      : NSColor(white: 0xE9 / 255.0, alpha: 1)
        layer?.backgroundColor = bg.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private func makeBtn(_ sym: String, _ sel: Selector) -> NSButton {
        let b = NSButton()
        b.isBordered = false
        b.bezelStyle = .regularSquare
        b.imagePosition = .imageOnly
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        b.image = NSImage(systemSymbolName: sym, accessibilityDescription: sym)?.withSymbolConfiguration(cfg)
        b.contentTintColor = .secondaryLabelColor
        b.target = self; b.action = sel
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 32).isActive = true
        return b
    }

    private func display() -> String { suffix.isEmpty ? "\(value)" : "\(value) \(suffix)" }
    private func refresh() {
        valueField.stringValue = display()
        minusBtn.isEnabled = isEnabled && value > minV
        plusBtn.isEnabled = isEnabled && value < maxV
        valueField.textColor = isEnabled ? .labelColor : .tertiaryLabelColor
    }
    @objc private func dec() { setValue(value - stepV) }
    @objc private func inc() { setValue(value + stepV) }
    private func setValue(_ v: Int) {
        let nv = Swift.min(maxV, Swift.max(minV, v))
        let changed = nv != value
        value = nv
        refresh()
        if changed { onChange(nv) }
    }
}

final class SettingsWindowController: NSWindowController {
    private let onChange: () -> Void
    private let onCheckPhone: () -> Void
    private let onOpenLog: () -> Void
    private let onAbout: () -> Void
    private let onCheckUpdate: () -> Void
    private let onInstallUpdate: () -> Void

    init(onChange: @escaping () -> Void, onCheckPhone: @escaping () -> Void,
         onOpenLog: @escaping () -> Void, onAbout: @escaping () -> Void,
         onCheckUpdate: @escaping () -> Void, onInstallUpdate: @escaping () -> Void) {
        self.onChange = onChange
        self.onCheckPhone = onCheckPhone
        self.onOpenLog = onOpenLog
        self.onAbout = onAbout
        self.onCheckUpdate = onCheckUpdate
        self.onInstallUpdate = onInstallUpdate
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

    // --- хелперы (HIG: строка «слева текст — справа контрол», разделители) ---
    private func header(_ t: String) -> NSView {
        let l = NSTextField(labelWithString: t)
        l.font = .systemFont(ofSize: 15, weight: .bold)
        return l
    }
    private func separator() -> NSView {
        let b = NSBox(); b.boxType = .separator
        return b
    }
    private func row(_ title: String, _ subtitle: String?, _ control: NSView,
                     subtitleOut: UnsafeMutablePointer<NSTextField?>? = nil) -> NSView {
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13)
        let left: NSView
        if let sub = subtitle {
            let s = NSTextField(labelWithString: sub)   // однострочная, без переноса
            s.font = .systemFont(ofSize: 11)
            s.textColor = .secondaryLabelColor
            s.lineBreakMode = .byTruncatingTail
            subtitleOut?.pointee = s
            let v = NSStackView(views: [t, s])
            v.orientation = .vertical; v.alignment = .leading; v.spacing = 2
            left = v
        } else {
            left = t
        }
        left.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        left.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        // растягивающийся зазор — прижимает контрол к правому краю (единообразно во всех строках)
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let r = NSStackView(views: [left, spacer, control])
        r.orientation = .horizontal
        r.alignment = .centerY
        r.distribution = .fill
        r.spacing = 10
        r.edgeInsets = NSEdgeInsets(top: 11, left: 2, bottom: 11, right: 2)
        return r
    }
    private func makeSwitch(_ on: Bool, _ action: Selector) -> NSSwitch {
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.target = self; sw.action = action
        return sw
    }

    private var modePopup: NSPopUpButton!
    private var deadSecPill: StepperPill!
    private var deadSecRow: NSView!
    private var updateBtn: NSButton!
    private var updateSubLabel: NSTextField?
    private var hasAvailableUpdate = false
    private var autoUpdatePopup: NSPopUpButton!

    private func buildUI() {
        guard let win = window else { return }

        let battBtn = NSButton(title: "Подробнее…", target: self, action: #selector(showBatteryInfo))
        battBtn.bezelStyle = .rounded
        let checkBtn = NSButton(title: "Проверить…", target: self, action: #selector(checkPhone))
        checkBtn.bezelStyle = .rounded
        let logBtn = NSButton(title: "Открыть…", target: self, action: #selector(openLogAction))
        logBtn.bezelStyle = .rounded
        let aboutBtn = NSButton(title: "Показать…", target: self, action: #selector(aboutAction))
        aboutBtn.bezelStyle = .rounded
        updateBtn = NSButton(title: "Проверить", target: self, action: #selector(updateAction))
        updateBtn.bezelStyle = .rounded
        let verLabel = NSTextField(labelWithString: appVersion())
        verLabel.font = .systemFont(ofSize: 13)
        verLabel.textColor = .secondaryLabelColor

        autoUpdatePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        autoUpdatePopup.addItems(withTitles: [
            "Выкл",
            "Каждый час",
            "Каждые 6 часов",
            "Раз в день",
        ])
        let idx = kUpdateIntervals.firstIndex(of: S.updateCheckHours) ?? 2
        autoUpdatePopup.selectItem(at: idx)
        autoUpdatePopup.target = self; autoUpdatePopup.action = #selector(autoUpdateChanged(_:))

        targetField = NSTextField(string: S.targetDevice)
        targetField.placeholderString = "имя iPhone"
        targetField.target = self; targetField.action = #selector(targetChanged(_:))
        targetField.widthAnchor.constraint(equalToConstant: 190).isActive = true

        modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        modePopup.addItems(withTitles: [
            "Нет другой сети",
            "Wi-Fi без интернета",
            "Всегда",
        ])
        modePopup.selectItem(at: S.mode.rawValue)
        modePopup.target = self; modePopup.action = #selector(modeChanged(_:))

        deadSecPill = StepperPill(value: S.deadInternetSeconds, min: 5, max: 300, step: 5, suffix: "с") { [weak self] v in
            S.deadInternetSeconds = v; self?.onChange()
        }
        let graceWifiPill = StepperPill(value: S.knownWifiGrace, min: 0, max: 30, step: 1, suffix: "с") { [weak self] v in
            S.knownWifiGrace = v; self?.onChange()
        }
        keepAliveSwitch = makeSwitch(S.keepAlive, #selector(keepAliveChanged(_:)))
        holdLidSwitch = makeSwitch(S.holdOnLidClosed, #selector(holdLidChanged(_:)))
        let tickPill = StepperPill(value: S.tickSeconds, min: 1, max: 30, step: 1, suffix: "с") { [weak self] v in
            S.tickSeconds = v; self?.onChange()
        }
        let wakeTimeoutPill = StepperPill(value: S.wakeTimeout, min: 5, max: 60, step: 5, suffix: "с") { [weak self] v in
            S.wakeTimeout = v; self?.onChange()
        }
        let wakeAttemptsPill = StepperPill(value: S.wakeAttempts, min: 1, max: 5, step: 1, suffix: "") { [weak self] v in
            S.wakeAttempts = v; self?.onChange()
        }
        persistentSwitch = makeSwitch(S.persistentScan, #selector(persistentChanged(_:)))

        notifySwitch = makeSwitch(S.notify, #selector(notifyChanged(_:)))
        loginSwitch = makeSwitch(isLoginEnabled(), #selector(loginChanged(_:)))

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        var prev: NSView?
        var sectionHasRow = false
        func pin(_ v: NSView) {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func addHeader(_ t: String, first: Bool = false) {
            let h = header(t)
            pin(h)
            if !first, let p = prev { stack.setCustomSpacing(22, after: p) }
            stack.setCustomSpacing(8, after: h)
            prev = h; sectionHasRow = false
        }
        func addRow(_ v: NSView) {
            if sectionHasRow {
                let sep = separator(); pin(sep)
                prev = sep
            }
            pin(v)
            prev = v; sectionHasRow = true
        }

        addHeader("Телефон", first: true)
        addRow(row("Имя iPhone", "Имя из списка Bluetooth.", targetField))
        addRow(row("Проверить телефон", "Найти iPhone по Bluetooth.", checkBtn))

        addHeader("Когда переподключаться")
        addRow(row("Режим", "🔋 «Всегда» — больше всего расхода.", modePopup))
        addRow(row("Ждать знакомую Wi-Fi", "Дать Mac подключиться к Wi-Fi перед хотспотом.", graceWifiPill))
        deadSecRow = row("Ждать без интернета", "Только для режима «Wi-Fi без интернета».", deadSecPill)
        addRow(deadSecRow)

        addHeader("Удержание связи")
        addRow(row("Keep-alive", "🔋 iPhone сядет чуть быстрее, зато связь надёжнее.", keepAliveSwitch))
        addRow(row("Держать при закрытой крышке", "Иначе при уходе в сон раздача отпускается.", holdLidSwitch))
        addRow(row("Проверять связь каждые", nil, tickPill))

        addHeader("Переподключение")
        addRow(row("Ждать ответ телефона", "Предел ожидания по Bluetooth.", wakeTimeoutPill))
        addRow(row("Попыток пробуждения", nil, wakeAttemptsPill))
        addRow(row("Искать телефон в фоне", "🔋 Ловит обрыв быстрее, но тратит батарею Mac.", persistentSwitch))

        addHeader("Прочее")
        addRow(row("Уведомления о переподключении", nil, notifySwitch))
        addRow(row("Запускать при входе в систему", nil, loginSwitch))

        addHeader("Программа")
        addRow(row("Версия", nil, verLabel))
        var subRef: NSTextField?
        addRow(row("Обновления", "Проверить и установить новую версию с GitHub.", updateBtn, subtitleOut: &subRef))
        updateSubLabel = subRef
        addRow(row("Автопроверка обновлений", "Искать новые релизы в фоне и показывать в меню.", autoUpdatePopup))
        addRow(row("Журнал работы", "Что делал страж.", logBtn))
        addRow(row("О программе", "Как устроено.", aboutBtn))
        addRow(row("Влияние на батарею", "Что тратит хотспот.", battBtn))

        // контент в прокрутке — не обрежется на невысоком экране
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc

        let content = NSView()
        content.addSubview(scroll)
        win.contentView = content
        win.setContentSize(NSSize(width: 560, height: 700))

        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -18),
        ])
        doc.layoutSubtreeIfNeeded()
        let fit = stack.fittingSize.height + 36
        let h = min(fit, 760)
        win.setContentSize(NSSize(width: 560, height: h))
        win.center()
        if CommandLine.arguments.contains("--open-settings") { fputs("HK_FIT_HEIGHT=\(Int(fit)) WIN=\(Int(h))\n", stderr) }
        updateDeadSecEnabled()
    }

    private var targetField: NSTextField!
    private var keepAliveSwitch: NSSwitch!
    private var holdLidSwitch: NSSwitch!
    private var persistentSwitch: NSSwitch!
    private var notifySwitch: NSSwitch!
    private var loginSwitch: NSSwitch!

    private func updateDeadSecEnabled() {
        let on = (S.mode == .deadInternet)
        deadSecPill.isEnabled = on
        deadSecRow?.alphaValue = on ? 1.0 : 0.4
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

    func refreshUpdateUI(available: ReleaseInfo?, checking: Bool, updating: Bool, progress: String) {
        hasAvailableUpdate = (available != nil)
        if updating {
            updateSubLabel?.stringValue = progress.isEmpty ? "Устанавливаю обновление…" : progress
            updateBtn.title = "Обновляю…"
            updateBtn.isEnabled = false
        } else if checking {
            updateSubLabel?.stringValue = "Проверяю новую версию на GitHub…"
            updateBtn.title = "Проверка…"
            updateBtn.isEnabled = false
        } else if let upd = available {
            updateSubLabel?.stringValue = "Доступна версия \(upd.version) (установлена \(appVersion()))."
            updateBtn.title = upd.assetURL != nil ? "Обновить" : "Открыть…"
            updateBtn.isEnabled = true
        } else {
            updateSubLabel?.stringValue = "Проверить и установить новую версию с GitHub."
            updateBtn.title = "Проверить"
            updateBtn.isEnabled = true
        }
    }

    @objc private func checkPhone() { onCheckPhone() }
    @objc private func openLogAction() { onOpenLog() }
    @objc private func aboutAction() { onAbout() }
    @objc private func updateAction() {
        if hasAvailableUpdate { onInstallUpdate() } else { onCheckUpdate() }
    }
    @objc private func autoUpdateChanged(_ s: NSPopUpButton) {
        let i = s.indexOfSelectedItem
        S.updateCheckHours = (i >= 0 && i < kUpdateIntervals.count) ? kUpdateIntervals[i] : 6
        onChange()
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
    @objc private func keepAliveChanged(_ s: NSSwitch) { S.keepAlive = (s.state == .on); onChange() }
    @objc private func holdLidChanged(_ s: NSSwitch) { S.holdOnLidClosed = (s.state == .on); onChange() }
    @objc private func persistentChanged(_ s: NSSwitch) { S.persistentScan = (s.state == .on); onChange() }
    @objc private func notifyChanged(_ s: NSSwitch) { S.notify = (s.state == .on); onChange() }
    @objc private func loginChanged(_ s: NSSwitch) { setLoginEnabled(s.state == .on); onChange() }
}

// MARK: - Точка входа

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
