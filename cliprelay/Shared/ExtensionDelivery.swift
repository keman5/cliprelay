#if os(iOS)
import Foundation

enum ExtensionDelivery {
    static func attempt(_ library: Library, ids: Set<String>) async {
        guard !ClipRelayPreferences.paused, !ids.isEmpty, let peers = try? library.devices.peers(), !peers.isEmpty,
              let identity = try? Identity.load(name: "iPhone", createIfMissing: false) else { return }
        let exchange = Exchange(library, identity, transferAllowed: { !ClipRelayPreferences.paused })
        if ClipRelayPreferences.discoveryEnabled { exchange.startBrowsing() }
        let cloud = try? Cloud.configured()
        for peer in peers {
            for id in ids {
                guard !Task.isCancelled else { return }
                // Keep large attachments in the durable queue for the containing app.
                guard (try? library.prepareSharedSend(id, from: identity, to: peer, maxBytes: 1_000_000)) == true else { continue }
                _ = try? await exchange.flush(to: peer, cloud: cloud, only: id)
            }
        }
    }
}
#endif
