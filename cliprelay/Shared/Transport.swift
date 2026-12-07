import Foundation
import Network
import CryptoKit
import Darwin

final class Exchange {
    enum Mode { case legacy, hub, client }
    enum PairingLookupError: Error {
        case localNetworkDenied, noInvitation, codeMismatch, ambiguous
    }

    private struct HistoryRequest: Codable {
        let nonce: UUID
        var id: UUID?
    }
    private struct HistoryResponse<Value: Codable>: Codable {
        let nonce: UUID
        let value: Value
    }

    let library: Library
    let me: Identity
    let discovery: LANDiscovery
    private let mode: Mode
    private var listener: NWListener?
    private var advertisement: NetService?
    private let io = DispatchQueue(label:"cc.macseek.cliprelay.transport")
    private var connections = 0
    private var foregroundToken: String?
    private var invitation: PairingCard?
    private var autoApprovePairing = false
    private var pairingRequest: (code: String, request: PairingRequest, peer: Peer, receipt: String?)?
    private var pairingAttempts = 0
    private let forwardingAllowed: () -> Bool
    private let directoryAllowed: () -> Bool
    private let transferAllowed: () -> Bool
    var isTransferAllowed: Bool { transferAllowed() }
    private struct Forward: Codable {
        let id: UUID
        let wire: Data
    }
    enum Event: Equatable {
        case received(route: DeliveryRoute, clipID: String)
        case sent(DeliveryRoute)
        case deliveryChanged
        case paired(Peer)
    }

