import Foundation
import Testing
@testable import Prompter

struct StudyDeckTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Bishkek")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private func state(terms: [String], kinds: [ExerciseKind] = [.choice, .cloze, .translate]) -> StudyState {
        var state = StudyState()
        state.terms = terms.map { StudyTerm(term: $0, translation: "", example: "", source: .specs) }
        state.exercises = terms.flatMap { term in
            kinds.map { StudyExercise(term: term, kind: $0, prompt: "\(term) ____", answer: term, options: [term, "other"]) }
        }
        return state
    }

    @Test func newTermStartsWithRecognition() throws {
        let state = state(terms: ["roll out"])
        let next = try #require(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar))
        #expect(next.kind == .cloze)
    }

    @Test func newTermGetsWritingFollowUpTheSameDay() throws {
        var state = state(terms: ["roll out"], kinds: [.choice, .translate, .reply])
        let first = try #require(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar))
        #expect(first.kind == .choice)
        StudyDeck.record(.correct, for: first, in: &state, now: date(2), calendar: calendar)
        #expect(state.progress["roll out"]?.box == 0)

        let followUp = try #require(StudyDeck.nextExercise(in: state, now: date(2), skipping: [first.id], calendar: calendar))
        #expect(followUp.kind.isWriting)
        StudyDeck.record(.correct, for: followUp, in: &state, now: date(2), calendar: calendar)
        #expect(state.progress["roll out"]?.box == 1)
        #expect(StudyDeck.nextExercise(in: state, now: date(2, 18), skipping: [first.id, followUp.id], calendar: calendar) == nil)
    }

    @Test func correctAnswersMoveTermUpTheBoxes() throws {
        var state = state(terms: ["roll out"])
        let writing = try #require(state.exercises.first { $0.kind == .translate })
        StudyDeck.record(.correct, for: writing, in: &state, now: date(2), calendar: calendar)
        var progress = try #require(state.progress["roll out"])
        #expect(progress.box == 1)
        #expect(progress.due == calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date(2))))

        StudyDeck.record(.correct, for: writing, in: &state, now: date(3), calendar: calendar)
        progress = try #require(state.progress["roll out"])
        #expect(progress.box == 2)
        #expect(progress.due == calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: date(3))))
    }

    @Test func reviewsRotateThroughWritingKinds() throws {
        var state = state(terms: ["roll out"], kinds: [.choice, .translate, .reply, .compose])
        let reply = try #require(state.exercises.first { $0.kind == .reply })
        state.progress["roll out"] = TermProgress(box: 2, due: date(1), correct: 2, lastExerciseID: reply.id, lastKind: .reply)
        let next = try #require(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar))
        #expect(next.kind == .compose)
    }

    @Test func skippedTermsAreNeverShown() {
        var state = state(terms: ["payment"])
        state.skipped = ["payment"]
        #expect(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar) == nil)
        #expect(StudyDeck.termsNeedingExercises(state).isEmpty)
    }

    @Test func wrongAnswerBringsTermBackTomorrow() throws {
        var state = state(terms: ["roll out"])
        state.progress["roll out"] = TermProgress(box: 4, due: date(2))
        StudyDeck.record(.wrong, for: state.exercises[0], in: &state, now: date(2), calendar: calendar)
        let progress = try #require(state.progress["roll out"])
        #expect(progress.box == 1)
        #expect(progress.wrong == 1)
        #expect(StudyDeck.nextExercise(in: state, now: date(2, 18), calendar: calendar) == nil)
        #expect(StudyDeck.nextExercise(in: state, now: date(3, 9), calendar: calendar) != nil)
    }

    @Test func dueTermsComeBeforeNewOnes() throws {
        var state = state(terms: ["new word", "old word"])
        state.progress["old word"] = TermProgress(box: 2, due: date(1))
        let next = try #require(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar))
        #expect(next.termKey == "old word")
    }

    @Test func repeatedTermGetsAnotherKindOfExercise() throws {
        var state = state(terms: ["roll out"])
        let first = state.exercises[0]
        state.progress["roll out"] = TermProgress(box: 1, due: date(1), lastExerciseID: first.id, lastKind: first.kind)
        let next = try #require(StudyDeck.nextExercise(in: state, now: date(2), calendar: calendar))
        #expect(next.id != first.id)
        #expect(next.kind != first.kind)
    }

    @Test func limitsNewTermsPerDay() {
        let words = (0..<(StudyDeck.newTermsPerDay + 2)).map { "word\($0)" }
        var state = state(terms: words)
        for word in words.prefix(StudyDeck.newTermsPerDay) {
            let exercise = state.exercises.first { $0.termKey == word && $0.kind.isWriting }!
            StudyDeck.record(.correct, for: exercise, in: &state, now: date(2), calendar: calendar)
        }
        #expect(StudyDeck.nextExercise(in: state, now: date(2, 15), calendar: calendar) == nil)
        #expect(StudyDeck.nextExercise(in: state, now: date(3, 9), calendar: calendar) != nil)
    }

    @Test func skipsExercisesShownThisSitting() {
        let state = state(terms: ["roll out"], kinds: [.choice])
        let only = state.exercises[0]
        #expect(StudyDeck.nextExercise(in: state, now: date(2), skipping: [only.id], calendar: calendar) == nil)
    }

    @Test func countsTodayAndStreak() {
        var state = state(terms: ["a1", "b2", "c3"])
        for (day, count) in [(1, 3), (2, 3), (3, 1)] {
            for index in 0..<count {
                StudyDeck.record(.correct, for: state.exercises[index], in: &state, now: date(day), calendar: calendar)
            }
        }
        #expect(StudyDeck.today(state, now: date(3), calendar: calendar).done == 1)
        #expect(StudyDeck.streak(state, goal: 3, now: date(3), calendar: calendar) == 2)
        #expect(StudyDeck.streak(state, goal: 3, now: date(5), calendar: calendar) == 0)
    }

    @Test func mergeKeepsProgressAndPrefersCallSource() {
        var state = StudyState()
        StudyDeck.merge([StudyTerm(term: "Roll out", translation: "", example: "", source: .specs)], into: &state)
        state.progress["roll out"] = TermProgress(box: 3, due: date(9))
        StudyDeck.merge([
            StudyTerm(term: "roll out", translation: "выкатить", example: "We roll out on Monday.", source: .call),
            StudyTerm(term: "hotfix", translation: "", example: "", source: .glossary),
        ], into: &state)
        #expect(state.terms.count == 2)
        #expect(state.terms[0].source == .call)
        #expect(state.terms[0].translation == "выкатить")
        #expect(state.progress["roll out"]?.box == 3)
    }

    @Test func termsNeedingExercisesPutsCallWordsFirst() {
        var state = StudyState()
        state.terms = [
            StudyTerm(term: "spec word", translation: "", example: "", source: .specs),
            StudyTerm(term: "call word", translation: "", example: "", source: .call),
            StudyTerm(term: "covered", translation: "", example: "", source: .call),
        ]
        state.exercises = [ExerciseKind.translate, .reply, .fix].map { StudyExercise(term: "covered", kind: $0, prompt: "x", answer: "covered") }
        state.exercises.append(StudyExercise(term: "call word", kind: .cloze, prompt: "____", answer: "call word"))
        #expect(StudyDeck.termsNeedingExercises(state).map(\.term) == ["call word", "spec word"])
    }

    @Test func checksAnswersWithTypos() {
        let exercise = StudyExercise(term: "deployment", kind: .cloze, prompt: "The ____ failed.", answer: "deployment|deploy")
        #expect(StudyDeck.check("Deployment", against: exercise) == .correct)
        #expect(StudyDeck.check(" deploy ", against: exercise) == .correct)
        #expect(StudyDeck.check("deploymnt", against: exercise) == .almost)
        #expect(StudyDeck.check("release", against: exercise) == .wrong)
        #expect(StudyDeck.check("", against: exercise) == .wrong)
        let short = StudyExercise(term: "fix", kind: .cloze, prompt: "____", answer: "fix")
        #expect(StudyDeck.check("fox", against: short) == .wrong)
    }

    @Test func oldStateFileStillLoads() throws {
        let json = #"{"terms":[],"exercises":[{"term":"x","kind":"cloze","prompt":"____"}],"progress":{},"days":[]}"#
        let state = try JSONDecoder().decode(StudyState.self, from: Data(json.utf8))
        #expect(state.exercises.first?.answer == "")
    }
}

