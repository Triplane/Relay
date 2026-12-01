import Foundation
import Network
@testable import Relay

/// A WebSocket server on the loopback interface for connection tests, on Network framework's
/// `NWProtocolWebSocket`: URLProtocol stubs can't stand in for a `URLSessionWebSocketTask`.
///
/// It echoes every text and binary message, and obeys text commands:
/// - `close:<code>:<reason>` sends a close frame and closes;
/// - `send:<count>` sends that many numbered text messages.
/// It records each handshake's headers, picks `subprotocol` when a client offers it, and can
/// refuse handshakes.
nonisolated final class WebSocketTestServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Relay.WebSocketTestServer")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var recordedHandshakes: [[String: String]] = []
    private var receivedMessages: [String] = []

    /// The subprotocol accepted when a client offers it.
    var subprotocol: String?
    /// Refuses every handshake.
    var refusesHandshakes = false
    /// Extra headers on the handshake response, such as `Set-Cookie`.
    var responseHeaders: [(String, String)] = []

    private(set) var port: UInt16 = 0

    var url: String { "ws://127.0.0.1:\(port)" }

    /// The headers of each handshake so far, by lowercased name.
    var handshakes: [[String: String]] { lock.withLock { recordedHandshakes } }

    /// The text messages received so far, commands included.
    var messages: [String] { lock.withLock { receivedMessages } }

    func start() async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = 64 * 1024 * 1024
        options.setClientRequestHandler(queue) { [weak self] subprotocols, headers in
            guard let self else { return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil) }
            var recorded: [String: String] = [:]
            for (name, value) in headers { recorded[name.lowercased()] = value }
            if !subprotocols.isEmpty { recorded["sec-websocket-protocol"] = subprotocols.joined(separator: ", ") }
            let (refuses, wanted, extra) = self.lock.withLock {
                self.recordedHandshakes.append(recorded)
                return (self.refusesHandshakes, self.subprotocol, self.responseHeaders)
            }
            if refuses {
                return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil)
            }
            let offered = subprotocols.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            let chosen = wanted.flatMap { offered.contains($0) ? $0 : nil }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: chosen, additionalHeaders: extra)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true

        let listener = try NWListener(using: parameters)
        let (ready, continuation) = AsyncStream<Result<UInt16, Error>>.makeStream()
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                continuation.yield(.success(listener?.port?.rawValue ?? 0))
            case .failed(let error), .waiting(let error):
                continuation.yield(.failure(error))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        self.listener = listener
        listener.start(queue: queue)
        for await result in ready {
            port = try result.get()
            return
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.lock.withLock { self.connections }.forEach { $0.cancel() }
        }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text:
                let text = String(decoding: content ?? Data(), as: UTF8.self)
                self.lock.withLock { self.receivedMessages.append(text) }
                if !self.obey(text, on: connection) {
                    self.send(content ?? Data(), opcode: .text, on: connection)
                }
            case .binary:
                self.send(content ?? Data(), opcode: .binary, on: connection)
            case .close:
                connection.cancel()
                return
            default:
                break
            }
            self.receive(on: connection)
        }
    }

    /// Carries out a command; false for an ordinary message.
    private func obey(_ text: String, on connection: NWConnection) -> Bool {
        let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "close":
            let code = parts.count > 1 ? UInt16(parts[1]) ?? 1000 : 1000
            let reason = parts.count > 2 ? parts[2] : ""
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = code == 1000 ? .protocolCode(.normalClosure) : .privateCode(code)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            connection.send(content: Data(reason.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return true
        case "send":
            let count = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            for index in 1...max(count, 1) {
                send(Data("message \(index)".utf8), opcode: .text, on: connection)
            }
            return true
        default:
            return false
        }
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
