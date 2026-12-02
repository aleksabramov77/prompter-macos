import Foundation

/// Откуда берутся слова и как просить модель сделать из них задания.
enum StudySources {
    /// Слова, на которых пользователь запнулся в созвонах, со своей фразой как примером.
    static func terms(from sessions: [SessionRecord], limit: Int = 60) -> [StudyTerm] {
        var result: [StudyTerm] = []
        var seen = Set<String>()
        for session in sessions {
            for moment in session.stuck {
                for word in moment.words.prefix(2) {
                    let key = StudyDeck.normalize(word)
                    guard !key.isEmpty, key.count >= 3, seen.insert(key).inserted else { continue }
                    result.append(StudyTerm(term: word, translation: "", example: moment.utterance, source: .call))
                    if result.count >= limit { return result }
                }
            }
        }
        return result
    }

    /// Пары глоссария, где одна сторона английская.
    static func terms(fromGlossary entries: [GlossaryEntry]) -> [StudyTerm] {
        entries.compactMap { entry in
            let termIsLatin = SpeechVocabulary.isLatin(entry.term)
            let translationIsLatin = SpeechVocabulary.isLatin(entry.translation)
            if translationIsLatin, !termIsLatin {
                return StudyTerm(term: entry.translation, translation: entry.term, example: "", source: .glossary)
            }
            if termIsLatin {
                return StudyTerm(term: entry.term, translation: entry.translation, example: "", source: .glossary)
            }
            return nil
        }
    }