struct StudySourcesTests {
    @Test func takesStuckWordsFromCalls() {
        let session = SessionRecord(startedAt: .now, stuck: [
            StuckMoment(date: .now, utterance: "We need to, um…", words: ["roll out", "ship", "deploy"], phrases: []),
            StuckMoment(date: .now, utterance: "The ticket is…", words: ["Roll out", "ok"], phrases: []),
        ])
        let terms = StudySources.terms(from: [session])
        #expect(terms.map(\.term) == ["roll out", "ship"])
        #expect(terms.first?.example == "We need to, um…")
        #expect(terms.first?.source == .call)
    }

    @Test func glossaryPutsEnglishFirst() {
        let terms = StudySources.terms(fromGlossary: Glossary.parse("""
        выкатка = rollout
        on-call = дежурство
        только = русский
        """))
        #expect(terms.map(\.term) == ["rollout", "on-call"])
        #expect(terms.map(\.translation) == ["выкатка", "дежурство"])
    }

    @Test func readsSpecVocabulary() {
        let json = #"[{"term":"opt in","ru":"дать согласие","example":"The member opts in.","level":"B1"}]"#
        let terms = StudySources.terms(fromSpecVocabulary: Data(json.utf8))
        #expect(terms == [StudyTerm(term: "opt in", translation: "дать согласие", example: "The member opts in.", source: .specs)])
    }

