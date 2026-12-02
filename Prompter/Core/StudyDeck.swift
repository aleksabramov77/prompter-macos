import Foundation

/// Слово или фраза, которую нужно выучить, и откуда она взялась.
struct StudyTerm: Codable, Equatable, Hashable, Sendable {
    var term: String
    var translation: String
    var example: String
    var source: StudySource

    var key: String { StudyDeck.normalize(term) }
}

enum StudySource: String, Codable, Sendable {
    /// Запинка на созвоне: самые нужные слова.
    case call
    /// Глоссарий во вкладке «Знания».
    case glossary
    /// Словарь из спецификаций проекта.
    case specs

    var title: String {
        switch self {
        case .call: "из созвона"
        case .glossary: "из глоссария"
        case .specs: "из спецификаций"
        }
    }

    var priority: Int {
        switch self {
        case .call: 0
        case .glossary: 1
        case .specs: 2
        }
    }
}

enum ExerciseKind: String, Codable, CaseIterable, Sendable {
    /// Вставить пропущенное слово.
    case cloze
    /// Выбрать правильный вариант.
    case choice
    /// Перевести фразу с русского.
    case translate
    /// Составить своё предложение со словом.
    case compose
    /// Ответить на вопрос о своей работе.
    case answer
    /// Ответить коллеге на реплику из Slack или стендапа.
    case reply
    /// Найти и исправить ошибку в предложении.
    case fix

    var title: String {
        switch self {
        case .cloze: "Вставь слово"
        case .choice: "Выбери вариант"
        case .translate: "Переведи на английский"
        case .compose: "Составь предложение"
        case .answer: "Ответь на вопрос"
        case .reply: "Ответь коллеге"
        case .fix: "Исправь ошибку"
        }
    }

    /// Ответ свободный: его пишет сам пользователь, а проверяет модель по смыслу.
    var isWriting: Bool {
        switch self {
        case .cloze, .choice: false
        case .translate, .compose, .answer, .reply, .fix: true
        }
    }

    /// Ответ свободный, и проверять его должна модель.
    var needsJudge: Bool { isWriting }

    /// Порядок письменных заданий, по кругу.
    static let writingRotation: [ExerciseKind] = [.translate, .reply, .compose, .fix, .answer]
}

