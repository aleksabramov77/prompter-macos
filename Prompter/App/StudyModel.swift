import Foundation
import Observation
import os

/// Тренировка слов: задания делает Claude Code на рабочей подписке, повторение идёт по интервалам,
/// напоминания приходят только когда нет созвона.
@MainActor
@Observable
final class StudyModel {
    struct Feedback: Equatable {
        var verdict: AnswerVerdict
        var answer: String
        var better: String = ""
        var comment: String = ""
        var alternatives: [String] = []
        /// Модель не смогла проверить: пользователь оценивает себя сам.
        var needsSelfCheck = false
    }

    private(set) var state = StudyState()
    private(set) var current: StudyExercise?
    private(set) var feedback: Feedback?
    private(set) var isGenerating = false
    private(set) var isJudging = false
    private(set) var problem: String?
    private(set) var lastReminder: String?

    var sessionsProvider: () -> [SessionRecord] = { [] }
    var isSessionRunning: () -> Bool = { false }
    var openStudyTab: () -> Void = {}

    private let settings: AppSettings
    private let runner = ClaudeCodeRunner()
    private let notifier = StudyNotifier()
    private let log = Logger(subsystem: "com.aleksandrabramov.Prompter", category: "study")
    private var shownThisSitting: Set<UUID> = []
    private var ticker: Task<Void, Never>?

    init(settings: AppSettings) {
        self.settings = settings
        state = Storage.load(StudyState.self, from: Storage.studyStateURL) ?? StudyState()
        notifier.onOpen = { [weak self] in self?.openStudyTab() }
        notifier.activate()
    }

    // MARK: - Сводка

    var goal: Int { max(settings.studyGoal, 1) }
    var today: StudyDay { StudyDeck.today(state, now: .now) }
    var streak: Int { StudyDeck.streak(state, goal: goal, now: .now) }
    var termCount: Int { state.terms.count }
    var exerciseCount: Int { state.exercises.count }
    var learnedCount: Int { state.progress.values.filter { $0.box >= 3 }.count }
    var hasWork: Bool { StudyDeck.nextExercise(in: state, now: .now) != nil }

    func term(for exercise: StudyExercise) -> StudyTerm? {
        state.terms.first { $0.key == exercise.termKey }
    }

    // MARK: - Запуск и фон

    func startBackground() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func tick() async {
        refreshTerms()
        let needing = StudyDeck.termsNeedingExercises(state)
        // Начатым словам письменные задания нужны сразу, остальным — раз в 6 часов.
        let startedNeedWriting = needing.contains { state.progress[$0.key] != nil }
        let stale = state.lastGeneratedAt.map { Date.now.timeIntervalSince($0) > 6 * 3600 } ?? true
        if !isGenerating, stale || startedNeedWriting, !needing.isEmpty,
           !isSessionRunning(), !CallDetector.isInCall {
            await generate()
        }
        await remindIfNeeded()
    }

    // MARK: - Слова и задания

