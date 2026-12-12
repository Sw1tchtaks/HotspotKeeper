import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var keeper: Keeper
    @AppStorage("targetDevice") private var target = ""
    @AppStorage("wakeTimeout") private var wakeTimeout = 25
    @AppStorage("wakeAttempts") private var wakeAttempts = 3

    @State private var sheet: InfoSheet?
    @State private var searching = false
    @State private var found: [String]?
    @State private var updateText: String?
    @State private var updateURL: URL?
    @State private var checkingUpdate = false

    var body: some View {
        Form {
            // Статус
            Section {
                HStack(spacing: 14) {
                    Image(systemName: keeper.state.symbol)
                        .font(.system(size: 30))
                        .foregroundStyle(keeper.state.color)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(keeper.state.title).font(.headline)
                        Text(keeper.state.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if case .working = keeper.state { ProgressView() }
                }
                .padding(.vertical, 6)
                Button {
                    Task { await keeper.reconnect(source: "вручную") }
                } label: {
                    Label("Подключиться сейчас", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(isWorking)
            }

            Section("Батарея") {
                row("🔋 Влияние на батарею", "iPhone ≈ 8–20%/час — оценки пользователей, не Apple.") {
                    Button("Подробнее") { sheet = .battery }
                }
            }

            Section("Телефон") {
                row("Имя iPhone", "Пусто — первый найденный.") {
                    TextField("первый найденный", text: $target)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(maxWidth: 260)
                }
                row("Проверить телефон", "Найти iPhone по Bluetooth.") {
                    if searching { ProgressView() } else {
                        Button("Проверить") { Task { await search() } }
                    }
                }
                if let found {
                    if found.isEmpty {
                        Text("Ничего не найдено. Bluetooth включён? iPhone рядом и с тем же Apple ID или в семье?")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(found, id: \.self) { name in
                            Button {
                                target = name
                            } label: {
                                HStack {
                                    Text(name).foregroundStyle(.primary)
                                    Spacer()
                                    if norm(name) == norm(target) {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    } else {
                                        Text("Выбрать").font(.footnote).foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("Переподключение") {
                row("Ждать ответ телефона", "Предел ожидания по Bluetooth.") {
                    Stepper("\(wakeTimeout) с", value: $wakeTimeout, in: 5...60, step: 5).fixedSize()
                }
                row("Попыток пробуждения", nil) {
                    Stepper("\(wakeAttempts)", value: $wakeAttempts, in: 1...5).fixedSize()
                }
            }

            Section {
                row("Автозапуск из Команд", "При обрыве хотспота — одно нажатие «Подключиться».") {
                    Button("Как настроить") { sheet = .shortcuts }
                }
            } header: {
                Text("Автоматически")
            } footer: {
                Text("iOS не даёт приложениям работать в фоне постоянно, поэтому страж запускается автоматизацией Команд в момент обрыва Wi‑Fi.")
            }

            Section("Программа") {
                row("Версия", nil) { Text(Updates.currentVersion).foregroundStyle(.secondary) }
                row("Обновления", updateText ?? "Проверить новую версию на GitHub.") {
                    if checkingUpdate { ProgressView() }
                    else if let updateURL { Link("Открыть", destination: updateURL) }
                    else { Button("Проверить") { Task { await checkUpdate() } } }
                }
                NavigationLink {
                    LogView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Журнал работы")
                        Text("Что делал страж.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                row("О программе", "Как устроено.") {
                    Button("Показать") { sheet = .about }
                }
            }
        }
        .navigationTitle("HotspotKeeper")
        .sheet(item: $sheet) { s in InfoSheetView(kind: s) }
    }

    private var isWorking: Bool {
        if case .working = keeper.state { return true }
        return false
    }

    private func norm(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "").lowercased() }

    private func search() async {
        searching = true
        found = nil
        let (names, _) = await keeper.listDevices()
        found = names
        searching = false
    }

    private func checkUpdate() async {
        checkingUpdate = true
        defer { checkingUpdate = false }
        switch await Updates.latest() {
        case .success(let (ver, url)):
            if Updates.isNewer(ver, than: Updates.currentVersion) {
                updateText = "Доступна версия \(ver)."
                updateURL = url
            } else {
                updateText = "Установлена последняя версия."
            }
        case .failure:
            updateText = "Не удалось проверить (нет интернета?)."
        }
    }

    /// Строка в стиле System Settings: заголовок + описание слева, контрол справа.
    @ViewBuilder
    private func row<C: View>(_ title: String, _ subtitle: String?, @ViewBuilder control: () -> C) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            control()
        }
    }
}

// MARK: - Журнал

struct LogView: View {
    @EnvironmentObject var keeper: Keeper

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if keeper.logLines.isEmpty {
                        Text("Журнал пуст.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(keeper.logLines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding()
            }
            .onAppear { proxy.scrollTo(keeper.logLines.count - 1, anchor: .bottom) }
        }
        .navigationTitle("Журнал работы")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Копировать") { UIPasteboard.general.string = keeper.logLines.joined(separator: "\n") }
                Button("Очистить", role: .destructive) { keeper.clearLog() }
            }
        }
    }
}

// MARK: - Справка

enum InfoSheet: String, Identifiable {
    case battery, shortcuts, about
    var id: String { rawValue }
}

struct InfoSheetView: View {
    let kind: InfoSheet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(.init(text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }

    private var title: String {
        switch kind {
        case .battery: return "Влияние на батарею"
        case .shortcuts: return "Автозапуск из Команд"
        case .about: return "О программе"
        }
    }

    private var text: String {
        switch kind {
        case .battery:
            return """
            **iPhone.** Главный расход — сама раздача: iPhone работает одновременно сотовым модемом и Wi‑Fi‑роутером. По оценкам пользователей (не данные Apple) это ≈ 8–20% заряда в час, в зависимости от модели, трафика и сигнала. От программы это не зависит: ручное подключение тратит столько же.

            **iPad.** Страж не работает в фоне постоянно: он запускается только при обрыве (из Команд или кнопкой) и живёт несколько секунд. Bluetooth‑поиск включается только на это время. Расход пренебрежимо мал.
            """
        case .shortcuts:
            return """
            Страж запускается автоматизацией в момент, когда iPad отключился от хотспота.

            1. Открой **Команды → Автоматизация → «+»**.
            2. Выбери **Wi‑Fi**, укажи сеть хотспота (например, «iPhone …») и событие **«Отключена»**.
            3. Включи **«Запускать сразу»**, выключи «Уведомлять при запуске».
            4. Действие: найди **«Переподключить к хотспоту»** (HotspotKeeper).
               Если его нет — добавь **«Открыть URL»** с адресом `hotspotkeeper://reconnect`.

            При обрыве страж разбудит iPhone, а iOS спросит **«Подключиться?»** — нажми «Подключиться». Это окно iOS показывает всегда, обойти его нельзя.

            Можно добавить и вторую автоматизацию — на отключение от домашней сети, чтобы при уходе из дома iPad сразу переходил на телефон.
            """
        case .about:
            return """
            **HotspotKeeper для iPad** — возвращает iPad на Личный хотспот iPhone при обрыве.

            **Как работает**
            1. Приватный системный фреймворк Sharing (`SFRemoteHotspotSession`) находит iPhone по Bluetooth и будит его хотспот — так же, как это делает меню Wi‑Fi. В ответ приходят имя сети и пароль.
            2. `NEHotspotConfiguration` подключает iPad к этой сети (iOS спрашивает подтверждение).

            **Требования**
            • iPhone и iPad с одним Apple ID или в одной семье, Bluetooth включён на обоих.
            • Установка своим сертификатом разработчика: в профиле нужны возможности **Hotspot Configuration** и **Access WiFi Information**.

            Версия для Mac: github.com/Sw1tchtaks/HotspotKeeper
            """
        }
    }
}
