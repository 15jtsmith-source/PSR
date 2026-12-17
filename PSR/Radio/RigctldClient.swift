import Foundation
import Network

/// TCP client for Hamlib `rigctld` (default port 4532). Commands are serialized; each waits
/// for its matching `RPRT` block with a timeout. Works over Wi-Fi/LAN or a VPN such as Tailscale.
actor RigctldClient {
    enum ConnectionError: LocalizedError {
        case notConnected, connectFailed(String), closed

        var errorDescription: String? {
            switch self {
            case .notConnected: return "Not connected to rigctld."
            case .connectFailed(let s): return "Could not connect to rigctld: \(s)"
            case .closed: return "rigctld closed the connection."
            }
        }
    }

    private var connection: NWConnection?
    private var parser = RigctlStreamParser()
    private var pending: (name: String, id: UUID, continuation: CheckedContinuation<RigctlResponse, Error>)?
    private var tail: Task<RigctlResponse, Error>?
    private let queue = DispatchQueue(label: "psr.rigctld")
    private var onClose: (@Sendable (String) -> Void)?

    func setCloseHandler(_ handler: @escaping @Sendable (String) -> Void) {
        onClose = handler
    }

    func connect(host: String, port: Int, timeout: TimeInterval = 6) async throws {
        disconnect()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw ConnectionError.connectFailed("Invalid port \(port)")
        }
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        connection = conn
        parser = RigctlStreamParser()

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = ResumeGate()
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if gate.claim() { cont.resume() }
                case .failed(let err):
                    if gate.claim() { cont.resume(throwing: ConnectionError.connectFailed(err.localizedDescription)) }
                    Task { await self?.handleClosed("Connection failed: \(err.localizedDescription)") }
                case .waiting(let err):
                    // e.g. connection refused / no route; give up rather than wait forever.
                    if gate.claim() {
                        cont.resume(throwing: ConnectionError.connectFailed(err.localizedDescription))
                        conn.cancel()
                    }
                case .cancelled:
                    if gate.claim() { cont.resume(throwing: ConnectionError.closed) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if gate.claim() {
                    cont.resume(throwing: ConnectionError.connectFailed("Timed out after \(Int(timeout)) s"))
                    conn.cancel()
                }
            }
        }
        receiveLoop(conn)
    }

    func disconnect() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        if let p = pending {
            pending = nil
            p.continuation.resume(throwing: ConnectionError.closed)
        }
        tail = nil
    }

    var isConnected: Bool { connection != nil }

    /// Sends a command (without the `+\` prefix) and returns its response.
    func send(_ name: String, _ args: [String] = [], timeout: TimeInterval = 3) async throws -> RigctlResponse {
        let previous = tail
        let task = Task { () throws -> RigctlResponse in
            _ = try? await previous?.value
            return try await self.perform(name, args, timeout: timeout)
        }
        tail = task
        return try await task.value
    }

    private func perform(_ name: String, _ args: [String], timeout: TimeInterval) async throws -> RigctlResponse {
        guard let conn = connection else { throw ConnectionError.notConnected }
        let id = UUID()
        let payload = Data(RigctlCommand.line(name, args).utf8)
        return try await withCheckedThrowingContinuation { cont in
            pending = (name, id, cont)
            conn.send(content: payload, completion: .contentProcessed { [weak self] error in
                if let error {
                    Task { await self?.fail(id: id, error: ConnectionError.connectFailed(error.localizedDescription)) }
                }
            })
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
                await self?.fail(id: id, error: AppError.timeout)
            }
        }
    }

    private func fail(id: UUID, error: Error) {
        guard let p = pending, p.id == id else { return }
        pending = nil
        p.continuation.resume(throwing: error)
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task {
                guard let self else { return }
                if let data, !data.isEmpty {
                    await self.ingest(String(decoding: data, as: UTF8.self))
                }
                if isComplete || error != nil {
                    await self.handleClosed(error?.localizedDescription ?? "rigctld closed the connection.")
                } else {
                    await self.continueReceiving(conn)
                }
            }
        }
    }

    private func continueReceiving(_ conn: NWConnection) {
        guard conn === connection else { return }
        receiveLoop(conn)
    }

    private func ingest(_ text: String) {
        for response in parser.feed(text) {
            guard let p = pending else { continue }
            // Drop late replies to commands that already timed out.
            if !response.command.isEmpty && response.command != p.name { continue }
            pending = nil
            p.continuation.resume(returning: response)
        }
    }

    private func handleClosed(_ reason: String) {
        guard connection != nil else { return }
        disconnect()
        onClose?(reason)
    }
}

/// Ensures a continuation is resumed exactly once across concurrent callbacks.
final class ResumeGate: @unchecked Sendable {
    private var claimed = false
    private let lock = NSLock()

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