    /// Словарь из спецификаций (`vocab-all.json`): term, ru, example.
    static func terms(fromSpecVocabulary data: Data) -> [StudyTerm] {
        struct Entry: Decodable {
            var term: String
            var ru: String?
            var example: String?
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.map { StudyTerm(term: $0.term, translation: $0.ru ?? "", example: $0.example ?? "", source: .specs) }
    }

    // MARK: - Генерация заданий

    static func generationPrompt(for terms: [StudyTerm], brief: String) -> String {
        let list = terms.enumerated().map { index, term in
            var line = "\(index + 1). \(term.term)"
            if !term.translation.isEmpty { line += " — \(term.translation)" }
            if !term.example.isEmpty { line += " | context: \(term.example)" }
            return line
        }.joined(separator: "\n")
        let project = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        You write English practice exercises for a Russian-speaking frontend developer (React, TypeScript) \
        at a dating-platform company. Level: B1. Goal: the work words below must stick, so every exercise \
        uses a realistic sentence from his daily work: standups, code review, Jira, releases, calls with QA and product.
        \(project.isEmpty ? "" : "\nAbout his project:\n\(project)\n")
        Words (some have a Russian translation and the sentence where he got stuck on a call):
        \(list)

        For EACH word write exactly 4 exercises: ONE recognition exercise ("choice" or "cloze") and THREE \
        different writing exercises from "translate", "reply", "compose", "fix", "answer". Kinds:
        - "choice": a sentence with ____ and 3 options; "answer" is the correct option.
        - "cloze": a sentence with ____ for the word (the word itself or its form); "hint" is the Russian translation; \
        "answer" lists accepted forms separated by "|".
        - "translate": a short Russian sentence (prompt) to translate; "answer" is one natural English translation.
        - "reply": a short message from a colleague in Slack or at a standup, quoted, then "Reply using «WORD»." \
        (prompt in English); "answer" is a natural model reply.
        - "compose": a one-line work situation, then "Write one sentence with «WORD»." (prompt in English); \
        "answer" is a model sentence.
        - "fix": an English sentence where the word is used wrongly (wrong form, preposition, word order or a typical \
        Russian-speaker mistake), then "Fix the mistake." (prompt in English); "answer" is the corrected sentence.
        - "answer": a short question about his work that is natural to answer with the word; "answer" is a model answer.
        Make them interesting: real situations, real colleagues' tone, a bit of humour is fine. Sentences: short, B1, plain verbs.
        "explanation" is one short sentence in Russian: what the word means or a usage note.
        Skip a word (write nothing for it) if it is not English, makes no sense as vocabulary, or is too basic for \
        a B1 developer (A1–A2 words like "payment", "example", "page", "user").

        Reply with ONLY a JSON array, no prose, no code fence. Items:
        {"term": "...", "kind": "choice|cloze|translate|compose|answer", "prompt": "...", "answer": "...", \
        "options": ["..."], "hint": "...", "explanation": "..."}
        """
    }

    /// Достаёт JSON-массив заданий из ответа модели, даже если вокруг есть текст.
    static func parseExercises(_ text: String, known terms: [StudyTerm]) -> [StudyExercise] {
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let items = try? JSONDecoder().decode([StudyExercise].self, from: data) else { return [] }
        let keys = Set(terms.map(\.key))
        return items.compactMap { item -> StudyExercise? in
            var exercise = item
            exercise.id = UUID()
            exercise.prompt = exercise.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            exercise.answer = exercise.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !exercise.prompt.isEmpty, keys.contains(exercise.termKey) else { return nil }
            switch exercise.kind {
            case .choice:
                let options = exercise.options.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard options.count >= 2, options.contains(where: { StudyDeck.normalize($0) == StudyDeck.normalize(exercise.answer) }) else { return nil }
                exercise.options = options
            case .cloze:
                guard exercise.prompt.contains("___"), !exercise.answer.isEmpty else { return nil }
            case .translate, .compose, .answer, .reply, .fix:
                break
            }
            return exercise
        }
    }

    // MARK: - Проверка свободного ответа

    static func judgePrompt(exercise: StudyExercise, input: String) -> String {
        """
        You check an English exercise for a Russian-speaking developer (B1). Be kind but honest.
        Judge by MEANING, not by matching the model answer: any natural English that does the task and uses the \
        target word (or a correct form or a close synonym in a gap) is "correct". Small typos are fine. \
        Use "almost" when the meaning is right but there is a grammar or word-choice mistake, \
        and "wrong" only when the meaning or the target word is wrong or missing.
        Exercise kind: \(exercise.kind.rawValue)
        Target word: \(exercise.term)
        Task: \(exercise.prompt)
        Model answer (one possible answer, not the only one): \(exercise.answer)
        His answer: \(input)

        Reply with ONLY one JSON object, no prose:
        {"verdict": "correct|almost|wrong", \
        "better": "his answer corrected and made natural; the same text if it is already fine", \
        "alternatives": ["one or two other natural ways a native colleague would say it"], \
        "comment": "one short sentence in Russian: what to fix, or what was good"}
        """
    }

    struct Judgement: Equatable, Sendable {
        var verdict: AnswerVerdict
        var better: String
        var comment: String
        var alternatives: [String] = []
    }

    static func parseJudgement(_ text: String) -> Judgement? {
        struct Raw: Decodable {
            var verdict: String
            var better: String?
            var comment: String?
            var alternatives: [String]?
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        let verdict: AnswerVerdict
        switch raw.verdict.lowercased() {
        case "correct": verdict = .correct
        case "almost": verdict = .almost
        default: verdict = .wrong
        }
        let alternatives = (raw.alternatives ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Judgement(verdict: verdict, better: raw.better ?? "", comment: raw.comment ?? "", alternatives: Array(alternatives.prefix(2)))
    }
}

/// Когда можно показать напоминание: только в своё окно и только если никто не видит экран.
struct ReminderPolicy: Equatable, Sendable {
    /// Минуты от полуночи, после которых можно напомнить: каждый час с 11:00 до 20:00.
    var slots: [Int] = Array(stride(from: 11 * 60, through: 20 * 60, by: 60))
    /// Сколько минут после начала окна напоминание ещё уместно.
    var window = 60
    var goal = 20

    struct Situation: Equatable, Sendable {
        var minutesNow: Int
        var doneToday: Int
        var sentToday: [Int]
        var hasExercises: Bool
        /// Идёт созвон: микрофон или камера заняты каким-то приложением.
        var inCall: Bool
        var sessionRunning: Bool
        var screenLocked: Bool
    }

    /// Окно, для которого нужно напомнить сейчас, или nil.
    func slotToRemind(_ situation: Situation) -> Int? {
        guard situation.hasExercises, situation.doneToday < goal,
              !situation.inCall, !situation.sessionRunning, !situation.screenLocked else { return nil }
        return slots.last { slot in
            situation.minutesNow >= slot && situation.minutesNow < slot + window && !situation.sentToday.contains(slot)
        }
    }
}
