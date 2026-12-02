import Foundation
import Network

enum LANFrame {
    private static let pairingFlag: UInt32 = 1 << 31
    private static let maxFrame = Envelope.maxWire + 1024

    static func write(_ data: Data, to connection: NWConnection, pairing: Bool, completion: @escaping (NWError?) -> Void) {
        var header = (UInt32(data.count) | (pairing ? pairingFlag : 0)).bigEndian
        connection.send(content: withUnsafeBytes(of: &header) { Data($0) } + data, completion: .contentProcessed(completion))
    }

    static func read(from connection: NWConnection, completion: @escaping (Data?, Bool) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, error in
            guard error == nil, let header, header.count == 4 else { completion(nil, false); return }
            let frame = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let pairing = frame & pairingFlag != 0
            let size = Int(frame & ~pairingFlag)
            guard size > 0, size <= (pairing ? 4096 : maxFrame) else { completion(nil, pairing); return }
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { body, _, _, error in
                completion(error == nil && body?.count == size ? body : nil, pairing)
            }
        }
    }

    static func exchange(_ data: Data, endpoint: NWEndpoint, pairing: Bool, timeout: TimeInterval,
                         on queue: DispatchQueue) async throws -> Data {
        let request = Request(endpoint: endpoint, queue: queue)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { request.start(data, pairing: pairing, timeout: timeout, continuation: continuation) }
            }
        } onCancel: {
            queue.async { request.finish(.failure(CancellationError())) }
        }
    }

    // The connection callbacks, timer, and cancellation all transition state on the same serial queue.
    private final class Request: @unchecked Sendable {
        private enum State {
            case waitingToStart
            case running(CheckedContinuation<Data, Error>)
            case finished(Result<Data, Error>)
        }

        private let connection: NWConnection
        private let queue: DispatchQueue
        private var state = State.waitingToStart
        private var timer: DispatchWorkItem?

        init(endpoint: NWEndpoint, queue: DispatchQueue) {
            connection = NWConnection(to: endpoint, using: .tcp)
            self.queue = queue
        }

        func start(_ data: Data, pairing: Bool, timeout: TimeInterval, continuation: CheckedContinuation<Data, Error>) {
            dispatchPrecondition(condition: .onQueue(queue))
            if case .finished(let result) = state {
                continuation.resume(with: result)
                return
            }
            state = .running(continuation)
            connection.stateUpdateHandler = { [self] connectionState in
                guard case .running = state else { return }
                switch connectionState {
                case .ready:
                    LANFrame.write(data, to: self.connection, pairing: pairing) { error in
                        guard case .running = self.state else { return }
                        if error != nil {
                            self.finish(.failure(RelayFailure.unavailable))
                            return
                        }
                        LANFrame.read(from: self.connection) { response, responsePairing in
                            if let response, responsePairing == pairing {
                                self.finish(.success(response))
                            } else {
                                self.finish(.failure(RelayFailure.unavailable))
                            }
                        }
                    }
                case .failed, .cancelled:
                    self.finish(.failure(RelayFailure.unavailable))
                default: break
                }
            }
            connection.start(queue: queue)
            let timer = DispatchWorkItem { [weak self] in
                self?.finish(.failure(RelayFailure.unavailable))
            }
            self.timer = timer
            queue.asyncAfter(deadline: .now() + timeout, execute: timer)
        }

        func finish(_ result: Result<Data, Error>) {
            dispatchPrecondition(condition: .onQueue(queue))
            let previous = state
            if case .finished = previous { return }
            state = .finished(result)
            if case .running(let continuation) = previous {
                timer?.cancel()
                timer = nil
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(with: result)
            }
        }
    }
}
