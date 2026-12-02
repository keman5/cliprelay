#if os(iOS)
import Foundation

enum ExtensionDelivery {
    static func attempt(_ library: Library, ids: Set<String>) async {
        guard !ClipRelayPreferences.paused, !ids.isEmpty, let peers = try? library.devices.peers(), !peers.isEmpty,
              let identity = try? Identity.load(name: "iPhone", createIfMissing: false) else { return }
        let exchange = Exchange(library, identity, transferAllowed: { !ClipRelayPreferences.paused })
        if ClipRelayPreferences.discoveryEnabled { exchange.discovery.start() }
        let cloud = try? Cloud.configured()
        for peer in peers {
            for id in ids {
                guard !Task.isCancelled else { return }
                try? await exchange.flushCopy(id, to: peer, cloud: cloud, preparingAtMost: 1_000_000)
            }
        }
    }
}
#endif
