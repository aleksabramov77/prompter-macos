import Foundation
import Network
import os

/// Принимает по WebSocket субтитры Google Meet от расширения Chrome «Prompter: субтитры Meet»
/// (папка MeetCaptionsExtension). Слушает только 127.0.0.1; веб-страницы не пускает, только расширения.
final class MeetCaptionsServer: @unchecked Sendable {
    static let defaultPort: UInt16 = 48723

    /// Колбэки вызываются на очереди сервера. Задайте их до `start()`.
    var onMessage: (@Sendable (MeetCaptionMessage) -> Void)?
    var onReady: (@Sendable (UInt16) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    private let port: UInt16
    private let queue = DispatchQueue(label: "Prompter.MeetCaptions")
    private let log = Logger(subsystem: "com.aleksandrabramov.Prompter", category: "MeetCaptions")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    /// `port: 0` — любой свободный порт (для тестов).
    init(port: UInt16 = MeetCaptionsServer.defaultPort) {
        self.port = port
    }

    func start() {
        queue.async { self.listen() }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values {
                connection.cancel()
            }
            self.connections = [:]
        }
    }

    /// Браузер всегда присылает Origin: у расширения он chrome-extension://…, у веб-страницы — её сайт.
    /// Без Origin подключаются только локальные программы, их пускаем.
    static func isAllowed(origin: String?) -> Bool {
        guard let origin, !origin.isEmpty else { return true }
        return origin.hasPrefix("chrome-extension://")
    }

    private func listen() {
        guard listener == nil else { return }
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 64 * 1024
        webSocket.setClientRequestHandler(queue) { [log] _, headers in
            let origin = headers.first { $0.name.caseInsensitiveCompare("Origin") == .orderedSame }?.value
            guard MeetCaptionsServer.isAllowed(origin: origin) else {
                log.info("Rejected a connection from \(origin ?? "", privacy: .public)")
                return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil, additionalHeaders: nil)
            }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil, additionalHeaders: nil)
        }

        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true

        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            fail("Субтитры Meet недоступны: не открылся порт \(port) (\(error.localizedDescription)).")
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            let bound = listener?.port?.rawValue ?? port
            log.info("Listening on 127.0.0.1:\(bound, privacy: .public)")
            onReady?(bound)
        case .failed(let error):
            listener?.cancel()
            listener = nil
            fail("Субтитры Meet недоступны: порт \(port) занят (\(error.localizedDescription)).")
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.log.info("Extension connected")
            case .failed, .cancelled:
                self?.connections[key] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                self.log.debug("Connection closed: \(error.localizedDescription, privacy: .public)")
                connection.cancel()
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text?:
                if let data, let message = MeetCaptionMessage.decode(data) {
                    self.log.debug("Received \(message.kind, privacy: .public)")
                    self.onMessage?(message)
                }
            case .close?:
                connection.cancel()
                return
            default:
                break
            }
            self.receive(on: connection)
        }
    }

    private func fail(_ problem: String) {
        log.error("\(problem, privacy: .public)")
        onFailure?(problem)
    }
}

private extension MeetCaptionMessage {
    /// Для журнала: тип без текста и имён.
    var kind: String {
        switch self {
        case .caption: "caption"
        case .captionEnd: "captionEnd"
        case .status(let captionsOn): captionsOn ? "status, captions on" : "status, captions off"
        }
    }
}
