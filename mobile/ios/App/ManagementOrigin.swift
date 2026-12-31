import Foundation
import Network

/// Keep WKWebView's origin alive while the app and tunnel take turns owning the
/// management service. Only the loopback listener survives a handoff, not the
/// backend, its data-directory lock, or connections authenticated to it.
final class ManagementOrigin {
    private let listener: NWListener
    private var connections: [ObjectIdentifier: Pipe] = [:]
    private var destination: NWEndpoint.Port?
    private(set) var url: URL?
    var isConnected: Bool { destination != nil }

    init(onReady: @escaping () -> Void, onFailure: @escaping (Error) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] client in
            guard let self, let port = self.destination, self.connections.count < 64 else {
                client.cancel()
                return
            }
            let id = ObjectIdentifier(client)
            let pipe = Pipe(client, port: port)
            self.connections[id] = pipe
            pipe.start { [weak self] in self?.connections.removeValue(forKey: id) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard let port = self.listener.port else { return }
                self.url = URL(string: "http://127.0.0.1:\(port.rawValue)/")
                onReady()
            case .failed(let error):
                onFailure(error)
            default: break
            }
        }
        listener.start(queue: .main)
    }

    deinit {
        listener.cancel()
        disconnect()
    }

    func disconnect() {
        destination = nil
        for pipe in connections.values { pipe.cancel() }
        connections.removeAll()
    }

    func connect(to endpoint: URL) -> Bool {
        guard endpoint.scheme == "http", endpoint.host == "127.0.0.1",
              let number = endpoint.port, number != url?.port, (1...65535).contains(number),
              let port = NWEndpoint.Port(rawValue: UInt16(number)) else { return false }
        destination = port
        return true
    }

    // Pass HTTP and WebSocket bytes unchanged. Each direction only reads again
    // once the previous write completes, including for large imports and logs.
    private final class Pipe {
        let client: NWConnection
        let server: NWConnection
        private var completed = 0

        init(_ client: NWConnection, port: NWEndpoint.Port) {
            self.client = client
            server = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        }

        func start(onClose: @escaping () -> Void) {
            client.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled:
                    self?.server.cancel()
                    onClose()
                default: break
                }
            }
            server.stateUpdateHandler = { [weak self] state in
                switch state {
                case .waiting, .failed: self?.cancel()
                default: break
                }
            }
            client.start(queue: .main)
            server.start(queue: .main)
            copy(from: client, to: server)
            copy(from: server, to: client)
        }

        func cancel() {
            client.cancel()
            server.cancel()
        }

        private func copy(from source: NWConnection, to target: NWConnection) {
            source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
                guard let self else { return }
                guard error == nil else { return self.cancel() }
                // Forward a FIN in just this direction. The peer may still have
                // a response or a WebSocket close frame to send back.
                target.send(content: data, contentContext: done ? .finalMessage : .defaultMessage,
                            completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    guard error == nil else { return self.cancel() }
                    if done {
                        self.completed += 1
                        if self.completed == 2 { self.cancel() }
                    } else {
                        self.copy(from: source, to: target)
                    }
                })
            }
        }
    }
}
