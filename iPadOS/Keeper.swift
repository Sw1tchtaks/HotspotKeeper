import Foundation
import NetworkExtension
import SwiftUI

// ID общего репозитория HotspotKeeper: не меняется при переименовании.
// Релизы для iPad в нём — с тегами ipad-v…
let kRepoID = 1484438982

// MARK: - Настройки

enum S {
    static let d = UserDefaults.standard
    static func registerDefaults() {
        d.register(defaults: [
            "targetDevice": "",
            "wakeTimeout": 25,
            "wakeAttempts": 3,
        ])
    }
    static var targetDevice: String { (d.string(forKey: "targetDevice") ?? "").trimmingCharacters(in: .whitespaces) }
    static var wakeTimeout: Int { min(60, max(5, d.integer(forKey: "wakeTimeout"))) }
    static var wakeAttempts: Int { min(5, max(1, d.integer(forKey: "wakeAttempts"))) }
}

// MARK: - Страж

enum KeeperState: Equatable {
    case idle
    case working(String)
    case ok(String)
    case failed(String)

    var title: String {
        switch self {
        case .idle: return "Ожидание"
        case .working: return "Переподключаюсь…"
        case .ok: return "Подключено"
        case .failed: return "Не удалось"
        }
    }
    var detail: String {
        switch self {
        case .idle: return "Нажми «Подключиться сейчас» или настрой автозапуск из Команд."
        case .working(let s), .ok(let s), .failed(let s): return s
        }
    }
    var color: Color {
        switch self {
        case .idle: return .secondary
        case .working: return .orange
        case .ok: return .green
        case .failed: return .red
        }
    }
    var symbol: String {
        switch self {
        case .idle: return "personalhotspot"
        case .working: return "arrow.triangle.2.circlepath"
        case .ok: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
}

@MainActor
final class Keeper: ObservableObject {
    static let shared = Keeper()

    @Published private(set) var state: KeeperState = .idle
    @Published private(set) var logLines: [String] = UserDefaults.standard.stringArray(forKey: "log") ?? []
    private var busy = false

    // MARK: журнал

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        logLines.append("\(f.string(from: Date()))  \(s)")
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
        UserDefaults.standard.set(logLines, forKey: "log")
    }

    func clearLog() {
        logLines = []
        UserDefaults.standard.set(logLines, forKey: "log")
    }

    // MARK: переподключение

    /// Разбудить хотспот iPhone и подключить к нему iPad. Возвращает (успех, сообщение).
    @discardableResult
    func reconnect(source: String) async -> (Bool, String) {
        if busy { return (false, "Уже переподключаюсь") }
        busy = true
        defer { busy = false }

        let target = S.targetDevice
        let attempts = S.wakeAttempts
        log("▶︎ Переподключение (\(source)), телефон: \(target.isEmpty ? "первый найденный" : "«\(target)»")")

        var lastError = "неизвестная ошибка"
        for attempt in 1...attempts {
            state = .working("Бужу хотспот по Bluetooth… (попытка \(attempt) из \(attempts))")
            let (ssid, pw, err) = await wake(target: target, timeout: TimeInterval(S.wakeTimeout))
            guard let ssid, !ssid.isEmpty else {
                lastError = err ?? "телефон не отозвался"
                log("  попытка \(attempt): \(lastError)")
                if attempt < attempts { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                continue
            }
            log("  хотспот разбужен: «\(ssid)»")

            state = .working("Подключаюсь к «\(ssid)»… iOS спросит «Подключиться?»")
            switch await join(ssid: ssid, password: pw) {
            case .success:
                let msg = "iPad подключён к «\(ssid)»"
                log("✅ \(msg)")
                state = .ok(msg)
                return (true, msg)
            case .cancelled:
                let msg = "Подключение отменено"
                log("✋ \(msg)")
                state = .failed(msg)
                return (false, msg)
            case .failed(let e):
                lastError = e
                log("  подключение: \(e)")
                if attempt < attempts { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            }
        }
        let msg = "Не удалось: \(lastError)"
        log("❌ \(msg)")
        state = .failed(msg)
        return (false, msg)
    }

    private func wake(target: String, timeout: TimeInterval) async -> (String?, String?, String?) {
        await withCheckedContinuation { cont in
            HotspotBridge.wakeTarget(target, timeout: timeout, log: { [weak self] line in
                self?.log("  \(line)")
            }) { ssid, pw, err in
                cont.resume(returning: (ssid, pw, err))
            }
        }
    }

    private enum JoinResult { case success, cancelled, failed(String) }

    private func join(ssid: String, password: String?) async -> JoinResult {
        let cfg: NEHotspotConfiguration
        if let password, !password.isEmpty {
            cfg = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        } else {
            cfg = NEHotspotConfiguration(ssid: ssid)
        }
        cfg.joinOnce = false
        do {
            try await NEHotspotConfigurationManager.shared.apply(cfg)
        } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: e.code) {
            case .alreadyAssociated: break
            case .userDenied: return .cancelled
            case .internal: return .failed("системная ошибка (нет разрешения Hotspot Configuration в подписи?)")
            default: return .failed(e.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        // Проверяем, что реально сидим на хотспоте.
        for _ in 0..<5 {
            if await NEHotspotNetwork.fetchCurrent()?.ssid == ssid { return .success }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        return .failed("подключение не подтвердилось")
    }

    // MARK: проверка телефона

    func listDevices() async -> ([String], String?) {
        log("🔍 Поиск телефона по Bluetooth…")
        let r: ([String], String?) = await withCheckedContinuation { cont in
            HotspotBridge.listDevices(for: 8) { names, err in cont.resume(returning: (names, err)) }
        }
        log(r.0.isEmpty ? "  ничего не найдено\(r.1.map { ": \($0)" } ?? "")" : "  найдено: \(r.0.joined(separator: ", "))")
        return r
    }
}

// MARK: - Обновления

enum Updates {
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// (последняя версия, ссылка на релиз) или ошибка.
    static func latest() async -> Result<(String, URL), Error> {
        do {
            let url = URL(string: "https://api.github.com/repositories/\(kRepoID)/releases?per_page=100")!
            let (data, _) = try await URLSession.shared.data(from: url)
            let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            var best: (String, URL)?
            for r in list where r["draft"] as? Bool != true && r["prerelease"] as? Bool != true {
                guard let tag = r["tag_name"] as? String,
                      tag.range(of: #"^ipad-v\d+(\.\d+)*$"#, options: .regularExpression) != nil,
                      let page = (r["html_url"] as? String).flatMap({ URL(string: $0) }) else { continue }
                let v = String(tag.dropFirst("ipad-v".count))
                if best == nil || isNewer(v, than: best!.0) { best = (v, page) }
            }
            guard let best else { throw URLError(.badServerResponse) }
            return .success(best)
        } catch {
            return .failure(error)
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }
}
