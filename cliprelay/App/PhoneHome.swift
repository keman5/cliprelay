#if os(iOS)
import SwiftUI

private final class HistorySnapshotCover: UIView {
    static func setHidden(_ hidden: Bool, in scene: UIWindowScene) {
        for window in scene.windows where window.windowLevel == .normal && !window.isHidden {
            if let cover = window.subviews.first(where: { $0 is HistorySnapshotCover }) {
                if hidden { cover.removeFromSuperview() }
            } else if !hidden {
                let cover = HistorySnapshotCover(frame: window.bounds)
                cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cover.backgroundColor = .systemBackground
                window.addSubview(cover)
            }
        }
    }
}

struct Home: View {
    @ObservedObject var model: Model
    @Environment(\.scenePhase) private var phase
    @AppStorage(ClipRelayPreferences.phoneHistoryLock, store: ClipRelayPreferences.defaults) private var locked: Bool
    @State private var unlocked = false
    @State private var authenticating = false
    @State private var lockGeneration = 0
    @State private var tab = 0
    @AppStorage(ClipRelayPreferences.languageKey, store: ClipRelayPreferences.defaults)
    private var language = ClipRelayPreferences.systemLanguage
    @AppStorage(ClipRelayPreferences.themeKey, store: ClipRelayPreferences.defaults)
    private var theme = ClipRelayPreferences.Theme.system
    @AppStorage("setupGuide.dismissed") private var guideDismissed = false
    @State private var showingGuide = false
    @AppStorage(ClipRelayPreferences.keyboardCapturesClipboard, store: ClipRelayPreferences.defaults)
    private var keyboardCapture: Bool
    @AppStorage(ClipRelayPreferences.keyboardSendsClipboard, store: ClipRelayPreferences.defaults)
    private var keyboardSend: Bool
    @AppStorage(Cloud.addressKey, store: ClipRelayPreferences.defaults) private var address = Cloud.defaultAddress
    @AppStorage(Cloud.enabledKey, store: ClipRelayPreferences.defaults) private var enabled = false
    @State private var credential = ""
    @AppStorage("phone.lastUpdateCheck") private var lastCheck = 0.0

