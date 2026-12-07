import SwiftUI
import UniformTypeIdentifiers
import ImageIO
#if os(macOS)
import AppKit
import Combine
#else
import UIKit
import AudioToolbox
import Network
#endif

@MainActor final class Model: ObservableObject {
    @Published var peers: [Peer] = []
    @Published private(set) var outgoingPairing: PairingCard?
    @Published private(set) var incomingPairings: [PairingBroadcast] = []
    @Published private(set) var acceptingPairingID: String?
    @Published var recentlyPairedPeer: Peer?
    @Published var pairingError: String?
    @Published var notice = "" {
        didSet {
            #if os(iOS)
            if !notice.isEmpty { showPhoneToast(notice) }
            #endif
        }
    }
    var activeIncomingPairing: PairingBroadcast? { incomingPairings.first }
    private var declinedPairingIDs: Set<String> = []
    private var outgoingPairingExpiry: Task<Void, Never>?
    private var syncSchedule = SyncSchedule()
    var busy: Bool { syncSchedule.isRunning }
    @Published private(set) var lastTransferRoute: String?
    private let clipboardSettings: UserDefaults
    private weak var historyLibrary: Library?
    private var historyVersion: (Int64, Int64)?
    #if os(iOS)
    @Published private(set) var phoneToast: PhoneToast?
    private var phoneToastExpiry: Task<Void, Never>?
    @Published private(set) var phoneRevision = 0
    private let phoneClipboard = PhoneClipboard()
    private var phoneWiFi: NWPathMonitor?
    private var phoneHubSyncTask: Task<Void, Never>?
    #endif
    private var exchange: Exchange?
    var transfer: Exchange? {
        get { exchange }
        set {
            exchange?.listenerChanged = nil
            exchange = newValue
            newValue?.listenerChanged = { [weak self] error in self?.updateListenerFeedback(error) }
        }
    }
    var library:Library? {transfer?.library}
    #if os(macOS)
    @Published private(set) var macHistoryRows: [Summary] = []
    @Published private(set) var macFeedback: MacActionFeedback?
    let macClipboardToast = MacClipboardToastState()
    @Published private(set) var macPauseUntil: Date?
    weak var menuController: MacMenuController?
    @Published var shortcutAvailable = false
    @Published var doublePressNeedsPermission = false
    @Published private(set) var listenerIssue: String?
    let macCopyConfirmation = PassthroughSubject<String, Never>()
    private var macFeedbackTask: Task<Void, Never>?
    private let macClipboard = MacClipboard()
    #endif
    init(clipboardSettings: UserDefaults = ClipRelayPreferences.defaults) {
        self.clipboardSettings = clipboardSettings
        lastTransferRoute = clipboardSettings.string(forKey: ClipRelayPreferences.lastTransferRouteKey)
        #if os(macOS)
        macPauseUntil = ClipRelayPreferences.pauseDeadline(in: clipboardSettings)
        #endif
        #if DEBUG
        if QA.active {return}
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--history-ui-qa") {
            do {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                transfer = Exchange(try Library(root), try Identity(secret: Data(repeating: 42, count: 32), name: "iPhone"))
                if ProcessInfo.processInfo.arguments.contains("--fixture-history"), let library {
                    let remote = try Identity(secret: Data(repeating: 43, count: 32), name: "Studio Mac").peer
                    try library.devices.pair(remote)
                    let note = Clip.text("项目会议纪要 · 周三确认交付时间")
                    try library.receive(note, source: "Studio Mac")
                    try library.pin(note.id.uuidString)
                    try library.save(.text("下周购物清单：咖啡豆、燕麦和柑橘。出门前再看一下冰箱里的牛奶，还要记得带上购物袋。提醒自己去熟悉的那家水果店，如果还有熟透的柑橘就带几个回家，放在餐桌上。清单里最后一项的英文是 tangerine。"), source: "Local")
                    try library.receive(.text("https://developer.apple.com/design"), source: "Studio Mac")
                    try library.save(.text("let accent = Color.indigo"), source: "Local")
                }
                if ProcessInfo.processInfo.arguments.contains("--fixture-source-devices"), let library {
                    var known = Clip.text("Known source fixture")
                    known.sourceDevice = SourceDevice.macMini.rawValue
                    var unknown = Clip.text("Unknown source fixture")
                    unknown.sourceDevice = "futureDevice"
                    try library.receive(known, source: "Studio Mac")
                    try library.receive(unknown, source: "Studio Mac")
                    _ = try library.importArchive([(Clip.text("Legacy source fixture"), "Local", false)])
                }
                if ProcessInfo.processInfo.arguments.contains("--pending-notice") { showPhoneToast("Pending · Studio Mac") }
                if ProcessInfo.processInfo.arguments.contains("--received-toast"), let library {
                    let clip = Clip.text("Received clipboard fixture")
                    try library.receive(clip, source: "Studio Mac")
                    showPhoneToast(ClipRelayPreferences.localized("Received"), clipID: clip.id.uuidString)
                }
                reload()
            } catch { notice = error.localizedDescription }
            return
        }
        #endif
        #endif
        do {
            #if os(macOS)
            let name=Host.current().localizedName ?? "Mac"
            #else
            let name=UIDevice.current.name
            #endif
            #if os(macOS)
            macClipboard.track(.general)
            let x = Exchange(try Library(Library.directory()), try Identity.load(name: name), transferAllowed: {
                !ClipRelayPreferences.isClipboardPaused(in: clipboardSettings)
            })
            #else
            let x = Exchange(try Library(Library.directory()), try Identity.load(name: name), transferAllowed: { !ClipRelayPreferences.paused })
            #endif
            transfer = x
            x.onEvent = { [weak self] event in self?.handleTransferEvent(event) }
            reload()
            x.observeOnlinePeers { [weak self, weak x] online in
                guard let self, let x, self.transfer === x else { return }
                #if os(iOS)
                self.retryPhoneSync()
                #else
                guard self.macPauseUntil == nil, self.retriesMacSync else { return }
                Task {
                    await x.flushLANBacklog(to: online)
                    self.reload()
                }
                #endif
            }
            x.observePairingBroadcasts { [weak self, weak x] broadcasts in
                guard let self, let x, self.transfer === x else { return }
                self.updateIncomingPairings(broadcasts)
            }
            #if os(iOS)
            if !peers.isEmpty { startNetworking() }
            #else
            macClipboard.startPolling { [weak self] in
                self?.pollClipboard()
                self?.syncIfDue()
            }
            startNetworking()
            #endif
        } catch {
            #if os(macOS)
            showMacFeedback(error.localizedDescription, at: "workspace.history")
            #else
            notice = error.localizedDescription
            #endif
        }
    }
    private func handleTransferEvent(_ event: Exchange.Event) {
        switch event {
        case .received(let route, let clipID):
            reload()
            recordTransfer(route)
            #if os(macOS)
            if ClipRelayPreferences.macSyncSound.isEnabled() {
                NSSound(named: NSSound.Name("Pop"))?.play()
            }
            #else
            if ClipRelayPreferences.phoneSyncSound.isEnabled() { AudioServicesPlaySystemSound(1057) }
            if UIApplication.shared.applicationState == .active, !ClipRelayPreferences.phoneHistoryLock.isEnabled() {
                showPhoneToast(ClipRelayPreferences.localized("Received"), clipID: clipID)
            }
            #endif
        case .sent(let route):
            recordTransfer(route)
        case .deliveryChanged:
            reload()
        case .paired(let peer):
            outgoingPairingExpiry?.cancel()
            outgoingPairing = nil
            pairingError = nil
            recentlyPairedPeer = peer
            incomingPairings.removeAll { $0.service == peer.service }
            reload()
            let message = String(localized: "Paired with \(peer.name)")
            #if os(macOS)
            showMacFeedback(message, at: "pairing.status")
            #else
            showPhoneToast(message)
            #endif
        }
    }

    private func updateIncomingPairings(_ broadcasts: [PairingBroadcast]) {
        let pairedServices = Set(peers.map(\.service))
        let filtered = broadcasts.filter { !pairedServices.contains($0.service) && !declinedPairingIDs.contains($0.id) }
        if incomingPairings != filtered { incomingPairings = filtered }
    }

    func startPairingBroadcast() {
        guard ClipRelayPreferences.discoveryEnabled else {
            pairingError = ClipRelayPreferences.localized("Turn on LAN Discovery in Settings to pair nearby devices.")
            return
        }
        startNetworking()
        do {
            guard let transfer else { throw RelayFailure.unavailable }
            let card = try transfer.makePairingCard()
            transfer.offerPairing(card, autoApprove: true)
            outgoingPairingExpiry?.cancel()
            outgoingPairing = card
            recentlyPairedPeer = nil
            pairingError = nil
            let challenge = card.challenge
            let duration = max(0, card.expires.timeIntervalSinceNow)
            outgoingPairingExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                guard let self, self.outgoingPairing?.challenge == challenge else { return }
                self.outgoingPairing = nil
                self.pairingError = ClipRelayPreferences.localized("Pairing request timed out. Try again.")
            }
        } catch {
            pairingError = error.localizedDescription
        }
    }

    func cancelPairingBroadcast() {
        outgoingPairingExpiry?.cancel()
        outgoingPairingExpiry = nil
        if let card = outgoingPairing {
            transfer?.offerPairing(nil, replacing: card.challenge)
        }
        outgoingPairing = nil
        pairingError = nil
    }

    func acceptIncomingPairing(_ request: PairingBroadcast) async {
        guard acceptingPairingID == nil, let transfer else { return }
        acceptingPairingID = request.id
        pairingError = nil
        defer { acceptingPairingID = nil }
        do {
            let peer = try await transfer.acceptPairingBroadcast(from: request.service)
            cancelPairingBroadcast()
            incomingPairings.removeAll { $0.service == request.service }
            recentlyPairedPeer = peer
            reload()
            let message = String(localized: "Paired with \(peer.name)")
            #if os(macOS)
            showMacFeedback(message, at: "pairing.status")
            #else
            showPhoneToast(message)
            #endif
        } catch {
            let message = ClipRelayPreferences.localized("Could not complete pairing. Please try again.")
            pairingError = message
            #if os(macOS)
            showMacFeedback(message, at: "pairing.status")
            #else
            notice = message
            #endif
        }
    }

    func declineIncomingPairing(_ request: PairingBroadcast) {
        declinedPairingIDs.insert(request.id)
        incomingPairings.removeAll { $0.id == request.id }
    }

    func recordTransfer(_ route: Exchange.DeliveryRoute) {
        let value = route.rawValue
        guard value != lastTransferRoute else { return }
        lastTransferRoute = value
        clipboardSettings.set(value, forKey: ClipRelayPreferences.lastTransferRouteKey)
    }

    func reload() {
        guard let library else { return }
        do {
            #if os(iOS)
            try library.purgeExpired()
            #endif
            let paired = try library.devices.peers()
            if peers != paired { peers = paired }
            let previousVersion = historyLibrary === library ? historyVersion : nil
            let version: (Int64, Int64)
            #if os(macOS)
            guard let snapshot = try library.changedHistory(since: previousVersion) else { return }
            version = snapshot.version
            #else
            version = try library.changeVersion()
            if let previousVersion, previousVersion == version { return }
            #endif
            historyLibrary = library
            historyVersion = version
            #if os(macOS)
            if macHistoryRows != snapshot.rows { macHistoryRows = snapshot.rows }
            else { objectWillChange.send() }
            #else
            phoneRevision += 1
            #endif
        } catch { notice = error.localizedDescription }
    }
    #if os(iOS)
    func capturePhoneClipboard(manually: Bool = false) async {
        #if DEBUG && targetEnvironment(simulator)
        let arguments = ProcessInfo.processInfo.arguments
        if !manually, arguments.contains("--history-ui-qa"), !arguments.contains("--test-clipboard") { return }
        #endif
        let result = await phoneClipboard.capture(manually: manually) { try save([$0]) }
        defer { if result.savedAny { reload() } }
        switch result.feedback {
        case .notice(let message): notice = message
        case .toast(let message, let id): showPhoneToast(message, clipID: id)
        case nil: break
        }
    }

    private func monitorPhoneWiFi() {
        guard phoneWiFi == nil else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, UIApplication.shared.applicationState == .active, !self.peers.isEmpty else { return }
                self.startNetworking(refreshingDiscovery: true)
                self.retryPhoneSync()
            }
        }
        phoneWiFi = monitor
        monitor.start(queue: .main)
    }

    func phoneDidBecomeActive() {
        reload()
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--history-ui-qa") { return }
        #endif
        if !peers.isEmpty || UserDefaults.standard.bool(forKey: "setupGuide.dismissed") {
            startNetworking()
        }
        guard !peers.isEmpty else { return }
        transfer?.announceForeground()
        retryPhoneSync()
        startPhoneHubSyncPolling()
    }

    func phoneDidEnterBackground() {
        phoneHubSyncTask?.cancel()
        phoneHubSyncTask = nil
    }

    private func startPhoneHubSyncPolling() {
        guard phoneHubSyncTask == nil else { return }
        phoneHubSyncTask = Task { @MainActor [weak self] in
            defer { self?.phoneHubSyncTask = nil }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self, UIApplication.shared.applicationState == .active else { return }
                guard !self.peers.isEmpty, (try? Cloud.configured()) != nil else { continue }
                self.retryPhoneSync()
            }
        }
    }

    private func retryPhoneSync() {
        guard UIApplication.shared.applicationState == .active, !ClipRelayPreferences.paused,
              ClipRelayPreferences.phoneReconnectSync.isEnabled() else { return }
        startQuietSync()
    }
    #endif
    func startNetworking(port: UInt16 = 0, refreshingDiscovery: Bool = false) {
        guard let transfer else { return }
        do {
            guard try transfer.start(port: port, refreshingDiscovery: refreshingDiscovery) else { return }
            updateListenerFeedback(nil)
        } catch { updateListenerFeedback(error) }
        #if os(iOS)
        monitorPhoneWiFi()
        #endif
    }

    private func updateListenerFeedback(_ error: Error?) {
        #if os(macOS)
        listenerIssue = error?.localizedDescription
        #else
        if let error { notice = error.localizedDescription }
        #endif
    }

    func operation(_ body:()throws->Void) {do{try body();notice="";reload()}catch{notice=error.localizedDescription}}

    private var shouldAutomaticallySendCopies: Bool {
        #if os(macOS)
        macPauseUntil == nil && ClipRelayPreferences.macAutoSend.isEnabled(in: clipboardSettings)
        #else
        ClipRelayPreferences.phoneAutoSend.isEnabled() && !ClipRelayPreferences.paused
        #endif
    }

    @discardableResult func save(_ clips: [Clip]) throws -> Set<String> {
        guard let library else { throw RelayFailure.storage }
        let sendToPeers = shouldAutomaticallySendCopies
        let ids = try library.saveCopies(clips, source: "Local", mode: sendToPeers ? .sendToPeers : .privateToDevice)
        #if os(macOS)
        if sendToPeers { syncSchedule.deferSync() }
        #else
        if sendToPeers, let transfer, !peers.isEmpty, !ids.isEmpty {
            startNetworking()
            let cloud = try? Cloud.configured()
            Task {
                await transfer.flushNewCopies(ids, to: peers, cloud: cloud)
                reload()
            }
        }
        #endif
        return ids
    }

    func storedClip(_ id: String) throws -> Clip {
        guard let library else { throw RelayFailure.storage }
        return try library.clip(id)
    }

    @discardableResult func copy(_ row: Summary, showConfirmation: Bool = true) -> Bool {
        operation {
            guard let library else { throw RelayFailure.storage }
            if row.fromHub {
                try systemCopy(library.clip(row.id))
            } else {
                try library.useClip(row.id) { try systemCopy($0) }
            }
        }
        guard notice.isEmpty else { return false }
        guard showConfirmation else { return true }
        #if os(iOS)
        phoneCopyFeedback()
        #endif
        return true
    }
    #if os(iOS)
    func showPhoneToast(_ title: String, clipID: String? = nil, message: String? = nil, action: PhoneToast.Action? = nil) {
        guard !title.isEmpty, action != nil || phoneToast?.action == nil else { return }
        phoneToastExpiry?.cancel()
        let toast = PhoneToast(title: title, message: message, clipID: clipID, action: action)
        phoneToast = toast
        if action == nil {
            phoneToastExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.dismissPhoneToast(toast)
            }
        }
        AccessibilityNotification.Announcement([title, message].compactMap { $0 }.joined(separator: "\n")).post()
    }

    func clearPhoneToast() {
        phoneToastExpiry?.cancel()
        phoneToast = nil
    }

    func confirmOnPhone(_ title: String, message: String? = nil, button: LocalizedStringKey,
                        destructive: Bool = false, perform: @escaping () -> Void) {
        showPhoneToast(title, message: message,
                       action: .init(title: button, destructive: destructive, perform: perform))
    }

    func dismissPhoneToast(_ toast: PhoneToast) {
        if phoneToast?.id == toast.id { clearPhoneToast() }
    }

    func copyPhoneToast(_ toast: PhoneToast) {
        guard phoneToast?.id == toast.id else { return }
        dismissPhoneToast(toast)
        operation {
            if let id = toast.clipID {
                guard let library else { throw RelayFailure.storage }
                try library.useClip(id) { try systemCopy($0) }
            } else {
                try systemCopy(.text(toast.title))
            }
        }
        if notice.isEmpty { phoneCopyFeedback() }
    }

    func phoneCopyFeedback() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AccessibilityNotification.Announcement(ClipRelayPreferences.localized("Copied")).post()
    }
    #endif
    #if os(macOS)
    func showMacFeedback(_ message: String, at target: String) {
        macFeedbackTask?.cancel()
        macFeedback = message.isEmpty ? nil : MacActionFeedback(target: target, message: message)
        guard macFeedback != nil else { return }
        macFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.macFeedback = nil
        }
    }

    @discardableResult func macOperation(at target: String, success: String = "", _ body: () throws -> Void) -> Bool {
        operation(body)
        showMacFeedback(notice.isEmpty ? success : notice, at: target)
        return notice.isEmpty
    }

    func macCopy(_ row: Summary, at target: String) {
        let copied = copy(row, showConfirmation: false)
        showMacCopyResult(copied, at: target)
    }

    func macCopy(at target: String, _ body: () throws -> Void) {
        operation(body)
        showMacCopyResult(notice.isEmpty, at: target)
    }

    private func showMacCopyResult(_ copied: Bool, at target: String) {
        showMacFeedback(copied ? "" : notice, at: target)
        if copied { macCopyConfirmation.send(target) }
    }

    func setMacPaused(_ paused: Bool, in clipboard: NSPasteboard = .general, at now: Date = .now) {
        macClipboard.track(clipboard)
        macPauseUntil = ClipRelayPreferences.setClipboardPaused(paused, in: clipboardSettings, at: now)
    }

    func newClipboardVersion(in clipboard: NSPasteboard, at now: Date = .now) -> Int? {
        switch macClipboard.observe(clipboard, pausedUntil: macPauseUntil, now: now) {
        case .pauseExpired: setMacPaused(false, in: clipboard, at: now)
        case .newVersion(let version): return version
        case .unchanged: break
        }
        return nil
    }

    private func pollClipboard() {
        let clipboard = NSPasteboard.general
        let settings = clipboardSettings
        guard let version = newClipboardVersion(in: clipboard),
              let source = macClipboard.captureSource(for: version, settings: settings) else { return }
        do {
            try recordClipboardCopies(in: clipboard, source: source, sendToPeers: shouldAutomaticallySendCopies)
        } catch RelayFailure.invalid {
        } catch RelayFailure.unauthorized {
        } catch { showMacFeedback(error.localizedDescription, at: "workspace.history") }
    }

    func recordClipboardCopies(in clipboard: NSPasteboard, source: String, sendToPeers: Bool = false) throws {
        guard macPauseUntil == nil else { return }
        guard let library else { throw RelayFailure.storage }
        guard let clips = try macClipboard.read(clipboard) else { return }
        let saved = clips.save { clip in
            try library.saveCopies([clip], source: source, mode: sendToPeers ? .sendToPeers : .privateToDevice)
        }
        if !saved.clips.isEmpty {
            reload()
            if sendToPeers { syncSchedule.deferSync() }
        }
        if !saved.failures.isEmpty {
            macClipboardToast.show(saved.report("Saved %lld items"))
        }
    }

    private var retriesMacSync: Bool {
        ClipRelayPreferences.macReconnectSync.isEnabled(in: clipboardSettings)
    }

    private func syncIfDue() {
        let canSync = macPauseUntil == nil && !peers.isEmpty
        let hubEnabled = clipboardSettings.bool(forKey: Cloud.enabledKey)
        if syncSchedule.desktopSyncIsDue(at: .now, canSync: canSync, retriesEnabled: retriesMacSync || hubEnabled) {
            startQuietSync()
        }
    }
    #endif
    func deliveryStates(for id: String) -> [String: DeliveryState] {
        (try? library?.deliveries.deliveryStates(id)) ?? [:]
    }

    func cancelDelivery(_ id: String, to peer: Peer) {
        #if os(macOS)
        let target = "history.delivery.\(id).\(peer.id)"
        var cancelled = false
        if macOperation(at: target, { cancelled = try library?.deliveries.cancelPendingDelivery(id, to: peer) ?? false }),
           !cancelled {
            showMacFeedback(ClipRelayPreferences.localized("此发送已开始或已完成"), at: target)
        }
        #else
        var cancelled = false
        operation { cancelled = try library?.deliveries.cancelPendingDelivery(id, to: peer) ?? false }
        if !cancelled && notice.isEmpty { notice = ClipRelayPreferences.localized("此发送已开始或已完成") }
        #endif
    }

    func sendStoredClip(_ id: String, to peer: Peer?, feedback: ((String) -> Void)? = nil) async {
        do { await synchronize(.item(try storedClip(id), to: peer), feedback: feedback) }
        catch { (feedback ?? { self.notice = $0 })(error.localizedDescription) }
    }

    func beginSync(retryWhenBusy: Bool) -> Bool {
        guard syncSchedule.begin(retryWhenBusy: retryWhenBusy) else { return false }
        objectWillChange.send()
        return true
    }

    private func startQuietSync() {
        guard syncSchedule.scheduleAutomatic() else { return }
        Task { [weak self] in
            guard let self else { return }
            self.syncSchedule.takeScheduledAutomatic()
            await self.synchronize(.automatic)
        }
    }

    private var isSyncPaused: Bool {
        #if os(macOS)
        ClipRelayPreferences.isClipboardPaused(in: clipboardSettings)
        #else
        ClipRelayPreferences.paused
        #endif
    }

    func synchronize(_ request: SyncRequest, feedback: ((String) -> Void)? = nil) async {
        let quietly = request.isAutomatic
        let deliver = feedback ?? { self.notice = $0 }
        guard !isSyncPaused else {
            if !quietly { deliver(ClipRelayPreferences.localized("已暂停记录与同步")) }
            return
        }
        guard let transfer else {
            if !quietly { deliver(RelayFailure.storage.localizedDescription) }
            return
        }

        let cloud: Cloud?
        let report: (String) -> Void
        do {
            cloud = try Cloud.configured()
            report = deliver
        } catch {
            cloud = nil
            report = { result in
                guard !quietly else { return }
                let warning = ClipRelayPreferences.localized("Cloud relay") + " · " + error.localizedDescription
                deliver(result.isEmpty ? warning : result + "\n" + warning)
            }
        }
        if let clip = request.clip {
            do {
                let recipients = try request.recipients(in: transfer.library.devices.peers())
                guard !recipients.isEmpty else { throw RelayFailure.unauthorized }
                try transfer.queue(clip, to: recipients)
            }
            catch {report(error.localizedDescription);return}
        }
        guard beginSync(retryWhenBusy: quietly || request.clip != nil) else {
            if request.clip != nil { report(ClipRelayPreferences.localized("Pending")) }
            return
        }
        #if os(iOS)
        startNetworking()
        #endif
        defer {
            syncSchedule.finish()
            objectWillChange.send()
            reload()
            #if os(iOS)
            if syncSchedule.takeDeferredSync() { startQuietSync() }
            #endif
        }
        do {
            if request.clip == nil { try? await transfer.refreshDirectory() }
            peers = try transfer.library.devices.peers()
            let recipients = request.recipients(in: peers)
            #if os(iOS)
            let pullPolicy = Exchange.LANPullPolicy.beforeDelivery
            #else
            let pullPolicy = quietly ? Exchange.LANPullPolicy.none : .afterDelivery
            #endif
            guard let result = try await transfer.synchronize(recipients, sending: request.clip?.id, cloud: cloud, lanPull: pullPolicy)
            else { return }
            #if os(iOS)
            if quietly { return }
            if result.received > 0, result.failures.isEmpty, phoneToast?.clipID != nil { return }
            #endif
            if let message = result.feedback(for: request) { report(message) }
        } catch {
            if !quietly { report(error.localizedDescription) }
        }
    }
}
#if os(macOS)
@MainActor private final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#endif

