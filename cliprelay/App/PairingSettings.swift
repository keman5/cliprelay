import SwiftUI
import Combine
#if os(iOS)
import UIKit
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
    @ObservedObject var model: Model
    var guidingMacPairing = false
    var onPaired: ((Peer) -> Void)? = nil
    var separateDeviceList = false
    var autoStart = false
    @Environment(\.openURL) private var openURL
    @AppStorage(ClipRelayPreferences.lanForwarding) private var forwarding: Bool
    @AppStorage(ClipRelayPreferences.publishDirectory) private var publishDirectory: Bool
    #if os(macOS)
    @State private var pendingRemoval: Peer?
    @AppStorage(ClipRelayPreferences.macAutoSend) private var sendAutomatically: Bool
    #endif
    @State private var now = Date.now
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var incoming: [PairingBroadcast] {
        guidingMacPairing ? model.incomingPairings.filter { $0.platform != "ios" } : model.incomingPairings
    }

    var body: some View {
        Group {
            #if os(macOS)
            if let pairedPeer = model.recentlyPairedPeer, model.peers.contains(pairedPeer) {
                Section("验证设备连接") {
                    Label("Paired with \(pairedPeer.name)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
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
            if let pairedPeer = model.recentlyPairedPeer, model.peers.contains(pairedPeer), !guidingMacPairing {
                Section("验证设备连接") { PhonePeerInfo(model: model, peer: pairedPeer).id(pairedPeer.id) }
            }
            if !guidingMacPairing && !separateDeviceList && !model.peers.isEmpty { pairedDevices }
            #endif
            pairingControls
            if !guidingMacPairing {
                #if os(macOS)
                if !separateDeviceList { pairedDevices }
                #endif
                directoryControls
            }
        }
        .task {
            if autoStart && model.outgoingPairing == nil {
                model.startPairingBroadcast()
            }
        }
        .onReceive(clock) { now = $0 }
        .onChange(of: model.recentlyPairedPeer) { _, peer in
            if let peer { onPaired?(peer) }
        }
        #if os(macOS)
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
        #endif
    }

    private var pairingControls: some View {
        Section(guidingMacPairing ? LocalizedStringKey("Pair with your Mac") : LocalizedStringKey("Pair device")) {
            #if os(iOS)
            if model.transfer?.discovery.isLocalNetworkDenied == true {
                Text("Allow Local Network in Settings to pair over Wi-Fi.").foregroundStyle(.secondary)
                Button("Open system settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            #endif
            if let broadcast = model.outgoingPairing, broadcast.expires > now {
                let seconds = Int(broadcast.expires.timeIntervalSince(now).rounded(.up))
                HStack(spacing: 10) {
                    ProgressView()
                        #if os(macOS)
                        .controlSize(.small)
                        #endif
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Broadcasting pairing request…")
                            .fontWeight(.medium)
                        Text("Expires in \(seconds) s")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Open ClipRelay on the other device on the same Wi-Fi and tap Accept.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Cancel pairing", role: .cancel) {
                    model.cancelPairingBroadcast()
                }
                .accessibilityIdentifier("pairing.cancel")
            } else {
                Text(guidingMacPairing
                     ? LocalizedStringKey("Tap the button below while ClipRelay is open on your Mac on the same Wi-Fi, then click Accept on your Mac.")
                     : LocalizedStringKey("Tap the button below to notify nearby ClipRelay devices on the same Wi-Fi. Accept on the other device to pair."))
                    .font(.callout).foregroundStyle(.secondary)
                Button {
                    model.startPairingBroadcast()
                } label: {
                    Label("Pair new device", systemImage: "dot.radiowaves.left.and.right")
                }
                #if os(macOS)
                .buttonStyle(.borderedProminent)
                #endif
                .accessibilityIdentifier("pairing.start")
            }

            if let error = model.pairingError, !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.secondary)
            }

            ForEach(incoming) { request in
                HStack(spacing: 10) {
                    Label(request.name, systemImage: request.platform == "ios" ? "iphone" : "laptopcomputer")
                        .lineLimit(1)
                    Spacer()
                    if model.acceptingPairingID == request.id {
                        ProgressView()
                            #if os(macOS)
                            .controlSize(.small)
                            #endif
                    } else {
                        Button("Decline", role: .cancel) {
                            model.declineIncomingPairing(request)
                        }
                        .buttonStyle(.borderless)
                        Button("Accept") {
                            Task { await model.acceptIncomingPairing(request) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.acceptingPairingID != nil)
                    }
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
                    PhonePairedDeviceDetail(model: model, peer: peer, canRemove: direct.contains(peer))
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(peer.name).font(.headline)
                            Text(discovered.contains(peer.service) ? "Found on local network" : address?.isEmpty == false ? "Local address configured" : "Not found on local network")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "laptopcomputer.and.iphone").foregroundStyle(.indigo) }
                }
                .accessibilityIdentifier("device.detail.\(peer.id)")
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
                            .macFeedbackTarget("pairing.remove.\(peer.id)")
                    }
                }
                PeerAddress(model: model, peer: peer)
                #endif
            }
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
}

#if os(iOS)
private struct PhonePairedDeviceDetail: View {
    @ObservedObject var model: Model
    let peer: Peer
    let canRemove: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section { PhonePeerInfo(model: model, peer: peer) }
            Section { PeerAddress(model: model, peer: peer) }
            if canRemove {
                Button("Remove device", role: .destructive) {
                    model.confirmOnPhone(ClipRelayPreferences.localized("Remove paired device?"),
                                         message: peer.name, button: "Remove device", destructive: true) {
                        model.operation {
                            guard let library = model.library else { throw RelayFailure.unavailable }
                            try library.unpair(peer)
                        }
                        guard model.notice.isEmpty else { return }
                        dismiss()
                        model.showPhoneToast(ClipRelayPreferences.localized("Device removed"))
                    }
                }
            }
        }
        .navigationTitle(peer.name)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { if model.phoneToast?.action != nil { model.clearPhoneToast() } }
    }
}

extension View {
    func phonePairingAlert(model: Model, active: Bool = true) -> some View {
        modifier(PhonePairingAlertModifier(model: model, active: active))
    }
}

private struct PhonePairingAlertModifier: ViewModifier {
    @ObservedObject var model: Model
    let active: Bool

    func body(content: Content) -> some View {
        content.alert(
            "Pairing request",
            isPresented: Binding(
                get: { active && model.activeIncomingPairing != nil },
                set: { if !$0, let request = model.activeIncomingPairing { model.declineIncomingPairing(request) } }
            ),
            presenting: model.activeIncomingPairing
        ) { request in
            Button("Accept") {
                Task { await model.acceptIncomingPairing(request) }
            }
            Button("Decline", role: .cancel) {
                model.declineIncomingPairing(request)
            }
        } message: { request in
            Text("\(request.name) wants to pair with this device to sync your clipboard.")
        }
    }
}
#endif
