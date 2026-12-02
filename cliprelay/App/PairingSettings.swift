import SwiftUI
import Combine
#if os(iOS)
import UIKit
import VisionKit
#endif

struct PeerAddress: View {
    @ObservedObject var model: Model
    let peer: Peer
    @State private var value = ""
    var body: some View {
        DisclosureGroup("Local address") {
            TextField("192.168.1.2:52000", text: $value)
            Button("Save") {
                #if os(macOS)
                model.macOperation(at: "device.address.\(peer.id)", success: ClipRelayPreferences.localized("Saved"), save)
                #else
                model.operation(save)
                if model.notice.isEmpty { model.notice = ClipRelayPreferences.localized("Saved") }
                #endif
            }
            #if os(macOS)
            .macFeedbackTarget("device.address.\(peer.id)")
            #endif
        }.onAppear { value = (try? model.library?.devices.lanAddress(peer)) ?? "" }
    }

    private func save() throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || Exchange.localEndpoint(trimmed) != nil else { throw RelayFailure.invalid }
        try model.library?.devices.setLANAddress(trimmed, peer: peer)
    }
}

struct PairingSettings: View {
    private struct PendingPairing {
        let card: PairingCard
        let request: PairingRequest
        let code: String
        let address: String?
    }

    private enum Review {
        case invitation(Peer, PairingCard, address: String?)
        case request(Peer, String)

        var peer: Peer {
            switch self {
            case .invitation(let peer, _, _), .request(let peer, _): peer
            }
        }
    }

