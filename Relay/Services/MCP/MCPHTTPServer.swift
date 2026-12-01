import Foundation
import Network

/// A minimal HTTP/1.1 server for the MCP endpoint, bound to the loopback interface only.
///
/// All socket state lives on one serial queue. Requests are handed to the router in a task, so a
/// slow tool call never blocks the queue.
nonisolated final class MCPHTTPServer: @unchecked Sendable {
    enum Event: Sendable {
        case ready(port: UInt16)
        case failed(NWError)
        case cancelled
    }

    static let maxConnections = 16

    private let requestedPort: UInt16
    private let onEvent: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "co.triplane.relay.mcp-server")

    private let lock = NSLock()
    private var currentRouter: MCPHTTPRouter

    // Touched only on `queue`.
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: MCPHTTPConnection] = [:]

    /// - Parameter port: The port to listen on; 0 picks a free one (for tests).
    init(port: UInt16, router: MCPHTTPRouter, onEvent: @escaping @Sendable (Event) -> Void) {
        self.requestedPort = port
        self.currentRouter = router
        self.onEvent = onEvent
    }

    /// The router new requests go to. Replacing it (e.g. with a new token) affects the very next
    /// request, including on connections that are already open.
    var router: MCPHTTPRouter {
        get { lock.withLock { currentRouter } }
        set { lock.withLock { currentRouter = newValue } }
    }

    func start() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: requestedPort) ?? .any
        )
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = listener?.port?.rawValue ?? self.requestedPort
                self.lock.withLock { self.currentRouter.port = port }
                self.onEvent(.ready(port: port))
            case .failed(let error), .waiting(let error):
                self.onEvent(.failed(error))
                listener?.cancel()
            case .cancelled:
                self.onEvent(.cancelled)
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        queue.async {
            self.listener = listener
            listener.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values {
                connection.close()
            }
            self.connections.removeAll()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConnections else {
            connection.cancel()
            return
        }
        let handler = MCPHTTPConnection(
            connection: connection,
            queue: queue,
            router: { [weak self] in self?.router },
            onClose: { [weak self] handler in
                self?.connections[ObjectIdentifier(handler)] = nil
            }
        )
        connections[ObjectIdentifier(handler)] = handler
        handler.start()
    }
}

/// One client connection. Handles one request at a time; pipelined requests wait in the buffer.
nonisolated final class MCPHTTPConnection: @unchecked Sendable {
    static let idleTimeout: DispatchTimeInterval = .seconds(30)

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let router: @Sendable () -> MCPHTTPRouter?
    private let onClose: (MCPHTTPConnection) -> Void

    // Touched only on `queue`.
    private var buffer = Data()
    private var isReceiving = false
    private var isHandlingRequest = false
    private var peerFinishedSending = false
    private var isClosed = false
    private var idleTimer: DispatchWorkItem?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        router: @escaping @Sendable () -> MCPHTTPRouter?,
        onClose: @escaping (MCPHTTPConnection) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.router = router
        self.onClose = onClose
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        resetIdleTimer()
        processBuffer()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        idleTimer?.cancel()
        connection.cancel()
        onClose(self)
    }

    private func receive() {
        guard !isReceiving, !isClosed else { return }
        isReceiving = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            self.isReceiving = false
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.resetIdleTimer()
            }
            if error != nil {
                self.close()
                return
            }
            if isComplete {
                self.peerFinishedSending = true
            }
            self.processBuffer()
        }
    }

    private func processBuffer() {
        guard !isClosed, !isHandlingRequest else { return }

        switch HTTPRequestParser.parse(buffer) {
        case .needMoreData:
            if peerFinishedSending {
                close()
            } else {
                receive()
            }
        case .failure(let status, let reason):
            send(.text(status, reason), keepAlive: false)
        case .request(let request, let consumed):
            buffer = Data(buffer.dropFirst(consumed))
            guard let router = router() else {
                send(.text(503, "The MCP server is stopping."), keepAlive: false)
                return
            }
            isHandlingRequest = true
            let keepAlive = request.keepAlive && !peerFinishedSending
            Task { [weak self] in
                let response = await router.handle(request)
                guard let self else { return }
                self.queue.async {
                    self.send(response, keepAlive: keepAlive)
                }
            }
        }
    }

    private func send(_ response: HTTPResponse, keepAlive: Bool) {
        guard !isClosed else { return }
        let keepOpen = keepAlive && !response.closeConnection
        connection.send(content: response.serialized(keepAlive: keepOpen), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.isHandlingRequest = false
            self.resetIdleTimer()
            if error != nil || !keepOpen {
                self.close()
            } else {
                self.processBuffer()
            }
        })
    }

    private func resetIdleTimer() {
        idleTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, !self.isHandlingRequest else { return }
            self.close()
        }
        idleTimer = timer
        queue.asyncAfter(deadline: .now() + Self.idleTimeout, execute: timer)
    }
}
