#if os(iOS)
import SwiftUI

struct PhoneConnection: View {
    @ObservedObject var model: Model
    @AppStorage(ClipRelayPreferences.clipboardPauseKey, store: ClipRelayPreferences.defaults) private var pauseTimestamp = 0.0
    var body: some View {
        Section("Sync") {
            TimelineView(.periodic(from: .now, by: 2)) { context in
                let pauseUntil = ClipRelayPreferences.activePauseDeadline(Date(timeIntervalSince1970: pauseTimestamp), at: context.date)
                let paused = pauseUntil != nil
                let nearby = model.transfer?.discovery.services ?? []
                VStack(alignment: .leading, spacing: 12) {
                    Label {
                        Text("\(model.peers.filter { nearby.contains($0.service) }.count) nearby devices")
                    } icon: { Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.indigo) }
                    if let route = model.lastTransferRoute {
                        Text("Last transfer: \(ClipRelayPreferences.localized(route))").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let pauseUntil {
                        Text("Paused until \(pauseUntil, format: .dateTime.hour().minute())").font(.footnote)
                    }
                    Divider()
                    HStack {
                        Button("Sync now") {
                            Task { await model.synchronize(.manual) }
                        }
                            .disabled(model.busy || model.peers.isEmpty || paused)
                        Spacer()
                        Button(paused ? "Resume clipboard capture and sync" : "Pause for 15 minutes") {
                            ClipRelayPreferences.setPhoneClipboardPaused(!paused, version: UIPasteboard.general.changeCount)
                        }
                    }.buttonStyle(.borderless)
                }.padding(.vertical, 4)
            }
        }
    }
}

struct PhonePeerInfo: View {
    @ObservedObject var model: Model
    let peer: Peer
    var local = false
    @State private var note = ""
    @State private var testID: String?
    var body: some View {
        LabeledContent("Fingerprint") { Text(peer.fingerprint).font(.caption.monospaced()).textSelection(.enabled) }
        Button("复制指纹") {
            model.operation { try systemCopy(.text(peer.fingerprint)) }
            if model.notice.isEmpty { model.phoneCopyFeedback() }
        }
        if local, let port = model.transfer?.listeningPort { LabeledContent("TCP 端口", value: String(port)) }
        if let date = try? model.library?.devices.pairingDate(peer) { LabeledContent("Paired", value: date.formatted()) }
        TextField("备注", text: $note).onAppear { note = UserDefaults.standard.string(forKey: "device.note." + peer.id) ?? "" }
            .onChange(of: note) { _, value in UserDefaults.standard.set(value, forKey: "device.note." + peer.id) }
        if !local {
            Button {
                Task {
                    let clip = Clip.text("随贴同步测试")
                    testID = clip.id.uuidString
                    var feedback: String?
                    await model.synchronize(.item(clip, to: peer), feedback: { feedback = $0 })
                    if model.deliveryStates(for: clip.id.uuidString)[peer.id] == nil, let feedback { model.notice = feedback }
                }
            } label: { Label("发送测试文字", systemImage: "paperplane") }
            .disabled(model.busy || ClipRelayPreferences.paused)
            if let testID, let state = model.deliveryStates(for: testID)[peer.id] {
                Text(state.testDeliveryTitle).font(.footnote)
            }
        }
    }
}