    var body: some View {
        Group {
            if locked && !unlocked {
                ContentUnavailableView {
                    Label("Clipboard history locked", systemImage: "lock.shield")
                } actions: {
                    Button("Unlock history") {
                        Task { @MainActor in
                            authenticating = true
                            defer { authenticating = false }
                            do {
                                let generation = lockGeneration
                                let allowed = try await MacHistoryAuthentication.verify("Unlock history")
                                unlocked = allowed && generation == lockGeneration
                                model.notice = ""
                            } catch { model.notice = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent).disabled(authenticating)
                }
            } else {
                workspace
                    .onAppear { if !guideDismissed { showingGuide = true } }
                    .sheet(isPresented: $showingGuide, onDismiss: {
                        guideDismissed = true
                        if model.phoneToast?.action != nil { model.clearPhoneToast() }
                        model.phoneDidBecomeActive()
                    }) {
                        SetupGuide(model: model, theme: $theme).phoneToasts(model)
                    }
            }
        }
        .phoneToasts(model)
        .phonePairingAlert(model: model, active: !showingGuide && (!locked || unlocked))
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { event in
            if locked, let scene = event.object as? UIWindowScene { HistorySnapshotCover.setHidden(false, in: scene) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { event in
            if let scene = event.object as? UIWindowScene { HistorySnapshotCover.setHidden(true, in: scene) }
        }
        .onAppear {
            openRequestedHistory()
            if model.phoneToast == nil, !model.notice.isEmpty { model.showPhoneToast(model.notice) }
        }
        .onReceive(NotificationCenter.default.publisher(for: OpenClipHistory.request)) { _ in openRequestedHistory() }
        .tint(.indigo)
        .environment(\.locale, ClipRelayPreferences.interfaceLocale(for: language))
        .preferredColorScheme(theme.preferredColorScheme)
        .onChange(of: phase) { _, value in
            if value == .background {
                lockGeneration += 1
                unlocked = false
                model.notice = ""
                model.clearPhoneToast()
                model.phoneDidEnterBackground()
            }
        }
        .onChange(of: locked) { _, _ in unlocked = false; model.clearPhoneToast() }
        .onChange(of: tab) { _, _ in
            model.notice = ""
            model.clearPhoneToast()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification, object: UIPasteboard.general)) { _ in
            guard phase == .active, !locked || unlocked else { return }
            Task { await model.capturePhoneClipboard() }
        }
        // The system paste permission alert may make this scene temporarily inactive.
        .task(id: phase != .background && (!locked || unlocked)) {
            guard phase != .background, !locked || unlocked else { return }
            while !Task.isCancelled {
                await model.capturePhoneClipboard()
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
        }
        .onChange(of: phase, initial: true) {
            guard phase == .active else { return }
            model.phoneDidBecomeActive()
        }
    }

    private func openRequestedHistory() {
        if UserDefaults.standard.bool(forKey: "phone.openHistory") {
            tab = 0
            UserDefaults.standard.removeObject(forKey: "phone.openHistory")
        }
    }

    private var workspace: some View {
        TabView(selection: $tab) {
            NavigationStack { PhoneHistory(model: model) }
                .tabItem { Label("History", systemImage: "list.clipboard") }.tag(0)
            NavigationStack {
                Form {
                    if !model.peers.isEmpty { PhoneConnection(model: model) }
                    PairingSettings(model: model)
                    if model.peers.isEmpty { PhoneConnection(model: model) }
                }
                .navigationTitle("Devices")
                .task { model.startNetworking() }
            }.tabItem { Label("Devices", systemImage: "laptopcomputer.and.iphone") }.tag(1)
            NavigationStack {
                Form {
                    Section {
                        Button { showingGuide = true } label: { Label("Setup guide", systemImage: "keyboard.badge.ellipsis") }
                        settingsLink("Keyboard preferences", "keyboard") { keyboardSettings }
                        settingsLink("Appearance", "circle.lefthalf.filled") { appearanceSettings }
                    }
                    Section {
                        settingsLink("Sync", "arrow.triangle.2.circlepath") { PhonePrivacyStorage(model: model, group: .sync); cloudSettings }
                        settingsLink("Privacy & Security", "lock.shield") { PhonePrivacyStorage(model: model, group: .privacy) }
                        settingsLink("Storage", "externaldrive") {
                            PhonePrivacyStorage(model: model, group: .storage)
                            ArchiveSettings(model: model)
                            DiagnosticsSection(model: model)
                        }
                        settingsLink("About", "info.circle") { aboutSettings }
                    }
                }.navigationTitle("Settings")
            }.tabItem { Label("Settings", systemImage: "gearshape") }.tag(2)
        }
    }
    private func settingsLink<Content: View>(_ title: LocalizedStringKey, _ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationLink {
            Form {
                content()
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .onDisappear { if model.phoneToast?.action != nil { model.clearPhoneToast() } }
        } label: {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(.indigo) }
        }
    }

    private var appearanceSettings: some View {
        Section("Appearance") {
            InterfaceLanguagePicker(language: $language)
            InterfaceThemePicker(theme: $theme)
        }
    }

    private var keyboardSettings: some View {
        Section("Keyboard preferences") {
            KeyboardStartupOptions()
            Toggle("Automatically save copied text and links", isOn:$keyboardCapture)
            Toggle("Send keyboard imports to paired devices", isOn:$keyboardSend)
                .disabled(!keyboardCapture)
            Text("Keyboard imports can contain sensitive text. Sending uses paired devices and the cloud relay if enabled.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var cloudSettings: some View {
        Section {
            Toggle("启用在线中心网关", isOn: $enabled)
            TextField("网关地址 (HTTPS)", text: $address)
                .modifier(SettingsInputFocus())
            SecureField("中枢凭证", text: $credential)
                .modifier(SettingsInputFocus())
            Button("保存中枢凭证") {
                model.operation { try Cloud.saveCredential(credential, at: address); credential = "" }
                if model.notice.isEmpty { model.notice = ClipRelayPreferences.localized("Saved") }
            }.disabled(credential.isEmpty)
            Button("从剪贴板导入中枢配置") {
                model.operation {
                    guard let raw = UIPasteboard.general.string else { throw RelayFailure.invalid }
                    address = try Cloud.importHubConfiguration(raw)
                    enabled = true
                    credential = ""
                }
                if model.notice.isEmpty { model.notice = ClipRelayPreferences.localized("已导入中枢配置") }
            }
            Button("复制中枢配置") {
                model.operation {
                    let code = try Cloud.exportHubConfiguration(at: address)
                    try systemCopy(.text(code))
                }
                if model.notice.isEmpty { model.notice = ClipRelayPreferences.localized("已复制中枢配置") }
            }
            Button("测试连接") {
                Task {
                    do {
                        guard let identity = model.transfer?.me else { throw RelayFailure.storage }
                        let cloud = try Cloud.saved(at: address)
                        let status = try await cloud.gatewayStatus()
                        if status == nil { _ = try await cloud.list(identity, nil) }
                        if let status {
                            model.notice = String(localized: "网关连接正常 · 保留 \(status.retentionDays) 天")
                        } else {
                            model.notice = ClipRelayPreferences.localized("Relay connected")
                        }
                    } catch { model.notice = error.localizedDescription }
                }
            }
            Button("移除中枢凭证", role: .destructive) {
                model.confirmOnPhone(ClipRelayPreferences.localized("Remove relay credential?"),
                                     button: "Remove relay credential", destructive: true) {
                    model.operation { try Cloud.removeCredential(); enabled = false; credential = "" }
                }
            }
        } header: { Text("在线中心网关") } footer: {
            Text("局域网不可达时由中枢加密存储与转发，内容端到端加密。")
        }
    }

    private var aboutSettings: some View {
            Section("About") {
                LabeledContent("版本", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " (" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") + ")")
                Button("检查更新") {
                    Task { do { model.notice = try await ReleaseCheck.message(); lastCheck = Date.now.timeIntervalSince1970 }
                           catch { model.notice = error.localizedDescription } }
                }
                if lastCheck > 0 { LabeledContent("上次检查更新", value: Date(timeIntervalSince1970: lastCheck).formatted()) }
                Link("项目主页", destination: URL(string: "https://github.com/keman5/cliprelay")!)
            }
    }

}

#endif
