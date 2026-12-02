import Foundation

/// Запускает Claude Code (`claude -p`) с рабочей подпиской пользователя: задания
/// для тренировки делаются за счёт лимитов подписки, а не API-кредитов.
struct ClaudeCodeRunner: Sendable {
    enum Model: String, Sendable {
        case haiku
        case sonnet
    }

    var timeout: TimeInterval = 240

    static var executable: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func run(_ prompt: String, model: Model) async throws -> String {
        guard let executable = Self.executable else {
            throw PrompterError.message("Не нашёл Claude Code (`claude`). Установите его или проверьте ~/.local/bin/claude.")
        }
        let process = Process()
        process.executableURL = executable
        // Без настроек, хуков, MCP и инструментов: только текст на вход и текст на выход.
        process.arguments = ["-p", "--model", model.rawValue, "--setting-sources", "", "--strict-mcp-config", "--tools", ""]
        var environment = ProcessInfo.processInfo.environment
        // Рабочая учётка — это конфиг по умолчанию (~/.claude), а не личный claude2.
        environment.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        environment["PATH"] = "\(executable.deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        process.currentDirectoryURL = Storage.studyDirectory

        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let timeout = timeout
        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false
            func finish(_ result: Result<String, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }

            // Читаем вывод сразу, иначе большой ответ заполнит буфер трубы и процесс встанет.
            var collected = Data()
            let readQueue = DispatchQueue(label: "claude-code-output")
            output.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                readQueue.sync { collected.append(chunk) }
            }

            process.terminationHandler = { process in
                output.fileHandleForReading.readabilityHandler = nil
                let rest = output.fileHandleForReading.readDataToEndOfFile()
                let text = readQueue.sync { () -> String in
                    collected.append(rest)
                    return String(decoding: collected, as: UTF8.self)
                }
                let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if process.terminationStatus == 0 {
                    finish(.success(text))
                } else {
                    let detail = (errorText.isEmpty ? text : errorText).trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(.failure(PrompterError.message("Claude Code завершился с кодом \(process.terminationStatus): \(detail.prefix(300))")))
                }
            }

            do {
                try process.run()
            } catch {
                finish(.failure(error))
                return
            }
            input.fileHandleForWriting.write(Data(prompt.utf8))
            try? input.fileHandleForWriting.close()

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                process.terminate()
                finish(.failure(PrompterError.message("Claude Code не ответил за \(Int(timeout)) с.")))
            }
        }
    }
}
