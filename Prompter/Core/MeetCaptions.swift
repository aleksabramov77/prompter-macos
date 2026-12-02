import Foundation

/// Блок живых субтитров Google Meet от расширения «Prompter: субтитры Meet». Meet держит по блоку
/// на реплику говорящего и переписывает его текст, пока человек говорит.
struct MeetCaption: Equatable, Sendable {
    var id: String
    var speaker: String
    var text: String
    /// Ваши собственные субтитры: Meet подписывает их «You» или «Вы».
    var isSelf: Bool
}

/// Сообщение расширения. Формат JSON описан в MeetCaptionsExtension/README.md.
enum MeetCaptionMessage: Equatable, Sendable {
    case caption(MeetCaption)
    /// Блок исчез со страницы.
    case captionEnd(id: String)
    /// Пульс раз в 5 секунд, пока открыта вкладка Meet: видно ли на странице субтитры.
    case status(captionsOn: Bool)

    private struct Raw: Decodable {
        var type: String
        var id: String?
        var speaker: String?
        var text: String?
        var isSelf: Bool?
        var captions: Bool?

        enum CodingKeys: String, CodingKey {
            case type, id, speaker, text, captions
            case isSelf = "self"
        }
    }

    static func decode(_ data: Data) -> MeetCaptionMessage? {
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data) else { return nil }
        switch raw.type {
        case "caption":
            guard let id = raw.id, !id.isEmpty, let text = raw.text else { return nil }
            return .caption(MeetCaption(id: id, speaker: raw.speaker ?? "", text: text, isSelf: raw.isSelf ?? false))
        case "captionEnd":
            guard let id = raw.id, !id.isEmpty else { return nil }
            return .captionEnd(id: id)
        case "status":
            return .status(captionsOn: raw.captions ?? false)
        default:
            return nil
        }
    }
}

/// Собирает строки расшифровки из живых субтитров Meet. Пока блок меняется, его текст промежуточный;
/// когда блок затих на `quietInterval` или исчез со страницы, его новые слова становятся финальной строкой.
/// Если человек продолжил в том же блоке, следующей строкой уходят только новые слова.
struct MeetCaptionAssembler {
    enum Output: Equatable, Sendable {
        /// `name` == nil, если Meet не показал имя говорящего.
        case volatile(name: String?, text: String)
        case final(name: String?, text: String)
        case clearVolatile
    }

    var quietInterval: TimeInterval = 1.5

    private struct Block {
        var name: String?
        var words: [String]
        /// Сколько первых слов уже ушло финальными строками.
        var committed: Int
        var updatedAt: Date

        var pendingText: String? {
            guard committed < words.count else { return nil }
            return words[committed...].joined(separator: " ")
        }
    }

    private var blocks: [String: Block] = [:]
    /// Порядок появления блоков: финальные строки уходят в том же порядке.
    private var order: [String] = []

    mutating func receive(_ caption: MeetCaption, at date: Date) -> [Output] {
        guard !caption.isSelf else { return [] }
        let words = caption.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let speaker = caption.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = speaker.isEmpty ? nil : speaker
        if var block = blocks[caption.id] {
            guard block.words != words || block.name != name else { return [] }
            block.words = words
            block.name = name
            // Meet иногда укорачивает текст, переписывая начало.
            block.committed = min(block.committed, words.count)
            block.updatedAt = date
            blocks[caption.id] = block
        } else {
            guard !words.isEmpty else { return [] }
            blocks[caption.id] = Block(name: name, words: words, committed: 0, updatedAt: date)
            order.append(caption.id)
        }
        return [volatileOutput()]
    }

    /// Вызывается по таймеру: закрывает затихшие блоки.
    mutating func tick(now: Date) -> [Output] {
        var outputs: [Output] = []
        for id in order {
            guard let block = blocks[id], now.timeIntervalSince(block.updatedAt) >= quietInterval else { continue }
            if let output = commit(id) { outputs.append(output) }
        }
        forgetStaleBlocks(now: now)
        if !outputs.isEmpty { outputs.append(volatileOutput()) }
        return outputs
    }

    /// Блок исчез со страницы: его хвост уходит финальной строкой сразу.
    mutating func end(id: String) -> [Output] {
        guard blocks[id] != nil else { return [] }
        let committed = commit(id)
        blocks[id] = nil
        order.removeAll { $0 == id }
        guard let committed else { return [] }
        return [committed, volatileOutput()]
    }

    /// Сессия закончилась или сменился источник: всё недосказанное уходит финальными строками.
    mutating func flush() -> [Output] {
        var outputs: [Output] = []
        for id in order {
            if let output = commit(id) { outputs.append(output) }
        }
        reset()
        if !outputs.isEmpty { outputs.append(.clearVolatile) }
        return outputs
    }

    mutating func reset() {
        blocks = [:]
        order = []
    }

    private mutating func commit(_ id: String) -> Output? {
        guard var block = blocks[id], let text = block.pendingText else { return nil }
        block.committed = block.words.count
        blocks[id] = block
        return .final(name: block.name, text: text)
    }

    /// Промежуточный текст: недосказанное из самого свежего блока.
    private func volatileOutput() -> Output {
        let latest = order.compactMap { blocks[$0] }
            .filter { $0.pendingText != nil }
            .max { $0.updatedAt < $1.updatedAt }
        guard let latest, let text = latest.pendingText else { return .clearVolatile }
        return .volatile(name: latest.name, text: text)
    }

    /// Закрытые блоки, затихшие на минуту, Meet к этому времени уже убрал со страницы.
    private mutating func forgetStaleBlocks(now: Date) {
        var stale: [String] = []
        for id in order {
            guard let block = blocks[id] else { continue }
            if block.pendingText == nil, now.timeIntervalSince(block.updatedAt) > 60 {
                stale.append(id)
            }
        }
        guard !stale.isEmpty else { return }
        for id in stale {
            blocks[id] = nil
        }
        order.removeAll { stale.contains($0) }
    }
}

/// Связь с расширением: пульс приходит раз в 5 секунд, субтитры считаются живыми, пока он свежий.
struct MeetCaptionsStatus: Equatable, Sendable {
    var timeout: TimeInterval = 12
    private(set) var lastHeartbeat: Date?
    private(set) var captionsOn = false
    private(set) var lastSpeaker: String?

    mutating func heartbeat(captionsOn: Bool, at date: Date) {
        lastHeartbeat = date
        self.captionsOn = captionsOn
    }

    /// Субтитр тоже признак жизни: блок субтитров на странице есть.
    mutating func caption(from speaker: String, at date: Date) {
        heartbeat(captionsOn: true, at: date)
        let name = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { lastSpeaker = name }
    }

    func isConnected(now: Date) -> Bool {
        guard let lastHeartbeat else { return false }
        return now.timeIntervalSince(lastHeartbeat) < timeout
    }

    func isActive(now: Date) -> Bool {
        captionsOn && isConnected(now: now)
    }
}
