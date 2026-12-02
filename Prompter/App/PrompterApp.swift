import SwiftUI

@main
struct PrompterApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Prompter", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 520)
        }
        .defaultSize(width: 860, height: 640)

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
    }
}

enum MainTab: Hashable {
    case session, study, knowledge, history, settings
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScaledRoot {
            TabView(selection: $model.selectedTab) {
                Tab("Сессия", systemImage: "waveform", value: MainTab.session) { SessionView() }
                Tab("Тренировка", systemImage: "graduationcap", value: MainTab.study) { StudyView() }
                Tab("Знания", systemImage: "books.vertical", value: MainTab.knowledge) { KnowledgeView() }
                Tab("История", systemImage: "clock.arrow.circlepath", value: MainTab.history) { HistoryView() }
                Tab("Настройки", systemImage: "gearshape", value: MainTab.settings) { SettingsView() }
            }
        }
        .overlay(alignment: .bottomTrailing) { TextScaleControl() }
    }
}

/// Значок в строке меню. Он виден всегда, поэтому через него приложение может открыть главное окно
/// из уведомления, даже если окно закрыто.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.isRunning ? "waveform.circle.fill" : "waveform.circle")
            .onAppear {
                model.openMainWindow = { openWindow(id: "main") }
            }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.isRunning ? "Остановить сессию" : "Начать сессию") { model.toggleSession() }
        Button("Подсказать сейчас") { model.requestSuggestions(trigger: .manual) }
            .disabled(!model.isRunning)
        Button("Окно подсказок") { model.toggleOverlay() }
        Divider()
        Button("Тренировка: \(model.study.today.done) из \(model.study.goal)") { model.showStudy() }
        Button("Открыть Prompter") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Выйти") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