struct ClipRelayApp:App {
    @StateObject private var model=Model()
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var menu = MacMenuController()
    #endif
    init(){
        #if DEBUG && os(iOS)
        if QA.active {Task {await QA.run()}}
        #endif
    }
    var body:some Scene {
        #if os(macOS)
        Window(ClipRelayPreferences.localized("ClipRelay"), id: "history") { MacWorkspaceWindow(model: model, menu: menu) }
            .defaultSize(width: 980, height: 638)
            .windowResizability(.contentMinSize)
        #else
        WindowGroup { Home(model: model) }
        #endif
    }
}
@MainActor func systemCopy(_ clip:Clip)throws {
    #if os(macOS)
    try MacClipboard.write(clip)
    #else
    var items:[String:Any]=[clip.type:clip.bytes];if let plain=clip.text{items[UTType.utf8PlainText.identifier]=plain}
    if clip.kind == "File" { items[UTType.fileURL.identifier] = try materialize(clip) as NSURL }
    UIPasteboard.general.setItems([items],options:[.localOnly:true])
    ClipRelayPreferences.recordClipboardWrite(version: UIPasteboard.general.changeCount)
    #endif
}
struct SettingsInputFocus: ViewModifier {
    #if os(iOS)
    @FocusState private var focused: Bool
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .focused($focused)
            .submitLabel(.done)
            .onSubmit { focused = false }
        #else
        content
        #endif
    }
}

struct ClipboardPreview: View {
    let clip: Clip
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Preview",systemImage:"doc.text.magnifyingglass").font(.headline)
                Spacer()
                Button("Done"){dismiss()}.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                if let text=clip.text {
                    Text(text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                } else if clip.kind == "Image", let input=CGImageSourceCreateWithData(clip.bytes as CFData,nil),
                          let thumbnail=CGImageSourceCreateThumbnailAtIndex(input,0,[
                            kCGImageSourceCreateThumbnailFromImageAlways:true,
                            kCGImageSourceCreateThumbnailWithTransform:true,
                            kCGImageSourceThumbnailMaxPixelSize:1200
                          ] as CFDictionary) {
                    Image(decorative:thumbnail,scale:1).resizable().scaledToFit().accessibilityLabel(clip.name)
                } else {
                    Text(clip.name).textSelection(.enabled)
                }
            }
            Text(clip.date.formatted()+" · "+ByteCountFormatter.string(fromByteCount:Int64(clip.bytes.count),countStyle:.file))
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(idealWidth:460,idealHeight:360)
    }
}
