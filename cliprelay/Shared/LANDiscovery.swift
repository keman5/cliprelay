import Foundation
import Network
import dnssd

final class LANDiscovery {
    static let serviceInfoKey = "ClipRelayBonjourService"
    static let serviceType: String = {
        guard let type = Bundle.main.object(forInfoDictionaryKey: serviceInfoKey) as? String,
              type.hasPrefix("_"), type.hasSuffix("._tcp") else {
            preconditionFailure("Missing or invalid Bonjour service type in the app bundle")
        }
        return type
    }()
    static let domain = "local."

    private let ownService: String
    private let queue = DispatchQueue(label: "cc.macseek.cliprelay.discovery")
    private var browser: NWBrowser?
    private var endpoints: [String: Set<NWEndpoint>] = [:]
    private var foregroundTokens: [String: String] = [:]
    private var nearby: [String: String] = [:]
    private var phoneInvitations: Set<String> = []
    private var localNetworkDenied = false

    @MainActor fileprivate var didDiscover: ((Set<String>) -> Void)?

    init(ownService: String) {
        self.ownService = ownService
    }

    deinit { browser?.cancel() }

    var services: Set<String> { queue.sync { Set(endpoints.keys) } }
    var isLocalNetworkDenied: Bool { queue.sync { localNetworkDenied } }

    func invitations(macOnly: Bool = false) -> [String: String] {
        queue.sync { macOnly ? nearby.filter { !phoneInvitations.contains($0.key) } : nearby }
    }

    func routes(for service: String) -> Set<NWEndpoint> {
        queue.sync { endpoints[service] ?? [] }
    }

    func endpoint(for service: String) -> NWEndpoint? {
        routes(for: service).first { endpoint in
            if case .service(_, _, _, nil) = endpoint { return true }
            return false
        }
    }

    static func pairedEndpoint(for service: String) -> NWEndpoint {
        .service(name: service, type: Self.serviceType, domain: Self.domain, interface: nil)
    }

    func stop() {
        queue.sync { stopBrowser() }
    }

    func restart() {
        queue.sync {
            stopBrowser()
            startBrowser()
        }
    }

    func start() {
        queue.sync { startBrowser() }
    }

    private func stopBrowser() {
        browser?.cancel()
        browser = nil
        endpoints.removeAll()
        foregroundTokens.removeAll()
        nearby.removeAll()
        phoneInvitations.removeAll()
        localNetworkDenied = false
    }

    private func startBrowser() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, self.browser === browser else { return }
            switch state {
            case .waiting(.dns(let code)), .failed(.dns(let code)):
                self.localNetworkDenied = code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
            case .ready:
                self.localNetworkDenied = false
            default: break
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, self.browser === browser else { return }
            var next: [String: Set<NWEndpoint>] = [:]
            var nearby: [String: String] = [:]
            var phones: Set<String> = []
            var tokens: [String: String] = [:]
            for result in results {
                guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
                next[name, default: []].insert(.service(name: name, type: type, domain: domain, interface: nil))
                next[name, default: []].insert(result.endpoint)
                guard name != self.ownService, case .bonjour(let txt) = result.metadata else { continue }
                if let token = txt["foreground"], UUID(uuidString: token) != nil {
                    tokens[name] = token
                }
                if let label = txt["pair"], !label.isEmpty {
                    nearby[name] = label
                    if txt["platform"] == "ios" { phones.insert(name) }
                }
            }
            let added = Set(next.keys).subtracting(self.endpoints.keys).subtracting([self.ownService])
            let foregrounded = tokens.compactMap { name, token in
                self.foregroundTokens[name] == token ? nil : name
            }
            self.endpoints = next
            self.foregroundTokens = tokens
            self.nearby = nearby
            self.phoneInvitations = phones
            let online = added.union(foregrounded)
            guard !online.isEmpty else { return }
            DispatchQueue.main.async { [weak self, weak browser] in
                guard let self, let browser,
                      self.queue.sync(execute: { self.browser === browser }) else { return }
                self.didDiscover?(online)
            }
        }
        self.browser = browser
        browser.start(queue: queue)
    }
}

extension Exchange {
    @MainActor
    func observeOnlinePeers(_ receive: @escaping @MainActor ([Peer]) -> Void) {
        discovery.didDiscover = { [weak self] services in
            guard let self, let peers = try? self.library.devices.peers() else { return }
            let online = peers.filter { services.contains($0.service) }
            if !online.isEmpty { receive(online) }
        }
    }
}
