import Foundation
import Network

/// A connection to Bambu's message broker: bytes each way. Network.framework in the app, a
/// stand-in in tests.
public protocol BrokerConnection: Sendable {
    /// Returns once the connection is open.
    func open() async throws
    func send(_ bytes: Data) async throws
    /// The next bytes to arrive. Empty once the broker has closed the connection.
    func receive() async throws -> Data
    func close()
}

/// TLS over TCP, checked against the certificates macOS trusts.
public final class NetworkBroker: BrokerConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "3-DPO Bambu broker")

    public init(host: String, port: UInt16) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tls)
    }

    public func open() async throws {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, any Error>) in
            // The handler is called on `queue`, one state at a time, and goes on being called after
            // the first answer.
            let answer = Once(waiting)
            connection.stateUpdateHandler = { [connection] state in
                switch state {
                case .ready: answer.resume(.success(()))
                case .failed(let error), .waiting(let error):
                    connection.cancel()
                    answer.resume(.failure(error))
                case .cancelled: answer.resume(.failure(CancellationError()))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ bytes: Data) async throws {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, any Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { waiting.resume(throwing: error) } else { waiting.resume() }
            })
        }
    }

    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { waiting in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                if let error { return waiting.resume(throwing: error) }
                waiting.resume(returning: data ?? Data())
            }
        }
    }

    public func close() { connection.cancel() }
}

/// A continuation that is resumed the first time only.
private final class Once: @unchecked Sendable {
    private var waiting: CheckedContinuation<Void, any Error>?
    private let lock = NSLock()

    init(_ waiting: CheckedContinuation<Void, any Error>) { self.waiting = waiting }

    func resume(_ result: Result<Void, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            defer { self.waiting = nil }
            return self.waiting
        }
        waiting?.resume(with: result)
    }
}
