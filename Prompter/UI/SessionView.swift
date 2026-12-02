import SwiftUI

struct SessionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                Button {
                    model.toggleSession()
                } label: {
                    Label(model.isRunning ? "Остановить" : "Начать сессию",
                          systemImage: model.isRunning ? "stop.fill" : "mic.fill")
                        .frame(minWidth: 160)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(model.isRunning ? .red : .accentColor)
                .disabled(isStarting)

                Button("Окно подсказок") { model.toggleOverlay() }
                    .controlSize(.large)

                statusText
            }

            HStack(spacing: 24) {
                Toggle("Слушать собеседника", isOn: $settings.listenToPartner)
                Toggle("Переводить собеседника", isOn: $settings.translatePartner)
                    .disabled(!settings.listenToPartner)
                Toggle("Подсказывать автоматически", isOn: $settings.autoSuggest)
            }
            .disabled(model.isRunning)

            HStack(spacing: 16) {
                Picker("Реплики собеседника", selection: $settings.partnerSource) {
                    ForEach(AppSettings.PartnerSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .frame(maxWidth: 460)
                .disabled(!settings.listenToPartner || model.isRunning)

                if settings.listenToPartner, settings.partnerSource != .systemAudio {
                    MeetCaptionsBadge()
                }
            }

            if model.isRunning {
                HStack(spacing: 24) {
                    LevelMeter(title: "Я", level: model.micLevel)
                    if settings.listenToPartner {
                        if model.partnerFromCaptions {
                            Label("Собеседник: субтитры Meet", systemImage: "captions.bubble.fill")
                                .scaledFont(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            LevelMeter(title: "Собеседник", level: model.partnerLevel)
                        }
                    }
                }
            }

            ForEach(model.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .scaledFont(.callout)
            }

            GroupBox("Расшифровка") {
                TranscriptList(transcript: model.transcript, translations: model.partnerTranslations)
                    .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
            }

            Text("Совет: в наушниках Prompter не путает ваш голос с голосом собеседника. Горячая клавиша ⌥⌘Space — подсказать сейчас.")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }

    private var isStarting: Bool {
        if case .starting = model.status { return true }
        return false
    }

    @ViewBuilder
    private var statusText: some View {
        switch model.status {
        case .idle:
            Text("Готов к работе").foregroundStyle(.secondary)
        case .starting(let message):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(message).foregroundStyle(.secondary)
            }
        case .running:
            Text("Идёт сессия").foregroundStyle(.green)
        case .failed(let message):
            Text(message).foregroundStyle(.red).lineLimit(3)
        }
    }
}

/// Состояние расширения «Prompter: субтитры Meet»: пульс приходит раз в 5 секунд, поэтому строка
/// перерисовывается по таймеру, чтобы заметить, что расширение замолчало.
struct MeetCaptionsBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let status = model.meetStatus
            if let problem = model.meetServerProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if status.isActive(now: context.date) {
                Label(activeText(status), systemImage: "captions.bubble.fill")
                    .foregroundStyle(.green)
            } else if status.isConnected(now: context.date) {
                Label("Расширение Meet подключено, включите субтитры в созвоне", systemImage: "captions.bubble")
                    .foregroundStyle(.secondary)
            } else {
                Label("Расширение Meet не подключено", systemImage: "captions.bubble")
                    .foregroundStyle(.secondary)
                    .help("Установите расширение из папки MeetCaptionsExtension и откройте созвон в Google Meet.")
            }
        }
        .scaledFont(.callout)
        .lineLimit(2)
    }

    private func activeText(_ status: MeetCaptionsStatus) -> String {
        guard let speaker = status.lastSpeaker else { return "Субтитры Meet идут" }
        return "Субтитры Meet идут, последним говорил: \(speaker)"
    }
}

struct LevelMeter: View {
    var title: String
    var level: Float

    var body: some View {
        HStack(spacing: 8) {
            Text(title).scaledFont(.caption).foregroundStyle(.secondary)
            ProgressView(value: Double(max(0, min(1, (level + 60) / 60))))
                .frame(width: 120)
        }
    }
}

struct TranscriptList: View {
    var transcript: LiveTranscript
    var translations: [UUID: String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(transcript.lines) { line in
                        row(speaker: line.speaker, title: line.displayName, text: line.text, translation: translations[line.id])
                    }
                    ForEach([Speaker.partner, .me], id: \.self) { speaker in
                        if let pending = transcript.volatile[speaker] {
                            row(speaker: speaker, title: transcript.volatileNames[speaker] ?? speaker.displayName, text: pending, translation: nil)
                                .opacity(0.6)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: transcript) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private func row(speaker: Speaker, title: String, text: String, translation: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .scaledFont(.caption, weight: .semibold)
                .foregroundStyle(speaker == .me ? Color.accentColor : .secondary)
            Text(text).textSelection(.enabled)
            if let translation {
                Text(translation).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}
