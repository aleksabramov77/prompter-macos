import SwiftUI

/// Тренировка слов: по одному заданию, сразу видно, верно ли и как сказать лучше.
struct StudyView: View {
    @Environment(AppModel.self) private var model
    @State private var input = ""
    @FocusState private var inputFocused: Bool

    private var study: StudyModel { model.study }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .padding(20)
        .onAppear {
            study.refreshTerms()
            if study.current == nil, study.feedback == nil { study.next() }
        }
        .onChange(of: study.current?.id) {
            input = ""
            inputFocused = true
        }
    }

    // MARK: - Шапка

    private var header: some View {
        let today = study.today
        return HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Сегодня \(today.done) из \(study.goal)")
                    .scaledFont(.title2, weight: .semibold)
                ProgressView(value: Double(min(today.done, study.goal)), total: Double(study.goal))
                    .frame(maxWidth: 260)
            }
            Spacer()
            stat("Серия", "\(study.streak) дн.")
            stat("Выучено", "\(study.learnedCount) из \(study.termCount)")
            if today.done > 0 {
                stat("Верно", "\(Int((Double(today.correct) / Double(today.done) * 100).rounded()))%")
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value).scaledFont(.headline, monospacedDigit: true)
            Text(title).scaledFont(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Задание

    @ViewBuilder
    private var content: some View {
        if let exercise = study.current {
            exerciseCard(exercise)
            if let feedback = study.feedback {
                feedbackCard(feedback, exercise: exercise)
            }
        } else if study.isGenerating {
            placeholder("Claude Code готовит задания на рабочей подписке. Обычно это 1–2 минуты.", spinner: true)
        } else if study.exerciseCount == 0 {
            VStack(alignment: .leading, spacing: 10) {
                placeholder("Заданий пока нет. Слова берутся из ваших запинок на созвонах, глоссария и словаря спецификаций (\(study.termCount) сейчас).")
                Button("Сделать задания") { Task { await study.generate() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(study.termCount == 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                placeholder(study.today.done >= study.goal
                    ? "Норма на сегодня выполнена. Следующие слова придут по расписанию повторения."
                    : "На сегодня всё повторено, а новых слов больше 8 в день не даю. Можно сделать задания для новых слов.")
                Button("Ещё задания") { Task { await study.generate() } }
            }
        }
    }

    private func exerciseCard(_ exercise: StudyExercise) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exercise.kind.title.uppercased())
                .scaledFont(.caption, weight: .semibold)
                .foregroundStyle(.secondary)
            Text(exercise.prompt)
                .scaledFont(.title3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !exercise.hint.isEmpty, exercise.kind == .cloze {
                Text("Подсказка: \(exercise.hint)")
                    .foregroundStyle(.secondary)
            }

            if exercise.kind == .choice {
                choiceButtons(exercise)
            } else {
                answerField(exercise)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }

    private func choiceButtons(_ exercise: StudyExercise) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(exercise.options.enumerated()), id: \.offset) { index, option in
                Button {
                    Task { await study.submit(option) }
                } label: {
                    Text("\(index + 1). \(option)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                .disabled(study.feedback != nil)
            }
        }
    }

    private func answerField(_ exercise: StudyExercise) -> some View {
        let isLong = exercise.kind.isWriting
        return VStack(alignment: .leading, spacing: 8) {
            TextField(isLong ? "Напишите по-английски" : "Слово", text: $input, axis: isLong ? .vertical : .horizontal)
                .textFieldStyle(.roundedBorder)
                .scaledFont(.title3)
                .lineLimit(isLong ? 2...5 : 1...1)
                .focused($inputFocused)
                .disabled(study.feedback != nil || study.isJudging)
                .onSubmit { submit() }
            HStack {
                Button("Проверить") { submit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: isLong ? [.command] : [])
                    .disabled(study.feedback != nil || study.isJudging)
                Button("Не знаю") { study.dontKnow() }
                    .disabled(study.feedback != nil || study.isJudging)
                if study.isJudging {
                    ProgressView().controlSize(.small)
                    Text("Проверяю…").foregroundStyle(.secondary)
                } else if isLong {
                    Text("⌘↩ — проверить").scaledFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func submit() {
        guard study.feedback == nil else {
            study.next()
            return
        }
        let text = input
        Task { await study.submit(text) }
    }

    // MARK: - Результат

    private func feedbackCard(_ feedback: StudyModel.Feedback, exercise: StudyExercise) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if feedback.needsSelfCheck {
                Label("Сравните с образцом", systemImage: "questionmark.circle")
                    .scaledFont(.headline)
            } else {
                verdictLabel(feedback.verdict)
            }

            if !feedback.better.isEmpty, StudyDeck.normalize(feedback.better) != StudyDeck.normalize(input) {
                row("Лучше так", feedback.better)
            }
            if !feedback.alternatives.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Можно ещё так").scaledFont(.caption).foregroundStyle(.secondary)
                    ForEach(feedback.alternatives, id: \.self) { alternative in
                        Text("• \(alternative)").scaledFont(.title3).textSelection(.enabled)
                    }
                }
            }
            if feedback.verdict != .correct || exercise.kind.needsJudge {
                row(exercise.kind.needsJudge ? "Образец" : "Ответ", feedback.answer.replacingOccurrences(of: "|", with: " / "))
            }
            if !feedback.comment.isEmpty {
                Text(feedback.comment)
            }
            if let term = study.term(for: exercise) {
                let translation = term.translation.isEmpty ? "" : " — \(term.translation)"
                Text("\(term.term)\(translation) · \(term.source.title)")
                    .scaledFont(.callout, weight: .medium)
            }
            if !exercise.explanation.isEmpty {
                Text(exercise.explanation)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if feedback.needsSelfCheck {
                    Button("Я ответил верно") { study.selfCheck(correct: true) }
                    Button("Ошибся") { study.selfCheck(correct: false) }
                } else {
                    Button("Дальше") { study.next() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [])
                }
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color(for: feedback).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func verdictLabel(_ verdict: AnswerVerdict) -> some View {
        switch verdict {
        case .correct: Label("Верно", systemImage: "checkmark.circle.fill").scaledFont(.headline).foregroundStyle(.green)
        case .almost: Label("Почти: смысл верный, есть ошибка", systemImage: "checkmark.circle").scaledFont(.headline).foregroundStyle(.orange)
        case .wrong: Label("Пока нет", systemImage: "arrow.uturn.backward.circle").scaledFont(.headline).foregroundStyle(.red)
        }
    }

    private func color(for feedback: StudyModel.Feedback) -> Color {
        if feedback.needsSelfCheck { return .blue }
        switch feedback.verdict {
        case .correct: return .green
        case .almost: return .orange
        case .wrong: return .red
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).scaledFont(.caption).foregroundStyle(.secondary)
            Text(value).scaledFont(.title3).textSelection(.enabled)
        }
    }

    // MARK: - Низ

    private var footer: some View {
        HStack(spacing: 12) {
            if study.isGenerating {
                ProgressView().controlSize(.small)
                Text("Готовлю новые задания…").foregroundStyle(.secondary)
            } else {
                Button("Новые задания") { Task { await study.generate() } }
                    .help("Claude Code на рабочей подписке сделает задания для слов, у которых их пока мало")
            }
            if let problem = study.problem {
                Text(problem)
                    .scaledFont(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Spacer()
            Text("Слов: \(study.termCount) · заданий: \(study.exerciseCount)")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func placeholder(_ text: String, spinner: Bool = false) -> some View {
        HStack(spacing: 10) {
            if spinner { ProgressView().controlSize(.small) }
            Text(text).foregroundStyle(.secondary)
        }
    }
}