    @Test func parsesExercisesAndDropsBrokenOnes() {
        let known = [StudyTerm(term: "roll out", translation: "", example: "", source: .call)]
        let text = """
        Here you go:
        [
          {"term": "roll out", "kind": "choice", "prompt": "We ____ the fix today.", "answer": "roll out", "options": ["roll out", "roll up", "roll over"]},
          {"term": "roll out", "kind": "cloze", "prompt": "We ____ on Monday.", "answer": "roll out", "hint": "выкатываем"},
          {"term": "roll out", "kind": "cloze", "prompt": "No gap here.", "answer": "roll out"},
          {"term": "roll out", "kind": "choice", "prompt": "____", "answer": "missing", "options": ["a", "b"]},
          {"term": "unknown", "kind": "translate", "prompt": "Переведи", "answer": "x"},
          {"term": "roll out", "kind": "compose", "prompt": "Write about a release.", "answer": "We roll out the release at 5."}
        ]
        """
        let exercises = StudySources.parseExercises(text, known: known)
        #expect(exercises.map(\.kind) == [.choice, .cloze, .compose])
        #expect(Set(exercises.map(\.id)).count == 3)
    }

    @Test func parsesJudgement() {
        let text = #"Sure. {"verdict": "almost", "better": "We roll out the fix.", "comment": "Нужен артикль."}"#
        #expect(StudySources.parseJudgement(text) == StudySources.Judgement(verdict: .almost, better: "We roll out the fix.", comment: "Нужен артикль."))
        #expect(StudySources.parseJudgement("no json") == nil)
    }

    @Test func parsesAlternativesUpToTwo() {
        let text = #"{"verdict": "correct", "better": "We'll roll it out on Friday.", "alternatives": ["It goes live on Friday.", " ", "We ship it Friday.", "Third one"], "comment": "Хорошо."}"#
        let judgement = StudySources.parseJudgement(text)
        #expect(judgement?.verdict == .correct)
        #expect(judgement?.alternatives == ["It goes live on Friday.", "We ship it Friday."])
    }

    @Test func generationPromptListsTermsWithContext() {
        let prompt = StudySources.generationPrompt(for: [
            StudyTerm(term: "roll out", translation: "выкатить", example: "We need to, um…", source: .call),
        ], brief: "Payments epic")
        #expect(prompt.contains("1. roll out — выкатить | context: We need to, um…"))
        #expect(prompt.contains("Payments epic"))
    }
}

struct ReminderPolicyTests {
    private let policy = ReminderPolicy()

    private func situation(at minutes: Int, done: Int = 0, sent: [Int] = [], inCall: Bool = false, session: Bool = false, locked: Bool = false, hasExercises: Bool = true) -> ReminderPolicy.Situation {
        .init(minutesNow: minutes, doneToday: done, sentToday: sent, hasExercises: hasExercises, inCall: inCall, sessionRunning: session, screenLocked: locked)
    }

    @Test func remindsOncePerHourFromElevenToEight() {
        #expect(policy.slotToRemind(situation(at: 10 * 60 + 59)) == nil)
        #expect(policy.slotToRemind(situation(at: 11 * 60)) == 11 * 60)
        #expect(policy.slotToRemind(situation(at: 11 * 60 + 40, sent: [11 * 60])) == nil)
        #expect(policy.slotToRemind(situation(at: 12 * 60 + 5, sent: [11 * 60])) == 12 * 60)
        #expect(policy.slotToRemind(situation(at: 20 * 60 + 30)) == 20 * 60)
        #expect(policy.slotToRemind(situation(at: 21 * 60)) == nil)
    }

    @Test func missedHourDuringMeetingIsNotSentLater() {
        #expect(policy.slotToRemind(situation(at: 14 * 60 + 10, inCall: true)) == nil)
        #expect(policy.slotToRemind(situation(at: 15 * 60 + 2)) == 15 * 60)
    }

    @Test func staysQuietDuringCallsSessionsAndLock() {
        let minutes = 15 * 60 + 10
        #expect(policy.slotToRemind(situation(at: minutes, inCall: true)) == nil)
        #expect(policy.slotToRemind(situation(at: minutes, session: true)) == nil)
        #expect(policy.slotToRemind(situation(at: minutes, locked: true)) == nil)
    }

    @Test func staysQuietWhenGoalIsDoneOrNothingToDo() {
        let minutes = 18 * 60 + 40
        #expect(policy.slotToRemind(situation(at: minutes, done: 20)) == nil)
        #expect(policy.slotToRemind(situation(at: minutes, hasExercises: false)) == nil)
    }
}

struct StudyReminderTextTests {
    @Test @MainActor func tasksWordAgreesWithNumber() {
        #expect([1, 2, 5, 11, 14, 21, 22, 25, 101].map(StudyModel.tasksWord) ==
            ["задание", "задания", "заданий", "заданий", "заданий", "задание", "задания", "заданий", "задание"])
    }
}

struct TextScaleTests {
    @Test func clampsAndRoundsToSteps() {
        #expect(TextScale.clamp(1.24) == 1.2)
        #expect(abs(TextScale.clamp(1.26) - 1.3) < 0.0001)
        #expect(TextScale.clamp(0.1) == TextScale.range.lowerBound)
        #expect(TextScale.clamp(5) == TextScale.range.upperBound)
        #expect(TextScale.clamp(0) == TextScale.range.lowerBound)
    }
}