    func refreshTerms() {
        var incoming = StudySources.terms(from: sessionsProvider())
        incoming += StudySources.terms(fromGlossary: Glossary.parse(settings.glossaryText))
        let path = settings.specVocabularyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty, let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) {
            incoming += StudySources.terms(fromSpecVocabulary: data)
        }
        let before = state.terms.count
        StudyDeck.merge(incoming, into: &state)
        if state.terms.count != before { save() }
    }

    func generate() async {
        guard !isGenerating else { return }
        refreshTerms()
        let terms = StudyDeck.termsNeedingExercises(state, limit: 12)
        guard !terms.isEmpty else {
            problem = "Для всех слов уже есть задания. Новые слова появятся после созвонов или в глоссарии."
            return
        }
        isGenerating = true
        problem = nil
        defer { isGenerating = false }
        do {
            let prompt = StudySources.generationPrompt(for: terms, brief: settings.projectBrief)
            let text = try await runner.run(prompt, model: .sonnet)
            let exercises = StudySources.parseExercises(text, known: terms)
            guard !exercises.isEmpty else {
                problem = "Claude Code ответил, но заданий в ответе не нашлось. Попробуйте ещё раз."
                log.error("No exercises parsed: \(text.prefix(400), privacy: .public)")
                return
            }
            state.exercises += exercises
            state.lastGeneratedAt = .now
            let covered = Set(exercises.map(\.termKey))
            let skippedNow = terms.map(\.key).filter { !covered.contains($0) }
            // Если ответ модели оборвался, заданий мало для всех слов: тогда никого не помечаем.
            if !skippedNow.isEmpty, covered.count * 2 >= terms.count {
                state.skipped = (state.skipped ?? []) + skippedNow
            }
            save()
            if current == nil, feedback == nil { next() }
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Тренировка

    func next() {
        feedback = nil
        current = StudyDeck.nextExercise(in: state, now: .now, skipping: shownThisSitting)
        if let current { shownThisSitting.insert(current.id) }
    }

    func submit(_ input: String) async {
        guard let exercise = current, feedback == nil, !isJudging else { return }
        if !exercise.kind.needsJudge {
            let verdict = StudyDeck.check(input, against: exercise)
            // Вставленное слово не совпало буквально: пусть модель решит, подходит ли оно по смыслу.
            let worthJudging = exercise.kind == .cloze && verdict == .wrong
                && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !worthJudging {
                finish(exercise, Feedback(verdict: verdict, answer: exercise.answer))
                return
            }
        }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            dontKnow()
            return
        }
        isJudging = true
        defer { isJudging = false }
        do {
            let text = try await runner.run(StudySources.judgePrompt(exercise: exercise, input: input), model: .haiku)
            if let judgement = StudySources.parseJudgement(text) {
                finish(exercise, Feedback(verdict: judgement.verdict, answer: exercise.answer, better: judgement.better, comment: judgement.comment, alternatives: judgement.alternatives))
                return
            }
            feedback = Feedback(verdict: .wrong, answer: exercise.answer, needsSelfCheck: true)
        } catch {
            log.error("Judge failed: \(error.localizedDescription, privacy: .public)")
            feedback = Feedback(verdict: .wrong, answer: exercise.answer, comment: "Не получилось проверить: \(error.localizedDescription)", needsSelfCheck: true)
        }
    }

    /// Проверка не удалась: пользователь сравнивает с образцом и оценивает себя.
    func selfCheck(correct: Bool) {
        guard let exercise = current, var feedback, feedback.needsSelfCheck else { return }
        feedback.verdict = correct ? .correct : .wrong
        feedback.needsSelfCheck = false
        finish(exercise, feedback)
    }

    func dontKnow() {
        guard let exercise = current, feedback == nil else { return }
        finish(exercise, Feedback(verdict: .wrong, answer: exercise.answer))
    }

    private func finish(_ exercise: StudyExercise, _ result: Feedback) {
        StudyDeck.record(result.verdict, for: exercise, in: &state, now: .now)
        feedback = result
        save()
    }

    // MARK: - Напоминания

    private func remindIfNeeded() async {
        guard settings.studyReminders else { return }
        let now = Date.now
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        let today = today
        let policy = ReminderPolicy(goal: goal)
        let situation = ReminderPolicy.Situation(
            minutesNow: (parts.hour ?? 0) * 60 + (parts.minute ?? 0),
            doneToday: today.done,
            sentToday: today.remindersSent,
            hasExercises: hasWork,
            inCall: CallDetector.isInCall,
            sessionRunning: isSessionRunning(),
            screenLocked: CallDetector.isScreenLocked
        )
        guard let slot = policy.slotToRemind(situation) else { return }
        markReminder(slot, now: now)
        let left = goal - today.done
        let minutes = max(1, Int((Double(left) * 0.75).rounded()))
        await notifier.send(title: "Пора позаниматься английским", body: "Осталось \(left) \(Self.tasksWord(left)) на сегодня, около \(minutes) мин.")
        lastReminder = now.formatted(date: .omitted, time: .shortened)
    }

    static func tasksWord(_ count: Int) -> String {
        let lastTwo = count % 100
        let last = count % 10
        if (11...14).contains(lastTwo) { return "заданий" }
        if last == 1 { return "задание" }
        if (2...4).contains(last) { return "задания" }
        return "заданий"
    }

    private func markReminder(_ slot: Int, now: Date) {
        let key = StudyDeck.dayKey(now)
        if let index = state.days.firstIndex(where: { $0.day == key }) {
            state.days[index].remindersSent.append(slot)
        } else {
            state.days.append(StudyDay(day: key, remindersSent: [slot]))
        }
        save()
    }

    func requestNotificationAccess() async -> Bool {
        await notifier.requestAccess()
    }

    func sendTestReminder() async {
        await notifier.send(title: "Тренировка английского", body: "Так будет выглядеть напоминание.")
    }

    private func save() {
        do {
            try Storage.save(state, to: Storage.studyStateURL)
        } catch {
            log.error("Save failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