struct StudyExercise: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var term: String
    var kind: ExerciseKind
    var prompt: String
    var answer: String
    var options: [String] = []
    var hint: String = ""
    var explanation: String = ""
    var createdAt = Date()

    var termKey: String { StudyDeck.normalize(term) }

    enum CodingKeys: String, CodingKey {
        case id, term, kind, prompt, answer, options, hint, explanation, createdAt
    }

    init(term: String, kind: ExerciseKind, prompt: String, answer: String, options: [String] = [], hint: String = "", explanation: String = "") {
        self.term = term
        self.kind = kind
        self.prompt = prompt
        self.answer = answer
        self.options = options
        self.hint = hint
        self.explanation = explanation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        term = try container.decode(String.self, forKey: .term)
        kind = try container.decode(ExerciseKind.self, forKey: .kind)
        prompt = try container.decode(String.self, forKey: .prompt)
        answer = try container.decodeIfPresent(String.self, forKey: .answer) ?? ""
        options = try container.decodeIfPresent([String].self, forKey: .options) ?? []
        hint = try container.decodeIfPresent(String.self, forKey: .hint) ?? ""
        explanation = try container.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

/// Прогресс по слову: «коробка» интервального повторения и дата следующего показа.
struct TermProgress: Codable, Equatable, Sendable {
    var box = 0
    var due: Date
    var correct = 0
    var wrong = 0
    var lastExerciseID: UUID?
    var lastKind: ExerciseKind?
    /// День первого показа, `yyyy-MM-dd`.
    var startedDay: String?
}

struct StudyDay: Codable, Equatable, Sendable {
    var day: String
    var done = 0
    var correct = 0
    var remindersSent: [Int] = []
}

/// Всё состояние тренажёра в одном файле.
struct StudyState: Codable, Equatable, Sendable {
    var terms: [StudyTerm] = []
    var exercises: [StudyExercise] = []
    var progress: [String: TermProgress] = [:]
    var days: [StudyDay] = []
    var lastGeneratedAt: Date?
    /// Слова, для которых генератор не сделал заданий (слишком простые или не слова): больше не просим.
    var skipped: [String]?
}

enum AnswerVerdict: Equatable, Sendable {
    case correct
    /// Верно с опечаткой.
    case almost
    case wrong
}

/// Интервальное повторение по коробкам Лейтнера и выбор следующего задания.
enum StudyDeck {
    /// Через сколько дней показывать слово из коробки 1, 2, 3…
    static let intervals = [1, 3, 7, 21, 60]
    /// Новых слов в день, чтобы не утонуть. Каждое новое слово даёт два задания в первый день.
    static let newTermsPerDay = 10
    /// Сколько письменных заданий нужно на слово.
    static let writingPerTerm = 3

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .folding(options: [.diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Добавляет новые слова, не трогая прогресс по старым.
    static func merge(_ incoming: [StudyTerm], into state: inout StudyState) {
        var index = Dictionary(uniqueKeysWithValues: state.terms.enumerated().map { ($1.key, $0) })
        for term in incoming where !term.key.isEmpty {
            if let position = index[term.key] {
                var existing = state.terms[position]
                if term.source.priority < existing.source.priority { existing.source = term.source }
                if existing.translation.isEmpty { existing.translation = term.translation }
                if existing.example.isEmpty { existing.example = term.example }
                state.terms[position] = existing
            } else {
                index[term.key] = state.terms.count
                state.terms.append(term)
            }
        }
    }

    /// Слова, для которых письменных заданий меньше `minimum`: их и надо сгенерировать.
    static func termsNeedingExercises(_ state: StudyState, minimum: Int = writingPerTerm, limit: Int = 15) -> [StudyTerm] {
        var counts: [String: Int] = [:]
        for exercise in state.exercises where exercise.kind.isWriting { counts[exercise.termKey, default: 0] += 1 }
        let skipped = Set(state.skipped ?? [])
        return state.terms
            .enumerated()
            .filter { counts[$1.key, default: 0] < minimum && !skipped.contains($1.key) }
            .sorted { lhs, rhs in
                let left = (studied(lhs.element, state) ? 0 : 1, lhs.element.source.priority, lhs.offset)
                let right = (studied(rhs.element, state) ? 0 : 1, rhs.element.source.priority, rhs.offset)
                return left < right
            }
            .prefix(limit)
            .map(\.element)
    }

    private static func studied(_ term: StudyTerm, _ state: StudyState) -> Bool {
        state.progress[term.key] != nil
    }

    /// Следующее задание: сначала просроченные слова, потом новые (не больше лимита в день).
    static func nextExercise(in state: StudyState, now: Date, skipping recent: Set<UUID> = [], calendar: Calendar = .current) -> StudyExercise? {
        let byTerm = Dictionary(grouping: state.exercises, by: \.termKey)
        let skipped = Set(state.skipped ?? [])
        let terms = state.terms.filter { byTerm[$0.key]?.isEmpty == false && !skipped.contains($0.key) }

        let due = terms
            .compactMap { term -> (StudyTerm, TermProgress)? in
                guard let progress = state.progress[term.key], progress.due <= now else { return nil }
                return (term, progress)
            }
            .sorted { $0.1.box != $1.1.box ? $0.1.box < $1.1.box : $0.1.due < $1.1.due }

        for (term, progress) in due {
            if let exercise = pick(from: byTerm[term.key] ?? [], progress: progress, skipping: recent) {
                return exercise
            }
        }

        guard newTermsStarted(in: state, on: now, calendar: calendar) < newTermsPerDay else { return nil }
        let fresh = terms
            .filter { state.progress[$0.key] == nil }
            .sorted { $0.source.priority < $1.source.priority }
        for term in fresh {
            let exercises = (byTerm[term.key] ?? []).sorted { kindOrder($0.kind) < kindOrder($1.kind) }
            if let exercise = exercises.first(where: { !recent.contains($0.id) }) {
                return exercise
            }
        }
        return nil
    }

    /// Новое слово начинаем с узнавания, потом только письмо.
    private static func kindOrder(_ kind: ExerciseKind) -> Int {
        switch kind {
        case .cloze: 0
        case .choice: 1
        case .translate: 2
        case .reply: 3
        case .compose: 4
        case .fix: 5
        case .answer: 6
        }
    }

    /// Слово уже встречалось: даём письменное задание другого вида, чем в прошлый раз, по кругу.
    private static func pick(from exercises: [StudyExercise], progress: TermProgress, skipping recent: Set<UUID>) -> StudyExercise? {
        let candidates = exercises.filter { !recent.contains($0.id) && $0.id != progress.lastExerciseID }
        guard !candidates.isEmpty else {
            return exercises.first { !recent.contains($0.id) }
        }
        let writing = candidates.filter(\.kind.isWriting)
        guard !writing.isEmpty else { return candidates.first }
        let rotation = ExerciseKind.writingRotation
        let answers = progress.correct + progress.wrong
        let start = progress.lastKind.flatMap { rotation.firstIndex(of: $0) }.map { $0 + 1 } ?? answers
        for offset in 0..<rotation.count {
            let kind = rotation[(start + offset) % rotation.count]
            if let exercise = writing.first(where: { $0.kind == kind }) { return exercise }
        }
        return writing.first
    }

    static func newTermsStarted(in state: StudyState, on now: Date, calendar: Calendar = .current) -> Int {
        let today = dayKey(now, calendar: calendar)
        return state.progress.values.filter { $0.startedDay == today }.count
    }

    /// Записывает ответ: верно — коробка выше, ошибка — снова завтра.
    static func record(_ verdict: AnswerVerdict, for exercise: StudyExercise, in state: inout StudyState, now: Date, calendar: Calendar = .current) {
        let isNew = state.progress[exercise.termKey] == nil
        var progress = state.progress[exercise.termKey] ?? TermProgress(due: now, startedDay: dayKey(now, calendar: calendar))
        switch verdict {
        case .correct, .almost:
            progress.correct += 1
        case .wrong:
            progress.wrong += 1
        }
        if isNew, !exercise.kind.isWriting {
            // Слово только узнали: сразу просим написать с ним фразу, на завтра оно уйдёт после этого.
            progress.box = 0
            progress.due = now
        } else {
            progress.box = verdict == .wrong ? 1 : min(progress.box + 1, intervals.count)
            let days = intervals[max(progress.box, 1) - 1]
            progress.due = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) ?? now
        }
        progress.lastExerciseID = exercise.id
        progress.lastKind = exercise.kind
        state.progress[exercise.termKey] = progress

        let today = dayKey(now, calendar: calendar)
        if let index = state.days.firstIndex(where: { $0.day == today }) {
            state.days[index].done += 1
            if verdict != .wrong { state.days[index].correct += 1 }
        } else {
            state.days.append(StudyDay(day: today, done: 1, correct: verdict == .wrong ? 0 : 1))
        }
        state.days = Array(state.days.suffix(120))
    }

    static func today(_ state: StudyState, now: Date, calendar: Calendar = .current) -> StudyDay {
        let key = dayKey(now, calendar: calendar)
        return state.days.first { $0.day == key } ?? StudyDay(day: key)
    }

    /// Сколько дней подряд выполнена норма (сегодняшний день засчитывается, если норма уже есть).
    static func streak(_ state: StudyState, goal: Int, now: Date, calendar: Calendar = .current) -> Int {
        let done = Dictionary(uniqueKeysWithValues: state.days.map { ($0.day, $0.done) })
        var count = 0
        var date = now
        if done[dayKey(date, calendar: calendar), default: 0] < goal {
            date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        }
        while done[dayKey(date, calendar: calendar), default: 0] >= goal {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }

    // MARK: - Проверка без модели

    static func check(_ input: String, against exercise: StudyExercise) -> AnswerVerdict {
        let given = normalize(input)
        guard !given.isEmpty else { return .wrong }
        let accepted = exercise.answer
            .components(separatedBy: "|")
            .map(normalize)
            .filter { !$0.isEmpty }
        if accepted.contains(given) { return .correct }
        let close = accepted.contains { expected in
            expected.count >= 5 && distance(given, expected) <= (expected.count >= 10 ? 2 : 1)
        }
        return close ? .almost : .wrong
    }

    static func distance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