    @ObservedObject var model: Model
    var guidingMacPairing = false
    var onPaired: ((Peer) -> Void)? = nil
    var separateDeviceList = false
    var showInvitation = false
    var selectedNearbyService: String? = nil
    @Environment(\.openURL) private var openURL
    @AppStorage(ClipRelayPreferences.lanForwarding) private var forwarding: Bool
    @AppStorage(ClipRelayPreferences.publishDirectory) private var publishDirectory: Bool
    @State private var card: PairingCard?
    @State private var waiting: PendingPairing?
    @State private var approvalCode: String?
    @State private var invitationStatus: LocalizedStringKey?
    @State private var pairingStatus: LocalizedStringKey?
    @State private var fetching = false
    @State private var shortCode = ""
    @State private var manualPairingExpanded = false
    @FocusState private var shortCodeFocused: Bool
    @State private var localAddress = ""
    @State private var code = ""
    #if os(macOS)
    @State private var candidate: Review?
    @State private var pendingRemoval: Peer?
    #endif
    @State private var scanning = false
    #if os(macOS)
    @AppStorage(ClipRelayPreferences.macAutoSend) private var sendAutomatically: Bool
    #endif
    @State private var pairedPeer: Peer?
    @State private var now = Date.now
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            #if os(macOS)
            if let pairedPeer {
                Section("验证设备连接") {
                    Text("确认另一台设备也显示已配对，再发送一条固定的测试文字。")
                        .font(.callout).foregroundStyle(.secondary)
                    MacPairingTest(model: model, peer: pairedPeer).id(pairedPeer.id)
                }
            } else if separateDeviceList {
                Section {
                    Text(sendAutomatically
                         ? "自动发送已开启。配对后，新复制的内容会发给所有已配对设备。"
                         : "自动发送已关闭。配对后，可在历史中选择设备手动发送。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            #endif
            #if os(iOS)
            if let pairedPeer, model.peers.contains(pairedPeer), !guidingMacPairing {
                Section("验证设备连接") { PhonePeerInfo(model: model, peer: pairedPeer).id(pairedPeer.id) }
            }
            #endif
            #if os(iOS)
            if !guidingMacPairing && !separateDeviceList && !model.peers.isEmpty { pairedDevices }
            #endif
            if !guidingMacPairing { invitationControls }
            recipientControls
            if !guidingMacPairing {
                #if os(macOS)
                if !separateDeviceList { pairedDevices }
                #endif
                directoryControls
            }
        }
        #if os(macOS)
        .task {
            if showInvitation { makeInvitation() }
            if let selectedNearbyService { await reviewNearby(selectedNearbyService) }
        }
        #endif
        .onDisappear {
            if let card, approvalCode == nil { model.transfer?.offerPairing(nil, replacing: card.challenge) }
        }
        .onReceive(clock) { now = $0 }
        .task(id: waiting?.code) { await completeNearbyPairing() }
        #if os(macOS)
        .alert("Compare fingerprints on both devices", isPresented: Binding(
            get: { candidate != nil },
            set: { if !$0 { candidate = nil } }
        ), presenting: candidate) { review in
            Button("Trust device") { approve(review) }
            Button("Cancel", role: .cancel) {}
        } message: { review in
            Text("在另一台设备上核对以下指纹，再点「信任设备」。\n\(review.peer.name)\n\(review.peer.fingerprint)")
        }
        .alert("Remove paired device?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { peer in
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
            Button("Remove device", role: .destructive) {
                pendingRemoval = nil
                model.macOperation(at: "pairing.remove.\(peer.id)") { try model.library?.unpair(peer) }
            }
        } message: { peer in
            Text(peer.name)
        }
        #else
        .sheet(isPresented: $scanning, onDismiss: reviewScan) {
            Scanner { value in
                code = value
                scanning = false
            }
        }
        #endif
    }

    private var invitationControls: some View {
        Section("This device") {
            if let port = model.transfer?.listeningPort {
                LabeledContent("TCP port", value: String(port))
            }
            if let me = model.transfer?.me.peer {
                #if os(iOS)
                DisclosureGroup(me.name) { PhonePeerInfo(model: model, peer: me, local: true) }
                #else
                Text(me.name)
                fingerprint(me)
                #endif
                Button(card == nil ? "Show pairing code" : "Refresh pairing code", action: makeInvitation)
                    #if os(macOS)
                    .macFeedbackTarget("pairing.invitation")
                    #endif
                if approvalCode == nil, let card, card.expires > now, let value = try? card.code() {
                    #if os(macOS)
                    Text("请在另一台设备打开随贴，选择「输入配对码」并输入这 6 位数字。iPhone 也可扫描下方二维码。")
                        .font(.callout).foregroundStyle(.secondary)
                    #endif
                    if let peer = model.transfer?.pendingPairing() {
                        Text("Pairing request from \(peer.name)")
                        fingerprint(peer)
                        #if os(macOS)
                        Text("请核对与另一台设备上显示的指纹一致，再点「信任设备」。")
                            .font(.caption).foregroundStyle(.secondary)
                        #endif
                        Button("Trust device") { approveRequest(from: peer) }
                    }
                    let seconds = Int(card.expires.timeIntervalSince(now).rounded(.up))
                    Text(verbatim: card.shortCode)
                        .font(.system(.largeTitle, design: .monospaced).bold())
                        .textSelection(.enabled)
                    Text("Expires in \(seconds) s")
                        .font(.caption).foregroundStyle(.secondary)
                    copyButton("Copy pairing code", value: card.shortCode, target: "pairing.copy.short")
                    if showInvitation {
                        QR(content: value).accessibilityLabel(Text("Pairing QR code"))
                        ForEach(card.addresses ?? [], id: \.self) { address in
                            LabeledContent("Local address", value: address)
                                .textSelection(.enabled)
                        }
                    }
                    DisclosureGroup("Pairing details") {
                        if !showInvitation {
                            QR(content: value).accessibilityLabel(Text("Pairing QR code"))
                            ForEach(card.addresses ?? [], id: \.self) { address in
                                LabeledContent("Local address", value: address)
                                    .textSelection(.enabled)
                            }
                        }
                        copyButton("Copy full invitation code", value: value, target: "pairing.copy.invitation")
                    }
                    Button("Cancel invitation") {
                        self.card = nil
                        model.transfer?.offerPairing(nil, replacing: card.challenge)
                        invitationStatus = nil
                    }
                } else if approvalCode == nil, card != nil {
                    Text("Pairing invitation expired").foregroundStyle(.secondary)
                }
                if let invitationStatus { Text(invitationStatus) }
                if let approvalCode, now < (card?.expires ?? .distantPast) {
                    DisclosureGroup("Manual pairing") {
                        codeRow(approvalCode, caption: "Return this approval to the other device")
                    }
                }
            }
        }
    }

    private func makeInvitation() {
        #if os(macOS)
        model.macOperation(at: "pairing.invitation", prepareInvitation)
        #else
        model.operation(prepareInvitation)
        #endif
    }

    private func prepareInvitation() throws {
        guard let transfer = model.transfer else { throw RelayFailure.unavailable }
        let invitation = try transfer.makePairingCard()
        transfer.offerPairing(invitation)
        card = invitation
        approvalCode = nil
        invitationStatus = nil
        #if os(macOS)
        pairedPeer = nil
        #endif
    }

    private var recipientControls: some View {
        Section(guidingMacPairing ? LocalizedStringKey("Pair with your Mac") : LocalizedStringKey("Pair device")) {
            let nearby = model.transfer?.discovery.invitations(macOnly: guidingMacPairing) ?? [:]
            if guidingMacPairing {
                Text("On your Mac, open ClipRelay → Devices → Show pairing code. Keep both devices on the same Wi-Fi.")
            }
            #if os(iOS)
            if waiting == nil {
                if model.transfer?.discovery.isLocalNetworkDenied == true {
                    Text("Allow Local Network in Settings to pair over Wi-Fi.").foregroundStyle(.secondary)
                    Button("Open system settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            #endif
            if waiting == nil {
                #if os(macOS)
                if pairedPeer == nil && !showInvitation {
                    Text("在另一台设备打开随贴并选择「显示配对码」，然后在这里输入 6 位数字。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                #endif
                TextField("6-digit pairing code", text: $shortCode)
                    .focused($shortCodeFocused)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .onChange(of: shortCode) { _, value in
                        shortCode = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    }
                    .onSubmit { startShortPairing() }
                Button("Pair") { startShortPairing() }
                    .disabled(!PairingCard.isShortCode(shortCode) || fetching)
                #if os(iOS)
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Button("Scan pairing QR code") {
                        shortCodeFocused = false
                        code = ""
                        scanning = true
                    }.disabled(fetching)
                }
                #endif
            }
            if !nearby.isEmpty && waiting == nil {
                DisclosureGroup("Nearby devices") {
                    ForEach(nearby.keys.sorted(), id: \.self) { service in
                        Button { Task { await reviewNearby(service) } } label: {
                            Label(nearby[service] ?? service, systemImage: "bonjour")
                        }
                        .disabled(fetching)
                    }
                }
            }
            if let pairingStatus {
                if waiting != nil || fetching { ProgressView { Text(pairingStatus) } }
                else { Text(pairingStatus) }
            }
            DisclosureGroup("Manual pairing", isExpanded: $manualPairingExpanded) {
                if waiting == nil {
                    TextField("Local address (optional)", text: $localAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                } else if let waiting {
                    codeRow(waiting.code, caption: "Enter this request on the inviting device")
                }
                manualPairingControls
            }
            if waiting != nil {
                Button("Cancel pairing", role: .cancel) {
                    self.waiting = nil
                    pairingStatus = nil
                }
            }
        }
    }

    private var pairedDevices: some View {
        Section("Paired devices") {
            let discovered = model.transfer?.discovery.services ?? []
            let direct = (try? model.library?.devices.directPeers()) ?? []
            ForEach(model.peers) { peer in
                let address = try? model.library?.devices.lanAddress(peer)
                #if os(iOS)
                NavigationLink {
                    Form {
                        Section { PhonePeerInfo(model: model, peer: peer) }
                        Section { PeerAddress(model: model, peer: peer) }
                        if direct.contains(peer) {
                            Button("Remove device", role: .destructive) {
                                model.confirmOnPhone(ClipRelayPreferences.localized("Remove paired device?"),
                                                     message: peer.name, button: "Remove device", destructive: true) {
                                    model.operation { try model.library?.unpair(peer) }
                                }
                            }
                        }
                    }.navigationTitle(peer.name).navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(peer.name).font(.headline)
                            Text(discovered.contains(peer.service) ? "Found on local network" : address?.isEmpty == false ? "Local address configured" : "Not found on local network")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(.indigo) }
                }
                #else
                HStack {
                    VStack(alignment: .leading) {
                        Text(peer.name)
                        Group {
                            if discovered.contains(peer.service) { Text("Found on local network") }
                            else if address?.isEmpty == false { Text("Local address configured") }
                            else { Text("Not found on local network") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if direct.contains(peer) {
                        Button(role: .destructive) {
                            pendingRemoval = peer
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Remove device"))
                            #if os(macOS)
                            .macFeedbackTarget("pairing.remove.\(peer.id)")
                            #endif
                    }
                }
                PeerAddress(model: model, peer: peer)
                #endif
            }
        }
    }

    private var manualPairingControls: some View {
        Group {
            TextField("Full pairing code", text: $code)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit { review(code) }
            Button("Review device") { review(code) }.disabled(code.isEmpty || fetching)
        }
    }


    @ViewBuilder private var directoryControls: some View {
        Section {
            #if os(macOS)
            Toggle("Allow this Mac to relay on the local network", isOn: $forwarding)
            #else
            Toggle("Relay while app is open", isOn: $forwarding)
            #endif
            Toggle("Publish paired devices", isOn: $publishDirectory)
        }
        Section {
            let direct = (try? model.library?.devices.directPeers()) ?? []
            let trusted = Set(((try? model.library?.devices.trustedDirectoryDevices()) ?? []).map(\.id))
            if direct.isEmpty {
                Text("No paired devices").foregroundStyle(.secondary)
            }
            ForEach(direct) { peer in
                Toggle(peer.name, isOn: Binding(
                    get: { trusted.contains(peer.id) },
                    set: { enabled in
                        #if os(macOS)
                        guard model.macOperation(at: "pairing.directory.\(peer.id)", {
                            try model.library?.devices.setDirectoryTrust(enabled, for: peer.id)
                        }) else { return }
                        #else
                        model.operation { try model.library?.devices.setDirectoryTrust(enabled, for: peer.id) }
                        guard model.notice.isEmpty else { return }
                        #endif
                        if enabled {
                            Task { try? await model.transfer?.refreshDirectory(from: peer); model.reload() }
                        }
                    }
                ))
                #if os(macOS)
                .macFeedbackTarget("pairing.directory.\(peer.id)")
                #endif
            }
        } header: {
            Text("Trusted devices")
        } footer: {
            Text("Allow selected devices to introduce their paired devices for clipboard sync.")
        }
    }

    private func reviewScan() {
        if !code.isEmpty { review(code) }
    }

    private func startShortPairing() {
        let pin = shortCode
        guard PairingCard.isShortCode(pin), !fetching, waiting == nil else { return }
        shortCodeFocused = false
        let address = localAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty && Exchange.localEndpoint(address) == nil {
            pairingStatus = "Enter a local IP address and port, such as 192.168.1.2:52000."
            return
        }
        if address.isEmpty && !ClipRelayPreferences.discoveryEnabled {
            manualPairingExpanded = true
            pairingStatus = "LAN discovery is off. Enter the local address shown on the other device, or scan its pairing QR code."
            return
        }
        fetching = true
        pairingStatus = "Connecting to the other device…"
        Task {
            defer { fetching = false }
            do {
                guard let transfer = model.transfer else { throw RelayFailure.unavailable }
                let explicitAddress = address.isEmpty ? nil : address
                let invitation = try await transfer.findPairing(pin, address: explicitAddress)
                try reviewInvitation(invitation, at: transfer.me, address: explicitAddress)
            } catch Exchange.PairingLookupError.localNetworkDenied {
                pairingStatus = "Allow Local Network in Settings to pair over Wi-Fi."
            } catch Exchange.PairingLookupError.codeMismatch {
                pairingStatus = "That code does not match an active invitation. Refresh the code on the other device and try again."
            } catch Exchange.PairingLookupError.ambiguous {
                pairingStatus = "More than one device is using this code. Refresh the code on the device you want to pair."
            } catch {
                manualPairingExpanded = true
                pairingStatus = "Could not reach a pairing invitation. Keep it open on the other device. Enter its local address below, or scan its pairing QR code."
            }
        }
    }

    private func reviewNearby(_ service: String) async {
        guard !fetching, waiting == nil else { return }
        fetching = true
        pairingStatus = "Connecting to the other device…"
        defer { fetching = false }
        do {
            guard let transfer = model.transfer else { throw RelayFailure.unavailable }
            review(try await transfer.fetchPairing(service))
        } catch {
            pairingStatus = "Could not open the nearby invitation. Scan its QR code or paste its pairing code."
        }
    }

    private func review(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            guard let me = model.transfer?.me else { throw RelayFailure.unavailable }
            if value.hasPrefix("CLIPOK.") {
                guard let waiting else { throw RelayFailure.invalid }
                try finishPairing(waiting, receipt: value)
            } else if value.hasPrefix("CLIPREQ.") {
                guard let card else { throw RelayFailure.invalid }
                let request = try PairingRequest.parse(value)
                reviewCandidate(.request(try request.verify(at: me, card: card), value))
            } else {
                let invitation = try PairingCard.parse(value)
                try reviewInvitation(invitation, at: me)
            }
        } catch {
            pairingStatus = "Invalid or expired pairing code"
        }
    }

    private func reviewInvitation(_ invitation: PairingCard, at me: Identity, address: String? = nil) throws {
        let peer = try Peer.parse(invitation.device)
        guard peer.id != me.peer.id else { throw RelayFailure.invalid }
        pairingStatus = nil
        reviewCandidate(.invitation(peer, invitation, address: address))
    }

    private func reviewCandidate(_ review: Review) {
        if waiting == nil { pairingStatus = nil }
        #if os(macOS)
        candidate = review
        #else
        model.confirmOnPhone(ClipRelayPreferences.localized("Compare fingerprints on both devices"),
                             message: "\(review.peer.name)\n\(review.peer.fingerprint)", button: "Trust device") {
            approve(review)
        }
        #endif
    }

    private func approve(_ review: Review) {
        switch review {
        case .request(let peer, let value):
            approveRequest(from: peer, code: value)
        case .invitation(_, let invitation, let address):
            do {
                guard let me = model.transfer?.me else { throw RelayFailure.unavailable }
                try invitation.validate()
                let request = try PairingRequest(from: me, card: invitation)
                waiting = try PendingPairing(card: invitation, request: request, code: request.code(), address: address)
                pairingStatus = "Connecting to the other device…"
                code = ""
                shortCode = ""
            } catch {
                pairingStatus = "Invalid or expired pairing code"
            }
        }
    }

    private func approveRequest(from peer: Peer, code requestCode: String? = nil) {
        do {
            guard let transfer = model.transfer else { throw RelayFailure.unavailable }
            approvalCode = try transfer.approvePairing(peer, requestCode: requestCode)
            invitationStatus = "Approved \(peer.name)"
            code = ""
            pairingStatus = nil
            model.reload()
            pairedPeer = peer
            onPaired?(peer)
        } catch {
            invitationStatus = "Could not approve this request. Start a new invitation."
        }
    }

    private func finishPairing(_ waiting: PendingPairing, receipt: String, address: String? = nil) throws {
        guard let transfer = model.transfer else { throw RelayFailure.unavailable }
        let peer = try waiting.request.accept(receipt, at: transfer.me, card: waiting.card)
        try transfer.library.devices.pair(peer, address: address)
        self.waiting = nil
        code = ""
        pairingStatus = "Paired with \(peer.name)"
        model.reload()
        pairedPeer = peer
        onPaired?(peer)
    }

    private func completeNearbyPairing() async {
        guard let pending = waiting, let transfer = model.transfer else { return }
        while !Task.isCancelled && pending.card.expires > .now {
            let reply = try? await transfer.sendPairingRequest(pending.code, card: pending.card, address: pending.address)
            guard !Task.isCancelled, waiting?.code == pending.code else { return }
            if let reply {
                if reply.code == "pending" {
                    #if os(macOS)
                    pairingStatus = "请回到显示配对码的设备，核对指纹并点「信任设备」。"
                    #else
                    pairingStatus = "Waiting for the other device to confirm"
                    #endif
                } else {
                    do {
                        try finishPairing(pending, receipt: reply.code, address: reply.address)
                        return
                    } catch {
                        pairingStatus = "Could not verify or save the pairing. Retrying…"
                    }
                }
            } else {
                pairingStatus = "Could not reach the other device. Check Wi-Fi and Local Network access."
            }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
        }
        guard !Task.isCancelled, waiting?.code == pending.code else { return }
        waiting = nil
        pairingStatus = "Pairing invitation expired"
    }

    private func codeRow(_ value: String, caption: LocalizedStringKey) -> some View {
        Group {
            Text(caption)
            QR(content: value).accessibilityLabel(Text(caption))
            copyButton("Copy full pairing code", value: value, target: "pairing.copy.full")
        }
    }

    private func copyButton(_ title: LocalizedStringKey, value: String, target: String) -> some View {
        Button(title) {
            #if os(macOS)
            model.macCopy(at: target) { try systemCopy(.text(value)) }
            #else
            model.operation { try systemCopy(.text(value)) }
            if model.notice.isEmpty { model.phoneCopyFeedback() }
            #endif
        }
        #if os(macOS)
        .macFeedbackTarget(target)
        #endif
    }

    private func fingerprint(_ peer: Peer) -> some View {
        Text(peer.fingerprint)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
    }
}