    @MainActor var onEvent: ((Event) -> Void)?
    @MainActor var listenerChanged: ((NWError?) -> Void)?
    init(_ library: Library, _ me: Identity, mode: Mode = .legacy, forwardingAllowed: @escaping () -> Bool = {
        ClipRelayPreferences.lanForwarding.isEnabled(in: .standard)
    }, directoryAllowed: @escaping () -> Bool = {
        ClipRelayPreferences.publishDirectory.isEnabled(in: .standard)
    }, transferAllowed: @escaping () -> Bool = { true }) {
        self.library = library
        self.me = me
        discovery = LANDiscovery(ownService: me.peer.service)
        self.mode = mode
        self.forwardingAllowed = forwardingAllowed
        self.directoryAllowed = directoryAllowed
        self.transferAllowed = transferAllowed
    }
    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }

    @discardableResult
    func start(port: UInt16 = 0, refreshingDiscovery: Bool = false) throws -> Bool {
        let discoveryEnabled = ClipRelayPreferences.discoveryEnabled
        guard !refreshingDiscovery || discoveryEnabled else { return false }
        let started = try io.sync {
            guard listener == nil else { return false }
            let preferred = UInt16(me.peer.id.prefix(4), radix: 16) ?? 0
            let number = port == 0 ? (49_152 + preferred % 16_383) : port
            let listener = try makeListener(port: NWEndpoint.Port(rawValue: number)!)
            self.listener = listener
            listener.start(queue: io)
            return true
        }
        if discoveryEnabled {
            if started { discovery.start() }
            else if refreshingDiscovery { discovery.restart() }
        }
        return started
    }

    private func makeListener(port: NWEndpoint.Port) throws -> NWListener {
        let listener = try NWListener(using:.tcp,on:port)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                guard let port = listener.port else { return }
                DispatchQueue.main.async {
                    guard self.io.sync(execute: { self.listener === listener }) else { return }
                    self.listenerChanged?(nil)
                    guard ClipRelayPreferences.discoveryEnabled else { return }
                    self.publishLAN(port.rawValue, challenge: self.io.sync { self.invitation?.challenge })
                }
            case .failed(let error):
                listener.cancel()
                DispatchQueue.main.async {
                    let wasCurrent = self.io.sync {
                        guard self.listener === listener else { return false }
                        self.listener = nil
                        return true
                    }
                    guard wasCurrent else { return }
                    self.advertisement?.stop()
                    self.advertisement = nil
                    self.listenerChanged?(error)
                }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self, self.connections < 6 else {c.cancel();return}
            self.connections += 1
            c.stateUpdateHandler = { state in if case .cancelled = state {self.connections -= 1} }
            c.start(queue:self.io)
            self.io.asyncAfter(deadline:.now()+15){c.cancel()}
            LANFrame.read(from: c) { data, pairing in
                guard let data else {c.cancel();return}
                do {
                    let ack = try pairing ? self.receivePairing(data) : self.receiveLAN(data)
                    LANFrame.write(ack, to: c, pairing: pairing) { _ in c.cancel() }
                } catch {c.cancel()}
            }
        }
        return listener
    }

    private func publishLAN(_ port: UInt16, challenge: UUID?) {
        guard advertisement == nil else { return }
        let service = NetService(domain: LANDiscovery.domain, type: LANDiscovery.serviceType + ".", name: me.peer.service, port: Int32(port))
        advertisement = service
        setPairingTXT(challenge)
        service.publish()
    }

    @MainActor func announceForeground() {
        foregroundToken = UUID().uuidString
        setPairingTXT(io.sync { invitation?.challenge })
    }

    func setLANDiscovery(_ enabled: Bool) {
        if enabled {
            discovery.start()
            if let listeningPort { publishLAN(listeningPort, challenge: io.sync { invitation?.challenge }) }
        } else {
            advertisement?.stop()
            advertisement = nil
            discovery.stop()
        }
    }

    deinit { advertisement?.stop(); listener?.cancel() }
    var hasListener: Bool { io.sync { listener != nil } }
    var listeningPort: UInt16? { io.sync { listener?.port?.rawValue } }
    static func localEndpoint(_ text: String) -> NWEndpoint? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let ip = IPv4Address(String(parts[0])), let port = UInt16(parts[1]),
              port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        let octets = Array(ip.rawValue)
        guard octets[0] == 10 || octets[0] == 127 || (octets[0] == 192 && octets[1] == 168) ||
              (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 169 && octets[1] == 254) else { return nil }
        return .hostPort(host: .ipv4(ip), port: nwPort)
    }
    private func endpoint(for peer: Peer) -> NWEndpoint? {
        discovery.endpoint(for: peer.service) ?? (try? library.devices.lanAddress(peer)).flatMap(Self.localEndpoint)
    }

    private func pairedService(for peer: Peer) -> NWEndpoint? {
        guard ClipRelayPreferences.discoveryEnabled, !discovery.isLocalNetworkDenied else { return nil }
        return LANDiscovery.pairedEndpoint(for: peer.service)
    }

    func makePairingCard() throws -> PairingCard {
        var addresses: [String] = []
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        if let port = listeningPort, getifaddrs(&interfaces) == 0, let interfaces {
            defer { freeifaddrs(interfaces) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = interfaces
            while let interface = cursor?.pointee {
                cursor = interface.ifa_next
                guard String(cString: interface.ifa_name).hasPrefix("en"),
                      interface.ifa_flags & UInt32(IFF_UP) != 0,
                      let address = interface.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
                var host = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                                  nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let value = "\(String(cString: host)):\(port)"
                if Self.localEndpoint(value) != nil, !addresses.contains(value) { addresses.append(value) }
            }
        }
        let routed = addresses.filter { !$0.hasPrefix("169.254.") }
        let linkLocal = addresses.filter { $0.hasPrefix("169.254.") }
        return try PairingCard(me.peer, addresses: routed + linkLocal)
    }
    func offerPairing(_ card: PairingCard?, replacing challenge: UUID? = nil, autoApprove: Bool = false) {
        io.sync {
            if let challenge, invitation?.challenge != challenge { return }
            invitation = card
            autoApprovePairing = card != nil && autoApprove
            pairingRequest = nil
            pairingAttempts = 0
            advertisePairing(card?.challenge)
            if let card {
                io.asyncAfter(deadline: .now() + max(0, card.expires.timeIntervalSinceNow)) { [weak self] in
                    guard let self, self.invitation?.challenge == card.challenge else { return }
                    self.invitation = nil
                    self.autoApprovePairing = false
                    self.pairingRequest = nil
                    self.advertisePairing(nil)
                }
            }
        }
    }
    private func advertisePairing(_ challenge: UUID?) {
        DispatchQueue.main.async { [weak self] in self?.setPairingTXT(challenge) }
    }
    private func setPairingTXT(_ challenge: UUID?) {
        var record: [String: Data] = [:]
        if let foregroundToken { record["foreground"] = Data(foregroundToken.utf8) }
        if let challenge {
            record["pair"] = Data(me.peer.name.prefix(50).utf8)
            record["pair_id"] = Data(challenge.uuidString.utf8)
            #if os(iOS)
            record["platform"] = Data("ios".utf8)
            #else
            record["platform"] = Data("mac".utf8)
            #endif
        }
        advertisement?.setTXTRecord(NetService.data(fromTXTRecord: record))
    }
    func pendingPairing() -> Peer? {
        io.sync {
            guard pairingRequest?.receipt == nil else { return nil }
            return pairingRequest?.peer
        }
    }
    @discardableResult
    func approvePairing(_ peer: Peer, requestCode: String? = nil) throws -> String {
        try io.sync {
            if let requestCode { _ = try receivePairing(Data(requestCode.utf8)) }
            guard let invitation, let pending = pairingRequest, pending.peer == peer else {
                throw RelayFailure.invalid
            }
            try invitation.validate()
            if let receipt = pending.receipt { return receipt }
            let receipt = try pending.request.approve(at: me, card: invitation)
            try library.devices.pair(peer)
            pairingRequest?.receipt = receipt
            advertisePairing(nil)
            return receipt
        }
    }
    private func receivePairing(_ data: Data) throws -> Data {
        guard let invitation, let code = String(data: data, encoding: .utf8) else { throw RelayFailure.unavailable }
        try invitation.validate()
        if code == "invite", pairingRequest?.receipt == nil { return Data(try invitation.code().utf8) }
        if let pending = pairingRequest {
            guard pending.code == code else { throw RelayFailure.unavailable }
            return Data((pending.receipt ?? "pending").utf8)
        }
        guard pairingAttempts < 5 else { throw RelayFailure.unavailable }
        pairingAttempts += 1
        let request = try PairingRequest.parse(code)
        let peer = try request.verify(at: me, card: invitation)
        if autoApprovePairing {
            let receipt = try request.approve(at: me, card: invitation)
            try library.devices.pair(peer)
            pairingRequest = (code, request, peer, receipt)
            autoApprovePairing = false
            advertisePairing(nil)
            emit(.paired(peer))
            return Data(receipt.utf8)
        }
        pairingRequest = (code, request, peer, nil)
        return Data("pending".utf8)
    }
    func acceptPairingBroadcast(from service: String) async throws -> Peer {
        let cardCode = try await fetchPairing(service)
        let card = try PairingCard.parse(cardCode)
        let owner = try Peer.parse(card.device)
        guard owner.id != me.peer.id else { throw RelayFailure.invalid }
        let request = try PairingRequest(from: me, card: card)
        let requestCode = try request.code()
        let reply = try await sendPairingRequest(requestCode, card: card)
        guard reply.code != "pending" else { throw RelayFailure.unavailable }
        let peer = try request.accept(reply.code, at: me, card: card)
        try library.devices.pair(peer, address: reply.address)
        return peer
    }
    func fetchPairing(_ service: String) async throws -> String {
        let code = try await pairingMessage("invite", service: service)
        let card = try PairingCard.parse(code)
        guard try Peer.parse(card.device).service == service else { throw RelayFailure.unauthorized }
        return code
    }
    func findPairing(_ pin: String, address: String? = nil) async throws -> PairingCard {
        guard PairingCard.isShortCode(pin) else { throw RelayFailure.invalid }
        if let address {
            guard let endpoint = Self.localEndpoint(address) else { throw RelayFailure.invalid }
            let code = try await pairingMessage("invite", service: "", at: endpoint)
            let card = try PairingCard.parse(code)
            guard card.shortCode == pin else { throw PairingLookupError.codeMismatch }
            return card
        }

        let deadline = ContinuousClock.now + .seconds(5)
        var sawOtherCode = false
        repeat {
            try Task.checkCancellation()
            if discovery.isLocalNetworkDenied { throw PairingLookupError.localNetworkDenied }
            let cards = await nearbyPairingCards()
            let matches = cards.filter { $0.shortCode == pin }
            if matches.count > 1 { throw PairingLookupError.ambiguous }
            if let match = matches.first { return match }
            sawOtherCode = sawOtherCode || !cards.isEmpty
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(400))
        } while ContinuousClock.now < deadline
        if discovery.isLocalNetworkDenied { throw PairingLookupError.localNetworkDenied }
        throw sawOtherCode ? PairingLookupError.codeMismatch : PairingLookupError.noInvitation
    }

    private func nearbyPairingCards() async -> [PairingCard] {
        // Bonjour can deliver the service before the updated invitation TXT record.
        let services = discovery.services.filter { $0 != me.peer.service }
        return await withTaskGroup(of: PairingCard?.self) { group in
            for service in services {
                group.addTask { [self] in
                    guard let code = try? await fetchPairing(service) else { return nil }
                    return try? PairingCard.parse(code)
                }
            }
            var cards: [PairingCard] = []
            for await card in group { if let card { cards.append(card) } }
            return cards
        }
    }

    func pairingMessage(_ code: String, service: String, at address: NWEndpoint? = nil) async throws -> String {
        guard code.utf8.count < 4096 else { throw RelayFailure.invalid }
        let packet = Data(code.utf8)
        if let address {
            return try await sendPairingMessage(packet, to: address)
        }
        let routes = discovery.routes(for: service)
        return try await withThrowingTaskGroup(of: String?.self) { group in
            for route in routes {
                group.addTask { [self] in try? await sendPairingMessage(packet, to: route) }
            }
            for try await response in group {
                if let response { group.cancelAll(); return response }
            }
            throw RelayFailure.unavailable
        }
    }

    private func sendPairingMessage(_ packet: Data, to endpoint: NWEndpoint) async throws -> String {
        try Task.checkCancellation()
        let response = try await LANFrame.exchange(packet, endpoint: endpoint, pairing: true, timeout: 3, on: io)
        guard let value = String(data: response, encoding: .utf8) else { throw RelayFailure.invalid }
        return value
    }
    func sendPairingRequest(_ code: String, card: PairingCard, address explicitAddress: String? = nil) async throws -> (code: String, address: String?) {
        let peer = try Peer.parse(card.device)
        try Task.checkCancellation()
        try card.validate()
        if let explicitAddress, let endpoint = Self.localEndpoint(explicitAddress) {
            let response = try await pairingMessage(code, service: peer.service, at: endpoint)
            return (response, explicitAddress)
        }
        if let response = try? await pairingMessage(code, service: peer.service) { return (response, nil) }
        for address in (card.addresses ?? []).prefix(3) {
            try Task.checkCancellation()
            try card.validate()
            guard let endpoint = Self.localEndpoint(address),
                  let response = try? await pairingMessage(code, service: peer.service, at: endpoint) else { continue }
            return (response, address)
        }
        throw RelayFailure.unavailable
    }
    private func receiveLAN(_ wire: Data) throws -> Data {
        let envelope = try Codec.read(Envelope.self, wire)
        if mode == .hub {
            guard transferAllowed(), wire.count < 4096 else { throw RelayFailure.invalid }
            let (body, peer) = try envelope.open(me, peers: library.devices.directPeers(), purpose: "history-request")
            let request = try Codec.read(HistoryRequest.self, body)
            let response: Data
            if let id = request.id {
                response = try Codec.pack(HistoryResponse(nonce: request.nonce, value: library.hubClip(id)))
            } else {
                response = try Codec.pack(HistoryResponse(nonce: request.nonce, value: library.hubHistory()))
            }
            return try Envelope.seal(response, from: me, to: peer, purpose: "history-response")
        }
        guard mode == .legacy else { throw RelayFailure.unauthorized }
        if wire.count < 4096, directoryAllowed(),
           let (data, requester) = try? envelope.open(me, peers: library.devices.directPeers(), purpose: "directory-request"),
           let nonce = UUID(uuidString: String(decoding: data, as: UTF8.self)) {
            let update = try library.devices.publishedDirectory(nonce, requester: requester.id)
            return try Envelope.seal(Codec.pack(update), from: me, to: requester, purpose: "directory-update")
        }
        guard transferAllowed() else { throw RelayFailure.unavailable }
        let peers = try library.devices.peers()
        if let receipt = try receiveTerminalReceipt(envelope, peers: peers) {
            return try Envelope.seal(Data(receipt.id.uuidString.utf8), from: me, to: receipt.peer, purpose: "terminal-receipt-ack")
        }
        if wire.count < 4096,
           let (receipt, peer) = try? envelope.open(me, peers: peers, purpose: "lan-pull") {
            if !receipt.isEmpty {
                guard let delivered = UUID(uuidString: String(decoding: receipt, as: UTF8.self)) else { throw RelayFailure.invalid }
                try library.deliveries.delivered(delivered.uuidString, peer: peer)
            }
            for id in try library.deliveries.pendingIDs(peer) {
                guard transferAllowed() else { break }
                if let item = try library.deliveries.claimPending(id, to: peer, forPull: true) { return item }
            }
            for id in try library.deliveries.sharedSends(peer) {
                guard transferAllowed() else { break }
                if try library.deliveries.prepareSharedCopy(id, from: me, to: peer),
                   let item = try library.deliveries.claimPending(id, to: peer, forPull: true) { return item }
            }
            return try Envelope.seal(Data(), from: me, to: peer, purpose: "lan-pull-done")
        }
        if wire.count < 4096,
           let (receipt, peer) = try? envelope.open(me, peers: peers, purpose: "lan-pull-ack"),
           let delivered = UUID(uuidString: String(decoding: receipt, as: UTF8.self)) {
            try library.deliveries.delivered(delivered.uuidString, peer: peer)
            return try Envelope.seal(receipt, from: me, to: peer, purpose: "lan-pull-done")
        }
        if wire.count <= Envelope.maxWire, let (data, peer) = try? envelope.open(me, peers: peers) {
            let clip = try save(data, from: peer)
            return try Envelope.seal(Data(clip.id.uuidString.utf8), from: me, to: peer, purpose: "ack")
        }
        if let (data, hub) = try? envelope.open(me, peers: peers, purpose: "relay-delivery") {
            let forward = try Codec.read(Forward.self, data)
            guard forward.wire.count <= Envelope.maxWire else { throw RelayFailure.tooLarge }
            let inner = try Codec.read(Envelope.self, forward.wire)
            if try receiveTerminalReceipt(inner, peers: peers, expectedID: forward.id) == nil {
                let (body, origin) = try inner.open(me, peers: peers)
                let clip = try Codec.read(Clip.self, body)
                guard clip.id == forward.id else { throw RelayFailure.invalid }
                try saveRelayed(clip, wire: forward.wire, from: origin, route: .relay)
            }
            return try Envelope.seal(Data(forward.id.uuidString.utf8), from: me, to: hub, purpose: "relay-delivery-ack")
        }
        guard forwardingAllowed() else { throw RelayFailure.unauthorized }
        let (data, sender) = try envelope.open(me, peers: peers, purpose: "forward")
        let forward = try Codec.read(Forward.self, data)
        guard forward.wire.count <= Envelope.maxWire else { throw RelayFailure.tooLarge }
        let inner = try Codec.read(Envelope.self, forward.wire)
        guard inner.sender == sender.id, inner.recipient != me.peer.id else { throw RelayFailure.unauthorized }
        try library.deliveries.stageForward(forward.id.uuidString, origin: sender.id, peer: inner.recipient, wire: forward.wire)
        emit(.deliveryChanged)
        return try Envelope.seal(Data(forward.id.uuidString.utf8), from: me, to: sender, purpose: "forward-ack")
    }
    func refreshDirectory() async throws {
        let devices = try library.devices.trustedDirectoryDevices()
        await withTaskGroup(of: Void.self) { group in
            for device in devices {
                group.addTask { try? await self.refreshDirectory(from: device) }
            }
        }
    }

    func refreshDirectory(from owner: Peer, at address: NWEndpoint? = nil) async throws {
        guard let endpoint = address ?? endpoint(for: owner) else { return }
        let nonce = UUID()
        let request = try Envelope.seal(Data(nonce.uuidString.utf8), from: me, to: owner, purpose: "directory-request")
        let wire = try await LANFrame.exchange(request, endpoint: endpoint, pairing: false, timeout: 2, on: io)
        guard wire.count <= 16_384 else { throw RelayFailure.tooLarge }
        let (data, _) = try Codec.read(Envelope.self, wire).open(me, peers: [owner], purpose: "directory-update")
        let update = try Codec.read(MemberDirectory.self, data)
        guard update.nonce == nonce else { throw RelayFailure.unauthorized }
        try library.devices.applyDirectory(update, from: owner, selfID: me.peer.id)
    }
    func accept(_ wire:Data)throws -> (Clip,Peer) {
        guard wire.count<=Envelope.maxWire else {throw RelayFailure.tooLarge}
        let envelope=try Codec.read(Envelope.self,wire)
        let (data,peer)=try envelope.open(me,peers:library.devices.peers())
        return (try save(data, from: peer), peer)
    }
    private func save(_ data: Data, from peer: Peer) throws -> Clip {
        let clip=try Codec.read(Clip.self,data)
        try library.receive(clip, source: peer.name)
        emit(.received(route: .lan, clipID: clip.id.uuidString))
        return clip
    }
    private func saveRelayed(_ clip: Clip, wire: Data, from peer: Peer, route: DeliveryRoute) throws {
        var terminalReceipt: Library.PendingReceipt?
        if clip.relayReceiptRequested == true {
            let receipt = TerminalReceipt(id: UUID(), clip: clip.id, digest: Codec.hash(wire))
            let reply = try Envelope.seal(Codec.pack(receipt), from: me, to: peer, purpose: TerminalReceipt.purpose)
            terminalReceipt = (receipt, peer, reply)
        }
        try library.receive(clip, source: peer.name, receipt: terminalReceipt)
        emit(.received(route: route, clipID: clip.id.uuidString))
    }
    private func receiveTerminalReceipt(_ envelope: Envelope, peers: [Peer], expectedID: UUID? = nil) throws -> (id: UUID, peer: Peer)? {
        guard envelope.ciphertext.count < 4096,
              let (body, peer) = try? envelope.open(me, peers: peers, purpose: TerminalReceipt.purpose) else { return nil }
        guard let receipt = try? Codec.read(TerminalReceipt.self, body),
              expectedID == nil || receipt.id == expectedID,
              receipt.digest.utf8.count == 64,
              receipt.digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw RelayFailure.invalid
        }
        if try library.deliveries.acceptTerminalReceipt(receipt, from: peer) { emit(.deliveryChanged) }
        return (receipt.id, peer)
    }
    func sendLAN(_ wire:Data,id:String,to peer:Peer,at address:NWEndpoint?=nil,purpose:String="ack") async throws {
        guard transferAllowed() else { throw RelayFailure.unavailable }
        let known = address ?? endpoint(for: peer)
        #if os(iOS)
        // The peer's Bonjour name is known from pairing before the browser reports it.
        let endpoint = known ?? pairedService(for: peer)
        #else
        let endpoint = known
        #endif
        guard let endpoint else { throw RelayFailure.unavailable }
        let ack = try await LANFrame.exchange(wire, endpoint: endpoint, pairing: false, timeout: purpose == "ack" && wire.count < 65_536 ? 2 : 8, on: io)
        let (receipt,_) = try Codec.read(Envelope.self,ack).open(me,peers:[peer],purpose:purpose)
        guard receipt == Data(id.utf8) else {throw RelayFailure.invalid}
    }
    func pullLAN(from peer: Peer) async throws -> Int {
        guard try library.devices.peers().contains(peer) else { throw RelayFailure.unauthorized }
        let discoveredEndpoint = endpoint(for: peer)
        guard let endpoint = discoveredEndpoint ?? pairedService(for: peer) else { throw RelayFailure.unavailable }
        var receipt = Data()
        for count in 0..<30 {
            try Task.checkCancellation()
            guard transferAllowed() else { throw RelayFailure.unavailable }
            let request = try Envelope.seal(receipt, from: me, to: peer, purpose: "lan-pull")
            let wire = try await LANFrame.exchange(request, endpoint: endpoint, pairing: false, timeout: count == 0 && discoveredEndpoint == nil ? 3 : 8, on: io)
            let reply = try Codec.read(Envelope.self, wire)
            if let (done, _) = try? reply.open(me, peers: [peer], purpose: "lan-pull-done"), done.isEmpty { return count }
            let (body, sender) = try reply.open(me, peers: [peer])
            let clip = try save(body, from: sender)
            receipt = Data(clip.id.uuidString.utf8)
        }
        try await sendLAN(Envelope.seal(receipt, from: me, to: peer, purpose: "lan-pull-ack"),
                          id: String(decoding: receipt, as: UTF8.self), to: peer, at: endpoint, purpose: "lan-pull-done")
        return 30
    }

    func pullHistory(from hub: Peer, at address: NWEndpoint? = nil) async throws {
        guard try library.devices.isDirectlyPaired(hub.id) else { throw RelayFailure.unauthorized }
        // The first refresh can run before Bonjour publishes its initial results.
        if address == nil, endpoint(for: hub) == nil { try await Task.sleep(for: .seconds(1)) }
        guard let endpoint = address ?? endpoint(for: hub) else { throw RelayFailure.unavailable }

        let history = try await requestHistory([HubHistoryEntry].self, from: hub, at: endpoint)
        let ids = Set(history.map(\.id))
        guard ids.count == history.count else { throw RelayFailure.invalid }
        let cached = try library.existingHistoryIDs()
        for entry in history where !cached.contains(entry.id.uuidString) {
            let clip = try await requestHistory(Clip.self, from: hub, at: endpoint, id: entry.id)
            try library.cacheHubClip(clip, entry: entry, from: hub)
        }
        try library.applyHubHistory(history, from: hub)
    }
    func requestHistory<Value: Codable>(_ type: Value.Type, from hub: Peer, at endpoint: NWEndpoint,
                                    id: UUID? = nil) async throws -> Value {
        guard try library.devices.isDirectlyPaired(hub.id) else { throw RelayFailure.unauthorized }
        try Task.checkCancellation()
        guard transferAllowed() else { throw RelayFailure.unavailable }
        let request = HistoryRequest(nonce: UUID(), id: id)
        let wire = try Envelope.seal(Codec.pack(request), from: me, to: hub, purpose: "history-request")
        let reply = try await LANFrame.exchange(wire, endpoint: endpoint, pairing: false, timeout: id == nil ? 3 : 8, on: io)
        try Task.checkCancellation()
        let (body, _) = try Codec.read(Envelope.self, reply).open(me, peers: [hub], purpose: "history-response")
        let response = try Codec.read(HistoryResponse<Value>.self, body)
        guard response.nonce == request.nonce else { throw RelayFailure.unauthorized }
        return response.value
    }

    func sendRelay(_ wire: Data, id: String, via hub: Peer, at address: NWEndpoint? = nil) async throws {
        guard let uuid = UUID(uuidString: id) else { throw RelayFailure.invalid }
        let packet = try Envelope.seal(Codec.pack(Forward(id: uuid, wire: wire)), from: me, to: hub, purpose: "forward")
        try await sendLAN(packet, id: id, to: hub, at: address, purpose: "forward-ack")
    }
    func queue(_ clip: Clip, to peers: [Peer]) throws {
        try library.queueTargeted(clip, from: me, to: peers)
    }

    func prepareCopies(to peer: Peer) throws {
        for id in try library.deliveries.sharedSends(peer) {
            try Task.checkCancellation()
            guard transferAllowed() else { return }
            _ = try library.deliveries.prepareSharedCopy(id, from: me, to: peer)
        }
    }

    func flushLANBacklog(to peers: [Peer]) async {
        for peer in peers {
            do {
                try prepareCopies(to: peer)
                guard transferAllowed() else { return }
                try await flush(to: peer, cloud: nil)
            } catch {
                // The queue retains work for this peer's next sync.
            }
        }
    }

    func flushCopy(_ id: String, to peer: Peer, cloud: Cloud?, preparingAtMost maxBytes: Int? = nil) async throws {
        try Task.checkCancellation()
        guard transferAllowed() else { return }
        let prepared = try library.deliveries.prepareSharedCopy(id, from: me, to: peer, maxBytes: maxBytes ?? .max)
        // Extensions only send copies they could prepare within their memory budget.
        guard prepared || maxBytes == nil else { return }
        _ = try await flush(to: peer, cloud: cloud, only: id)
    }

    enum DeliveryRoute: String {
        case lan = "LAN"
        case relay = "LAN Relay"
        case cloud = "Cloud"

        var state: DeliveryState { self == .lan ? .received : .relayed }
    }

    private func deliverQueuedWire(_ wire: Data, id: String, to peer: Peer, at address: NWEndpoint?,
                                   cloud: Cloud?, acknowledgement: String) async throws -> DeliveryRoute? {
        try Task.checkCancellation()
        do {
            try await sendLAN(wire, id: id, to: peer, at: address, purpose: acknowledgement)
            return .lan
        } catch {
            try Task.checkCancellation()
            guard transferAllowed() else { return nil }
            if address == nil, try await relay(wire, id: id, destination: peer) { return .relay }
            try Task.checkCancellation()
            guard transferAllowed() else { return nil }
            guard let cloud else { throw error }
            try await cloud.put(wire, peer.box, id)
            return .cloud
        }
    }

    @discardableResult func flush(to peer: Peer, cloud: Cloud?, address: NWEndpoint? = nil, only idFilter: String? = nil) async throws -> [DeliveryRoute] {
        guard try library.devices.peers().contains(peer) else { throw RelayFailure.unauthorized }
        var routes: [DeliveryRoute] = []
        for id in try idFilter.map({ [try library.deliveries.deliveryEvent($0, to: peer)] }) ?? library.deliveries.pendingIDs(peer) {
            guard transferAllowed() else { break }
            guard let wire = try library.deliveries.claimPending(id, to: peer) else { continue }
            defer { library.deliveries.releasePending(id, to: peer) }
            guard let route = try await deliverQueuedWire(wire, id: id, to: peer, at: address, cloud: cloud,
                                                          acknowledgement: "ack") else { break }
            try library.deliveries.delivered(id, peer: peer, state: route.state)
            if let cloud, address == nil {
                try? await cloud.storePut(wire, peer.box, id)
            }
            routes.append(route)
            emit(.sent(route))
        }
        return routes
    }
    private func relay(_ wire: Data, id: String, destination: Peer) async throws -> Bool {
        guard let peers = try? library.devices.peers() else { return false }
        for hub in peers where hub.id != destination.id && endpoint(for: hub) != nil {
            try Task.checkCancellation()
            guard transferAllowed() else { return false }
            do {
                try await sendRelay(wire, id: id, via: hub)
                return true
            } catch {
                try Task.checkCancellation()
            }
        }
        return false
    }
    func flushTerminalReceipts(to peer: Peer, cloud: Cloud?, address: NWEndpoint? = nil) async throws {
        for receipt in try library.deliveries.terminalReceipts(to: peer) {
            guard transferAllowed() else { return }
            guard try await deliverQueuedWire(receipt.wire, id: receipt.id, to: peer, at: address, cloud: cloud,
                                              acknowledgement: "terminal-receipt-ack") != nil else { return }
            try library.deliveries.removeTerminalReceipt(receipt.id, to: peer)
        }
    }
    @discardableResult func flushForwarded(to peer: Peer, cloud: Cloud?, address: NWEndpoint? = nil) async throws -> [DeliveryRoute] {
        guard forwardingAllowed() else { return [] }
        guard try library.devices.peers().contains(peer) else { throw RelayFailure.unauthorized }
        var routes: [DeliveryRoute] = []
        for job in try library.deliveries.forwards(to: peer) {
            try Task.checkCancellation()
            guard transferAllowed() else { break }
            guard let wire = try library.deliveries.forward(job.id, origin: job.origin, to: peer) else { continue }
            let route: DeliveryRoute
            do {
                guard let uuid = UUID(uuidString: job.id) else { throw RelayFailure.invalid }
                let packet = try Envelope.seal(Codec.pack(Forward(id: uuid, wire: wire)), from: me, to: peer, purpose: "relay-delivery")
                try await sendLAN(packet, id: job.id, to: peer, at: address, purpose: "relay-delivery-ack")
                route = .lan
            } catch {
                try Task.checkCancellation()
                guard transferAllowed() else { break }
                guard let cloud else { throw error }
                try await cloud.put(wire, peer.box, job.id)
                route = .cloud
            }
            try library.deliveries.forwarded(job.id, origin: job.origin, to: peer)
            routes.append(route)
            emit(.sent(route))
        }
        return routes
    }
    func pull(_ cloud:Cloud) async throws -> Int {
        var count=0, cursor:String?
        repeat {
            guard transferAllowed() else { return count }
            let page=try await cloud.list(me,cursor)
            for id in page.ids {
                guard transferAllowed() else { return count }
                guard let uuid=UUID(uuidString:id), let wire = try await cloud.read(me,id) else { continue }
                let peers = try library.devices.peers()
                guard let envelope = try? Codec.read(Envelope.self,wire) else { continue }
                do {
                    if try receiveTerminalReceipt(envelope, peers: peers, expectedID: uuid) != nil {
                        try await cloud.remove(me, id)
                        continue
                    }
                } catch RelayFailure.invalid { continue }
                guard let (data, peer) = try? envelope.open(me,peers:peers),
                      let clip = try? Codec.read(Clip.self,data), uuid == clip.id,
                      (try? clip.validate()) != nil else { continue }
                try saveRelayed(clip, wire: wire, from: peer, route: .cloud)
                try await cloud.remove(me,id);count+=1
            }
            cursor=page.cursor
        } while cursor != nil
        count += try await pullStore(cloud)
        return count
    }

    private var seenStoreKey: String { "cliprelay.hub.store.seen." + me.peer.id }

    private func loadSeenStoreIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: seenStoreKey) ?? []
    }

    private func recordSeenStoreID(_ id: String, seen: inout [String], seenSet: inout Set<String>) {
        guard seenSet.insert(id).inserted else { return }
        seen.append(id)
        if seen.count > 1_000 {
            let removed = seen.removeFirst()
            seenSet.remove(removed)
        }
        UserDefaults.standard.set(seen, forKey: seenStoreKey)
    }

    func pullStore(_ cloud: Cloud) async throws -> Int {
        var count = 0
        var cursor: String?
        let peers = try library.devices.peers()
        let existing = (try? library.existingHistoryIDs()) ?? []
        var seen = loadSeenStoreIDs()
        var seenSet = Set(seen)
        repeat {
            guard transferAllowed() else { return count }
            let page = try await cloud.storeList(me, cursor)
            for id in page.ids {
                guard transferAllowed() else { return count }
                guard let uuid = UUID(uuidString: id) else { continue }
                let normalized = uuid.uuidString
                if existing.contains(normalized) || seenSet.contains(normalized) { continue }
                guard let wire = try await cloud.storeRead(me, id) else { continue }
                guard let envelope = try? Codec.read(Envelope.self, wire) else { continue }
                do {
                    if try receiveTerminalReceipt(envelope, peers: peers, expectedID: uuid) != nil {
                        recordSeenStoreID(normalized, seen: &seen, seenSet: &seenSet)
                        continue
                    }
                } catch RelayFailure.invalid { continue }
                guard let (data, peer) = try? envelope.open(me, peers: peers),
                      let clip = try? Codec.read(Clip.self, data), uuid == clip.id,
                      (try? clip.validate()) != nil else { continue }
                try saveRelayed(clip, wire: wire, from: peer, route: .cloud)
                recordSeenStoreID(normalized, seen: &seen, seenSet: &seenSet)
                count += 1
            }
            cursor = page.cursor
        } while cursor != nil
        return count
    }
}
