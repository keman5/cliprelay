import Foundation

extension Exchange {
    enum LANPullPolicy {
        case beforeDelivery
        case afterDelivery
        case none
    }

    struct SyncResult {
        var routes: [DeliveryRoute] = []
        var received = 0
        var failures: [String] = []
        var unavailable: [String] = []

        mutating func recordFailure(from peer: Peer) {
            if !failures.contains(peer.name) { failures.append(peer.name) }
        }
    }

    func flushNewCopies(_ ids: Set<String>, to recipients: [Peer], cloud: Cloud?) async {
        await withTaskGroup(of: Void.self) { group in
            for peer in recipients {
                group.addTask {
                    do {
                        for id in ids { try await self.flushCopy(id, to: peer, cloud: cloud) }
                    } catch {
                        // Leave the remaining work queued for this peer's next sync.
                    }
                }
            }
        }
    }

    @MainActor
    func synchronize(_ recipients: [Peer], sending clipID: UUID?, cloud: Cloud?, lanPull: LANPullPolicy) async throws -> SyncResult? {
        try Task.checkCancellation()
        guard isTransferAllowed else { return nil }
        var result = SyncResult()
        if clipID == nil, lanPull == .beforeDelivery {
            // Concurrent reads keep an offline peer from delaying the others.
            await withTaskGroup(of: (String, Int?).self) { group in
                for peer in recipients {
                    group.addTask { (peer.name, try? await self.pullLAN(from: peer)) }
                }
                for await (name, count) in group {
                    if let count { result.received += count }
                    else if cloud == nil { result.unavailable.append(name) }
                }
            }
        }

        for peer in recipients {
            try Task.checkCancellation()
            guard isTransferAllowed else { return nil }
            if let clipID {
                do { result.routes += try await flush(to: peer, cloud: cloud, only: clipID.uuidString) }
                catch { result.failures.append(peer.name) }
                continue
            }

            do { try prepareCopies(to: peer) }
            catch { result.failures.append(peer.name) }
            do { result.routes += try await flush(to: peer, cloud: cloud) }
            catch { result.recordFailure(from: peer) }
            do { result.routes += try await flushForwarded(to: peer, cloud: cloud) }
            catch { result.recordFailure(from: peer) }

            try Task.checkCancellation()
            if lanPull == .afterDelivery {
                do { result.received += try await pullLAN(from: peer) }
                catch { if cloud == nil { result.unavailable.append(peer.name) } }
            }
        }

        if clipID == nil {
            try Task.checkCancellation()
            guard isTransferAllowed else { return nil }
            var pullError: Error?
            if let cloud {
                do { result.received += try await pull(cloud) }
                catch { pullError = error }
            }
            for peer in recipients {
                try Task.checkCancellation()
                guard isTransferAllowed else { return nil }
                try? await flushTerminalReceipts(to: peer, cloud: cloud)
            }
            if let pullError { throw pullError }
        }
        try Task.checkCancellation()
        return isTransferAllowed ? result : nil
    }
}
