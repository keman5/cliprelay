import Foundation

enum SyncRequest {
    case manual
    case automatic
    case item(Clip, to: Peer?)

    var isAutomatic: Bool {
        if case .automatic = self { return true }
        return false
    }

    var clip: Clip? {
        if case .item(let clip, _) = self { return clip }
        return nil
    }

    func recipients(in peers: [Peer]) -> [Peer] {
        guard case .item(_, let destination?) = self else { return peers }
        return peers.filter { $0.id == destination.id }
    }
}

extension Exchange.SyncResult {
    func feedback(for request: SyncRequest) -> String? {
        if !failures.isEmpty {
            return ClipRelayPreferences.localized("Pending") + " · " + failures.joined(separator: ", ")
        }
        if received == 0, routes.isEmpty {
            if request.isAutomatic { return nil }
            if !unavailable.isEmpty {
                return ClipRelayPreferences.localized("Device or relay unavailable") + " · " + unavailable.joined(separator: ", ")
            }
        }
        let routeNames = Set(routes).map(\.rawValue).sorted().map(ClipRelayPreferences.localized).joined(separator: ", ")
        return "↑ \(routes.count)  ↓ \(received)  \(routeNames)"
    }
}
