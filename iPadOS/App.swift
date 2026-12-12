import SwiftUI
import AppIntents

@main
struct HotspotKeeperApp: App {
    @StateObject private var keeper = Keeper.shared

    init() { S.registerDefaults() }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SettingsView()
            }
            .environmentObject(keeper)
            // Запасной путь для Команд: «Открыть URL» hotspotkeeper://reconnect
            .onOpenURL { url in
                guard url.host == "reconnect" else { return }
                Task { await keeper.reconnect(source: "ссылка") }
            }
        }
    }
}

// MARK: - Действие для Команд

struct ReconnectIntent: AppIntent {
    static var title: LocalizedStringResource = "Переподключить к хотспоту"
    static var description = IntentDescription("Будит Личную точку доступа iPhone по Bluetooth и подключает iPad. iOS спросит «Подключиться?».")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        S.registerDefaults()
        let (_, msg) = await Keeper.shared.reconnect(source: "Команды")
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

struct KeeperShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ReconnectIntent(),
                    phrases: ["Переподключить \(.applicationName)"],
                    shortTitle: "Переподключить к хотспоту",
                    systemImageName: "personalhotspot")
    }
}