struct PhonePrivacyStorage: View {
    enum Group { case sync, privacy, storage }
    @ObservedObject var model: Model
    let group: Group
    @AppStorage(ClipRelayPreferences.phoneHistoryLock, store: ClipRelayPreferences.defaults) private var locked: Bool
    @AppStorage(ClipRelayPreferences.phoneMaskSensitive, store: ClipRelayPreferences.defaults) private var sensitive: Bool
    @AppStorage(ClipRelayPreferences.phoneMaskCodes, store: ClipRelayPreferences.defaults) private var codes: Bool
    @AppStorage(ClipRelayPreferences.historyRetentionKey, store: ClipRelayPreferences.defaults) private var retention = 0
    @AppStorage(ClipRelayPreferences.phoneAutoSend, store: ClipRelayPreferences.defaults) private var autoSend: Bool
    @AppStorage(ClipRelayPreferences.phoneCapture, store: ClipRelayPreferences.defaults) private var capture: Bool
    @AppStorage(ClipRelayPreferences.phoneDiscovery, store: ClipRelayPreferences.defaults) private var discovery: Bool
    @AppStorage(ClipRelayPreferences.phoneReconnectSync, store: ClipRelayPreferences.defaults) private var retry: Bool
    @AppStorage(ClipRelayPreferences.phoneSyncSound, store: ClipRelayPreferences.defaults) private var sound: Bool
    @State private var exporting = false
    @State private var file: URL?
    var body: some View {
        switch group {
        case .sync: syncSettings
        case .privacy: privacySettings
        case .storage: storageSettings
        }
    }
    private var syncSettings: some View {
        Section("Sync") {
            Toggle("自动发送新复制的内容", isOn: $autoSend)
            Toggle("断线自动同步", isOn: $retry)
            Toggle("局域网发现", isOn: $discovery).onChange(of: discovery) { _, value in model.transfer?.setLANDiscovery(value) }
            Toggle("同步提示音", isOn: $sound)
        }
    }
    private var privacySettings: some View {
        Section {
            Toggle("Save clipboard while app is open", isOn: Binding(get: { capture }, set: {
                ClipRelayPreferences.setPhoneCapture($0, version: UIPasteboard.general.changeCount)
            }))
            Toggle("在历史列表中打码", isOn: $sensitive)
            Toggle("验证码列表和详情打码", isOn: $codes)
            Toggle("Lock history", isOn: Binding(get: { locked }, set: { value in
                Task { @MainActor in
                    do {
                        guard try await MacHistoryAuthentication.verify("Unlock history", required: true) else { return }
                        locked = value
                    } catch { model.notice = error.localizedDescription }
                }
            }))
        } header: { Text("Privacy & Security") } footer: {
            Text("iOS can ask before pasting. When history lock is on, shared history is hidden in the keyboard.")
        }
    }
    private var storageSettings: some View {
        Section("Storage") {
            Picker("历史保留时长", selection: Binding(get: { retention }, set: { hours in
                if ClipRelayPreferences.shortensHistoryRetention(from: retention, to: hours) {
                    model.confirmOnPhone(ClipRelayPreferences.localized("缩短历史保留时长？"),
                                         button: "应用", destructive: true) {
                        authorize { retention = hours }
                    }
                } else { retention = hours }
            })) {
                historyRetentionOptions
            }
            .accessibilityIdentifier("phone.storage.retention")
            Button("Clear list cache") { model.library?.clearReadCache(); model.notice = ClipRelayPreferences.localized("已清理读取缓存") }
            Button("导出全部历史") {
                guard let library = model.library else { return }
                exporting = true
                Task { @MainActor in
                    defer { exporting = false }
                    do {
                        guard try await MacHistoryAuthentication.verify("Verify to export clipboard history") else { return }
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("cliprelay-history.txt")
                        let mask = sensitive, maskCodes = codes
                        try await Task.detached {
                            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try library.exportText(to: url, sensitive: mask, codes: maskCodes)
                        }.value
                        if !Task.isCancelled { file = url }
                    } catch { model.notice = error.localizedDescription }
                }
            }.disabled(exporting || model.library == nil)
            Button("清空全部历史", role: .destructive) {
                model.confirmOnPhone(ClipRelayPreferences.localized("清空全部历史？"),
                                     button: "Delete", destructive: true) {
                    authorize { try model.library?.clearHistory() }
                }
            }
        }
        .sheet(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } })) {
            if let file { PhoneShare(url: file, removeAfterSharing: true) }
        }
    }
    private func authorize(_ body: @escaping () throws -> Void) {
        Task { @MainActor in
            do {
                guard try await MacHistoryAuthentication.verify("Verify to delete clipboard history") else { return }
                model.operation(body)
            } catch { model.notice = error.localizedDescription }
        }
    }
}
#endif
