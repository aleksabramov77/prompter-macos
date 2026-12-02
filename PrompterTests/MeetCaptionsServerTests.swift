import Foundation
import Network
import Testing
@testable import Prompter

/// Сервер поднимается на свободном порту, поэтому тесты не мешают запущенному Prompter.
struct MeetCaptionsServerTests {
    @Test func originCheckLetsInOnlyExtensionsAndLocalPrograms() {
        #expect(MeetCaptionsServer.isAllowed(origin: "chrome-extension://abcdefghijklmnop"))
        #expect(MeetCaptionsServer.isAllowed(origin: nil))
        #expect(!MeetCaptionsServer.isAllowed(origin: "https://evil.example"))
        #expect(!MeetCaptionsServer.isAllowed(origin: "null"))
    }

    @Test func passesExtensionMessagesOn() async throws {
        let server = MeetCaptionsServer(port: 0)
        let inbox = Inbox()
        server.onMessage = { inbox.add($0) }
        let port = try #require(await start(server))
        defer { server.stop() }

        let client = TestWebSocket(port: port, origin: "chrome-extension://prompter-test")
        #expect(await client.connect())
        client.send(#"{"type":"status","captions":true}"#)
        client.send(#"{"type":"hello"}"#)
        client.send(#"{"type":"caption","id":"c1","speaker":"Kier Klimov","text":"Hello","self":false}"#)

        let received = await inbox.wait(for: 2)
        #expect(received == [
            .status(captionsOn: true),
            .caption(MeetCaption(id: "c1", speaker: "Kier Klimov", text: "Hello", isSelf: false)),
        ])
        client.close()
    }

    @Test func rejectsWebPages() async throws {
        let server = MeetCaptionsServer(port: 0)
        let port = try #require(await start(server))
        defer { server.stop() }

        let page = TestWebSocket(port: port, origin: "https://evil.example")
        #expect(await page.connect() == false)
        page.close()

        // Тот же сервер пускает расширение: значит, страницу отклонила проверка Origin, а не сбой.
        let extensionClient = TestWebSocket(port: port, origin: "chrome-extension://prompter-test")
        #expect(await extensionClient.connect())
        extensionClient.close()
    }

    private func start(_ server: MeetCaptionsServer) async -> UInt16? {
        await withCheckedContinuation { continuation in
            let once = Once()
            server.onReady = { port in
                if once.claim() { continuation.resume(returning: port) }
            }
            server.onFailure = { _ in
                if once.claim() { continuation.resume(returning: nil) }
            }
            server.start()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }
}

/// Защита от повторного resume у continuation: первый вызов выигрывает.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Копит сообщения сервера и отдаёт их, когда пришло нужное число или вышло время.
private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [MeetCaptionMessage] = []
    private var waiter: (count: Int, continuation: CheckedContinuation<[MeetCaptionMessage], Never>)?

    func add(_ message: MeetCaptionMessage) {
        lock.lock()
        defer { lock.unlock() }
        messages.append(message)
        if let waiter, messages.count >= waiter.count {
            self.waiter = nil
            waiter.continuation.resume(returning: messages)
        }
    }

    func wait(for count: Int, timeout: Double = 5) async -> [MeetCaptionMessage] {
        await withCheckedContinuation { continuation in
            lock.lock()
            if messages.count >= count {
                let ready = messages
                lock.unlock()
                continuation.resume(returning: ready)
                return
            }
            waiter = (count, continuation)
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                self.lock.lock()
                defer { self.lock.unlock() }
                if let waiter = self.waiter {
                    self.waiter = nil
                    waiter.continuation.resume(returning: self.messages)
                }
            }
        }
    }
}

/// Клиент WebSocket с заданным Origin: так подключается расширение Chrome или веб-страница.
private final class TestWebSocket: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "PrompterTests.WebSocket")

    init(port: UInt16, origin: String) {
        let options = NWProtocolWebSocket.Options()
        options.setAdditionalHeaders([(name: "Origin", value: origin)])
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        connection = NWConnection(to: .url(URL(string: "ws://127.0.0.1:\(port)/meet")!), using: parameters)
    }

    /// true, если сервер принял рукопожатие.
    func connect(timeout: Double = 5) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: true) }
                case .failed, .cancelled, .waiting:
                    if once.claim() { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.claim() { continuation.resume(returning: false) }
            }
        }
    }

    func send(_ text: String) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    func close() {
        connection.cancel()
    }
}
