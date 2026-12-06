#if os(macOS)
import AppKit
import Carbon
import Combine
import SwiftUI

struct MenuContent: View {
    static let size = CGSize(width: 374, height: 568)

    @ObservedObject var model: Model
    var openMain: () -> Void = {}
    var openPrivacy: () -> Void = {}
    var close: () -> Void = {}
    var showCopyConfirmation: () -> Void = {}
    var openedByShortcut = false
    var copyItem: ((Summary) -> Bool)? = nil
    var pasteboard: NSPasteboard = .general
    var height: CGFloat? = Self.size.height
    @State private var kind: HistoryKind?
    @State private var pinnedOnly = false
    @State private var pairing = false
    @State private var selectedID: String?
    @State private var keyboardSelection: (id: String, scrollTarget: String?)?
    @State private var hoveredID: String?
    @State private var showsKeyboardPreview = true
    @State private var optionTapKey: UInt16?
    @State private var pasteScrollRequest = 0
    @State private var historyVisible = false
    @State private var session = MacHistorySession()
    @FocusState private var searching: Bool
    @State private var keyboardNavigation = false
    @AppStorage("mac.menuPreviewsEnabled") private var menuPreviewsEnabled = true
    @AppStorage(ClipRelayPreferences.macMaskSensitive) private var maskSensitive: Bool
    @AppStorage(ClipRelayPreferences.macMaskCodes) private var maskCodes: Bool
    @Environment(\.colorScheme) private var scheme
    private var palette: MacPalette { MacPalette(scheme) }

    var body: some View {
        let detail = session.rows.first { $0.id == selectedID }
        return VStack(spacing: 0) {
            if pairing {
                HStack(spacing: 9) {
                    icon("chevron.left", "Back") {
                        model.cancelPairingBroadcast()
                        pairing = false
                    }
                    Text("Pair device").font(.system(size: 17, weight: .bold))
                    Spacer()
                    icon("xmark", "Close") {
                        model.cancelPairingBroadcast()
                        close()
                    }
                }
                .padding(14)
                ScrollView {
                    MacPairingPanel(model: model, autoStart: true)
                }
            } else {
                if detail != nil {
                    HStack(spacing: 9) {
                        icon("chevron.left", "Back") { selectedID = nil }
                        Text("Details").font(.system(size: 17, weight: .bold))
                        Spacer()
                        icon("xmark", "Close", action: close)
                    }
                    .padding(14)
                    Rectangle().fill(palette.divider).frame(height: 1)
                } else {
                    header
                }
                MacHistoryGate {
                    if let detail { MacClipDetail(model: model, row: detail) { copyAndClose(detail) } }
                    else {
                        history
                            .onAppear { historyVisible = true }
                            .onDisappear {
                                historyVisible = false
                                hoveredID = nil
                                optionTapKey = nil
                            }
                            .task(id: session.searchRequest) { [request = session.searchRequest] in
                                await session.search(request, in: model.library?.root) {
                                    model.showMacFeedback($0.localizedDescription, at: "menu.search")
                                }
                            }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .frame(width: Self.size.width, height: height)
        .background(palette.surface)
        .foregroundStyle(palette.text)
        .focusEffectDisabled(!keyboardNavigation)
        .background(MacWorkspaceFocus(keyboardNavigation: $keyboardNavigation, handleKey: handleHistoryKey))
        .background(MacMenuPointerExit {
            hoveredID = nil
            showsKeyboardPreview = false
        })
        .macFeedbackOverlay(pairing ? nil : model.macFeedback)
        .onReceive(model.$macHistoryRows) { session.update($0) }
        .onExitCommand {
            if searching { searching = false }
            else if pairing { model.cancelPairingBroadcast(); pairing = false }
            else if detail != nil { selectedID = nil }
            else { close() }
        }
        .accessibilityIdentifier("mac.menu.popover")
    }

    private var header: some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 3) {
                Text("History").font(.system(size: 19, weight: .heavy))
            }
            .fixedSize()
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                TextField("Search history…", text: $session.query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .font(.system(size: 13))
                    .accessibilityIdentifier("mac.menu.search")
                    .macFeedbackTarget("menu.search")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(palette.raised, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.line) }
            if !model.peers.isEmpty {
                icon("dot.radiowaves.left.and.right", "Pair device") { pairing = true }
            }
            icon("arrow.up.right.square", "Open ClipRelay", action: openMain)
            icon("xmark", "Close", action: close)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 9)
    }

    private var history: some View {
        let rows = records
        let highlighted = highlightedRow(in: rows)?.id
        return VStack(spacing: 0) {
            connectionBar
            HStack(spacing: 8) {
                Picker("History view", selection: $pinnedOnly) {
                    Text("Recent").tag(false)
                    Text("Pinned").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Spacer()
                Menu {
                    Button("All types") { kind = nil }
                    ForEach(HistoryKind.allCases) { option in
                        Button(option.title) { kind = option }
                    }
                } label: {
                    if let kind { Text(kind.title) }
                    else { Text("All types") }
                }
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 9)
            Rectangle().fill(palette.divider).frame(height: 1)

            ScrollViewReader { reader in
                historyRows(rows, highlighted: highlighted)
                    .onChange(of: highlighted) { _, id in
                        if let id {
                            let target = keyboardSelection?.id == id ? keyboardSelection?.scrollTarget : nil
                            reader.scrollTo(target ?? id)
                        }
                    }
                    .onChange(of: pasteScrollRequest) {
                        if let id = rows.first?.id { reader.scrollTo(id, anchor: .top) }
                    }
                    .macClipboardToast(model.macClipboardToast)
            }
            .frame(maxHeight: .infinity)
            MacClipComposer(model: model, compact: true)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func historyRows(_ rows: [Summary], highlighted: String?) -> some View {
        let hovered = rows.first { $0.id == hoveredID }
        let previewID = hovered?.id ?? (showsKeyboardPreview && !searching ? highlighted : nil)
        let preview = menuPreviewsEnabled ? previewRow(in: rows, id: previewID) : nil
        return ScrollView {
            if rows.isEmpty && !session.isSearching {
                Text(session.query.isEmpty && !pinnedOnly && kind == nil ? "No clipboard history" : "No matching items")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line, style: StrokeStyle(dash: [4, 4])) }
                    .padding(14)
            } else if session.isSearching {
                ProgressView("Searching…").controlSize(.small).padding()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        VStack(spacing: 0) {
                            Button { copyAndClose(row) } label: {
                                label(for: row, previewing: row.id == preview?.id)
                            }
                                .buttonStyle(MacMenuRowStyle(hovering: hoveredID == row.id) { hovering in
                                    if hovering {
                                        hoveredID = row.id
                                        showsKeyboardPreview = false
                                    } else if hoveredID == row.id {
                                        hoveredID = nil
                                    }
                                })
                                .background(row.id == highlighted ? palette.accentSoft : .clear)
                                .accessibilityAddTraits(row.id == highlighted ? .isSelected : [])
                                .accessibilityIdentifier("mac.menu.copy.\(row.id)")
                                .macFeedbackTarget("menu.row.\(row.id)")
                                .contextMenu {
                                    Button("Copy") { copyAndClose(row) }
                                    Button("Details") { selectedID = row.id }
                                    if !model.peers.isEmpty {
                                        MacSendClip(model: model, id: row.id, feedbackTarget: "menu.row.\(row.id)")
                                    }
                                }
                                .transformAnchorPreference(key: MacMenuPreviewAnchors.self, value: .bounds) { value, anchor in
                                    if row.id == preview?.id { value.row = anchor }
                                }
                            Rectangle().fill(palette.divider).frame(height: 1)
                        }
                        .id(row.id)
                        .onDisappear {
                            if hoveredID == row.id { hoveredID = nil }
                        }
                    }
                }
            }
        }
        .scrollIndicators(.never)
        .overlayPreferenceValue(MacMenuPreviewAnchors.self) { anchors in
            if let preview, let anchor = anchors.row, let library = model.library {
                GeometryReader { geometry in
                    let visibleRow = geometry[anchor].intersection(CGRect(origin: .zero, size: geometry.size))
                    if !visibleRow.isEmpty {
                        MacMenuPreview(summary: preview, library: library, row: visibleRow,
                                       titleWidth: anchors.title.map { geometry[$0].width } ?? 0,
                                       scheme: scheme, maskSensitive: maskSensitive, maskCodes: maskCodes,
                                       includeUntruncatedText: preview.id == hovered?.id)
                            .id(preview.id)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 2)) { context in
                let nearby = model.macNearbyPeers
                let pauseUntil = ClipRelayPreferences.activePauseDeadline(model.macPauseUntil, at: context.date)
                VStack(alignment: .leading, spacing: 3) {
                    if model.peers.isEmpty {
                        Button { pairing = true } label: {
                            Label("Connect a device", systemImage: "dot.radiowaves.left.and.right")
                        }
                    } else {
                        if let device = nearby.first, nearby.count == 1 {
                            Text("Nearby: \(device.name)")
                        } else if nearby.isEmpty {
                            Text("No paired devices nearby")
                        } else {
                            Text("\(nearby.count) nearby devices")
                                .help(nearby.map(\.name).joined(separator: " · "))
                        }
                    }
                    if let pauseUntil {
                        Text("Paused until \(pauseUntil, format: .dateTime.hour().minute())")
                            .foregroundStyle(palette.secondary)
                    }
                }
                .lineLimit(1)
            }
            Spacer()
            let paused = ClipRelayPreferences.activePauseDeadline(model.macPauseUntil) != nil
            Menu {
                if !paused {
                    Button("Pause for 15 minutes") { model.setMacPaused(true) }
                } else {
                    Button("Resume clipboard capture and sync") { model.setMacPaused(false) }
                }
                Button("Excluded apps", action: openPrivacy)
            } label: {
                Label("Clipboard privacy", systemImage: paused ? "pause.circle.fill" : "hand.raised")
                    .labelStyle(.iconOnly)
            }
            .fixedSize()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.bottom, 9)
    }

    func copyAndClose(_ row: Summary) {
        if copyItem?(row) ?? model.copy(row, showConfirmation: false) { showCopyConfirmation() }
        else { model.showMacFeedback(model.notice, at: selectedID == row.id ? "detail.copy" : "menu.row.\(row.id)") }
    }

    private func highlightedRow(in rows: [Summary]) -> Summary? {
        rows.first { $0.id == keyboardSelection?.id } ?? (openedByShortcut || keyboardSelection != nil ? rows.first : nil)
    }

    private func previewRow(in rows: [Summary], id: String?) -> Summary? {
        rows.first {
            $0.id == id && MacMenuPreviewText.supports($0) &&
            !HistoryPrivacy.masksSummary($0.name, sensitive: maskSensitive, codes: maskCodes)
        }
    }

    private func handleHistoryKey(_ event: NSEvent, window: NSWindow) -> Bool {
        guard historyVisible, !pairing, selectedID == nil else { return false }
        let editor = window.firstResponder as? NSTextView
        if event.type == .flagsChanged {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
            let isOptionKey = event.keyCode == kVK_Option || event.keyCode == kVK_RightOption
            if isOptionKey && modifiers == .option {
                optionTapKey = optionTapKey == nil ? event.keyCode : nil
                return false
            }
            let tappedOption = isOptionKey && modifiers.isEmpty && event.keyCode == optionTapKey
            optionTapKey = nil
            guard tappedOption, !searching, editor?.isEditable != true else { return false }
            let rows = records
            let target = hoveredID ?? highlightedRow(in: rows)?.id
            guard previewRow(in: rows, id: target) != nil else { return false }
            menuPreviewsEnabled.toggle()
            if menuPreviewsEnabled { showsKeyboardPreview = true }
            return false
        }
        optionTapKey = nil
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            keyboardNavigation = false
            searching = true
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            guard !searching, editor?.isEditable != true else { return false }
            if !event.isARepeat, MacClipComposer.pasteClipboard(pasteboard, into: model) {
                session.query = ""
                pinnedOnly = false
                kind = nil
                pasteScrollRequest += 1
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        if searching {
            guard event.keyCode == kVK_Escape, editor?.hasMarkedText() != true else { return false }
            let rows = records
            searching = false
            keyboardNavigation = false
            keyboardSelection = (highlightedRow(in: rows) ?? rows.first).map { ($0.id, nil) }
            window.makeFirstResponder(window)
            return true
        }
        guard editor?.isEditable != true else { return false }
        let rows = records
        guard !rows.isEmpty else { return false }
        let current = highlightedRow(in: rows).flatMap { row in rows.firstIndex { $0.id == row.id } }
        switch Int(event.keyCode) {
        case kVK_UpArrow, kVK_DownArrow:
            let step = event.keyCode == kVK_UpArrow ? -1 : 1
            let next = current.map { min(max(0, $0 + step), rows.count - 1) } ?? 0
            let scrollIndex = min(max(0, next + step * 3), rows.count - 1)
            hoveredID = nil
            keyboardSelection = (rows[next].id, rows[scrollIndex].id)
            showsKeyboardPreview = true
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let current else { return false }
            if !event.isARepeat { copyAndClose(rows[current]) }
            return true
        default:
            return false
        }
    }

    private var records: [Summary] {
        let kinds: Set<HistoryKind> = kind.map { [$0] } ?? []
        return session.matchingRows
            .filter { $0.matchesHistoryFilter(kinds: kinds, pinnedOnly: pinnedOnly) }
            .sorted { $0.historyRank > $1.historyRank }
    }

    private func label(for row: Summary, previewing: Bool) -> some View {
        let masked = HistoryPrivacy.masksSummary(row.name, sensitive: maskSensitive, codes: maskCodes)
        return HStack(spacing: 9) {
            MacClipTile(row: row, imageLibrary: masked ? nil : model.library, compact: true)
            Text(masked ? "••••••••" : row.name)
                .font(MacMenuPreviewText.titleFont(for: row))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .anchorPreference(key: MacMenuPreviewAnchors.self, value: .bounds) {
                    MacMenuPreviewAnchors(title: previewing ? $0 : nil)
                }
            MacClipStatus(row: row)
            ClipSourceDeviceIcon(row: row)
                .font(.system(size: 11))
                .foregroundStyle(palette.secondary)
                .fixedSize()
            if let date = row.macDisplayDate {
                Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }

    private func icon(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(palette.surface, in: Circle())
                .overlay { Circle().strokeBorder(palette.line) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }
}

private struct MacMenuRowStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    let hovering: Bool
    let onHover: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovering ? MacPalette(scheme).raised : .clear)
            .onHover(perform: onHover)
    }
}

struct MacMenuPointerExit: NSViewRepresentable {
    let onExit: () -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: view))
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onExit = onExit
    }

    final class TrackingView: NSView {
        var onExit: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseExited(with event: NSEvent) {
            onExit?()
        }
    }
}

@MainActor final class MacMenuController: NSObject, ObservableObject, NSWindowDelegate {
    @Published var requestedPage: MacWorkspace.Page?
    private var status: NSStatusItem?
    private var panel: NSPanel?
    private var menuHeight = MenuContent.size.height
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var copyToast: MacCopyToastPanel?
    private var copyToastTask: Task<Void, Never>?
    private var pairingRequestPanel: MacPairingRequestPanel?
    private var pairingSubscription: AnyCancellable?
    private var hotKey: EventHotKeyRef?
    private var registeredShortcut: MacMenuShortcut?
    private var hotKeyID: UInt32 = 0
    private static let hotKeySignature: OSType = 0x436C6950
    private let doublePressMonitor = MacDoublePressMonitor()
    var onRecordingShortcut: (() -> Void)?
    private var handler: EventHandlerRef?
    private var model: Model?
    private var openMain: () -> Void = {}
    weak var workspaceWindow: NSWindow?

    func configure(model: Model, openMain: @escaping () -> Void) {
        self.model = model
        model.menuController = self
        self.openMain = openMain
        pairingSubscription = model.$incomingPairings
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncPairingRequestPanel()
            }
        syncPairingRequestPanel()
        guard status == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MacStatusIcon.image
        item.button?.target = self
        item.button?.action = #selector(statusPressed)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        status = item
    }

    private func installShortcutHandler() {
        guard handler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var identifier = EventHotKeyID()
            guard let event, let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == MacMenuController.hotKeySignature
            else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<MacMenuController>.fromOpaque(context).takeUnretainedValue()
            let id = identifier.id
            Task { @MainActor in
                guard controller.hotKeyID == id else { return }
                if let recording = controller.onRecordingShortcut { recording() }
                else { controller.toggle(fromShortcut: true) }
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func preferences(menuBarVisible: Bool, dockVisible: Bool, shortcut: MacMenuShortcut) {
        _ = registerShortcut(shortcut)
        status?.isVisible = menuBarVisible || (!dockVisible && (registeredShortcut == nil || model?.doublePressNeedsPermission == true))
        let policy: NSApplication.ActivationPolicy = dockVisible ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func registerShortcut(_ shortcut: MacMenuShortcut) -> Bool {
        if registeredShortcut == shortcut {
            refreshDoublePressMonitoring()
            return true
        }
        guard let keyCode = UInt32(exactly: shortcut.key), !shortcut.isReservedBySystem
        else { return shortcutConflict() }
        let identifier = EventHotKeyID(signature: Self.hotKeySignature, id: hotKeyID == 1 ? 2 : 1)
        var replacement: EventHotKeyRef?
        if shortcut.isDoublePress {
            let result = RegisterEventHotKey(keyCode, 0, identifier, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &replacement)
            if result == eventHotKeyExistsErr { return shortcutConflict() }
            if let probe = replacement { UnregisterEventHotKey(probe) }
            replacement = nil
        } else {
            installShortcutHandler()
            guard handler != nil, let flags = UInt32(exactly: shortcut.modifiers) else { return shortcutConflict() }
            let result = RegisterEventHotKey(keyCode, flags, identifier, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &replacement)
            guard result == noErr, replacement != nil else { return shortcutConflict() }
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = replacement
        hotKeyID = replacement == nil ? 0 : identifier.id
        registeredShortcut = shortcut
        model?.shortcutAvailable = true
        if shortcut.isDoublePress {
            doublePressMonitor.onTrigger = { [weak self] in
                guard let self, self.onRecordingShortcut == nil else { return }
                // While the menu is open, Option belongs to its preview shortcut.
                if self.panel != nil && (shortcut.key == kVK_Option || shortcut.key == kVK_RightOption) { return }
                Task { @MainActor in
                    guard self.onRecordingShortcut == nil,
                          self.registeredShortcut == shortcut else { return }
                    self.toggle(fromShortcut: true)
                }
            }
            refreshDoublePressMonitoring()
        } else {
            doublePressMonitor.stop()
            model?.doublePressNeedsPermission = false
        }
        return true
    }

    func refreshDoublePressMonitoring() {
        guard let shortcut = registeredShortcut, shortcut.isDoublePress else { return }
        let needsPermission = !doublePressMonitor.start(key: shortcut.key)
        if model?.doublePressNeedsPermission != needsPermission { model?.doublePressNeedsPermission = needsPermission }
    }

    private func shortcutConflict() -> Bool {
        model?.showMacFeedback(ClipRelayPreferences.localized("Shortcut is already in use. Free it or choose another shortcut."),
                               at: "settings.shortcut")
        return false
    }

    isolated deinit {
        stopWatchingOutsideClicks()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }

    @objc private func statusPressed() {
        guard NSApp.currentEvent?.type == .rightMouseUp, let status else {
            toggle()
            return
        }
        close()
        status.menu = makeStatusMenu()
        status.button?.performClick(nil)
        status.menu = nil
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(
            title: ClipRelayPreferences.localized("Open ClipRelay"),
            action: #selector(showMain), keyEquivalent: ""
        )
        open.target = self
        menu.addItem(open)
        let workspaceItems: [(String, MacWorkspace.Page)] = [
            ("Settings", .general),
            ("Devices & Pairing", .devices),
            ("Privacy & Security", .privacy)
        ]
        for (title, page) in workspaceItems {
            let item = NSMenuItem(title: ClipRelayPreferences.localized(title),
                                  action: #selector(showStatusMenuPage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = page
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: ClipRelayPreferences.localized("Quit"),
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.target = NSApp
        return menu
    }

    @objc private func showStatusMenuPage(_ item: NSMenuItem) {
        guard let page = item.representedObject as? MacWorkspace.Page else { return }
        showWorkspace(on: page)
    }

    @objc private func showMain() {
        showWorkspace(on: nil)
    }

    func showWorkspace(on page: MacWorkspace.Page?, completion: (() -> Void)? = nil) {
        // Let AppKit finish dispatching the menu action before closing its host.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.close()
                self.requestedPage = page
                NSApp.unhideWithoutActivation()
                NSApp.activate(ignoringOtherApps: true)
                if let window = self.workspaceWindow, window.isVisible || window.isMiniaturized {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                } else {
                    self.openMain()
                    if let window = self.workspaceWindow, !window.isVisible {
                        window.makeKeyAndOrderFront(nil)
                    }
                }
                completion?()
            }
        }
    }

    private func toggle(fromShortcut: Bool = false) {
        if panel != nil {
            close()
            return
        }
        guard let model, let screen = statusButton?.window?.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let visibleFrame = screen.visibleFrame
        let anchor = statusButtonFrame
        let placement = MacMenuPanelPlacement(visibleFrame: visibleFrame, anchor: anchor, contentHeight: menuHeight)
        let content = MenuContent(model: model, openMain: showMain, openPrivacy: { [weak self] in self?.showWorkspace(on: .privacy) },
                                  close: close, showCopyConfirmation: showCopied, openedByShortcut: fromShortcut, height: nil)
        let floating = MacMenuPanel(contentRect: placement.frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        let root = MacMenuPanelContent(content: content, arrowX: placement.arrowX) { [weak self, weak floating] height in
            guard let self, let floating else { return }
            let resized = MacMenuPanelPlacement(visibleFrame: visibleFrame, anchor: anchor, contentHeight: height)
            guard resized.frame != floating.frame else { return }
            self.menuHeight = resized.contentHeight
            floating.setFrame(resized.frame, display: true)
            floating.invalidateShadow()
        }.modifier(MacAppearance())
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        floating.level = .popUpMenu
        floating.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        floating.hasShadow = true
        floating.isOpaque = false
        floating.backgroundColor = .clear
        floating.delegate = self
        floating.contentViewController = host
        floating.setFrame(placement.frame, display: false)
        panel = floating
        floating.makeKeyAndOrderFront(nil)
        watchOutsideClicks()
    }

    private func close() {
        stopWatchingOutsideClicks()
        let floating = panel
        panel = nil
        floating?.close()
    }

    private var statusButton: NSStatusBarButton? { status?.isVisible == true ? status?.button : nil }

    private var statusButtonFrame: NSRect? {
        guard let button = statusButton, let window = button.window, window.isVisible else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func watchOutsideClicks() {
        stopWatchingOutsideClicks()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            // A native submenu can extend outside the panel.
            guard RunLoop.current.currentMode != .eventTracking else { return event }
            let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            self?.closeIfOutside(location)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated {
                guard RunLoop.current.currentMode != .eventTracking else { return }
                self?.closeIfOutside(NSEvent.mouseLocation)
            }
        }
    }

    private func closeIfOutside(_ location: NSPoint) {
        if panel?.frame.contains(location) != true, statusButtonFrame?.contains(location) != true { close() }
    }

    private func stopWatchingOutsideClicks() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    private func showCopied() {
        let screen = panel?.screen ?? statusButton?.window?.screen ?? NSScreen.main
        let anchor = statusButtonFrame ?? panel?.frame
        close()
        guard let screen else { return }
        showCopyToast(on: screen, centeredOn: anchor)
    }

    private func showCopyToast(on screen: NSScreen, centeredOn anchor: NSRect?) {
        copyToastTask?.cancel()
        copyToast?.orderOut(nil)
        let toast = MacCopyToastPanel()
        let frame = screen.visibleFrame
        let size = toast.frame.size
        let x = (anchor?.midX ?? frame.maxX - size.width / 2 - 12) - size.width / 2
        toast.setFrameTopLeftPoint(NSPoint(x: max(frame.minX + 8, min(x, frame.maxX - size.width - 8)),
                                           y: frame.maxY - 8))
        copyToast = toast
        toast.orderFrontRegardless()
        copyToastTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self?.copyToast?.orderOut(nil)
            self?.copyToast = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window, window === self.panel, !window.isKeyWindow else { return }
                self.close()
            }
        }
    }

    private func syncPairingRequestPanel() {
        #if DEBUG
        if QA.active { return }
        #endif
        guard let model, let request = model.activeIncomingPairing else {
            pairingRequestPanel?.orderOut(nil)
            pairingRequestPanel = nil
            return
        }
        if pairingRequestPanel?.requestID == request.id { return }
        pairingRequestPanel?.orderOut(nil)
        let prompt = MacPairingRequestPanel(model: model, request: request)
        let screen = statusButton?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        if let frame = screen?.visibleFrame {
            let size = prompt.frame.size
            let x = frame.maxX - size.width - 16
            let y = frame.maxY - 16
            prompt.setFrameTopLeftPoint(NSPoint(x: max(frame.minX + 12, x), y: y))
        }
        pairingRequestPanel = prompt
        showWorkspace(on: .devices) { [weak self, weak prompt] in
            guard let self, let prompt, self.pairingRequestPanel === prompt,
                  self.model?.activeIncomingPairing?.id == request.id else { return }
            prompt.orderFrontRegardless()
        }
    }
}

@MainActor final class MacPairingRequestPanel: NSPanel {
    let requestID: String

    init(model: Model, request: PairingBroadcast) {
        self.requestID = request.id
        let host = NSHostingView(rootView: MacPairingRequestCard(model: model, request: request).modifier(MacAppearance()))
        let size = host.fittingSize
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct MacPairingRequestCard: View {
    @ObservedObject var model: Model
    let request: PairingBroadcast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = MacPalette(scheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: request.platform == "ios" ? "iphone" : "laptopcomputer")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pairing request")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("\(request.name) wants to pair with this device to sync your clipboard.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                if model.acceptingPairingID == request.id {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Decline") {
                        model.declineIncomingPairing(request)
                    }
                    .controlSize(.regular)
                    Button("Accept") {
                        Task { await model.acceptIncomingPairing(request) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(model.acceptingPairingID != nil)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line) }
    }
}

@MainActor final class MacCopyToastPanel: NSPanel {
    init() {
        let host = NSHostingView(rootView: MacCopyToast(animateCheck: true).padding(12).fixedSize().modifier(MacAppearance()))
        super.init(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class MacMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct MacMenuPanelPlacement {
    static let arrowHeight = MacMenuBubbleShape.arrowDepth
    static let minimumContentHeight: CGFloat = 360

    let frame: CGRect
    let arrowX: CGFloat?
    var contentHeight: CGFloat { frame.height - (arrowX == nil ? 0 : Self.arrowHeight) }

    init(visibleFrame: CGRect, anchor: CGRect?, contentHeight: CGFloat = MenuContent.size.height) {
        let size = MenuContent.size
        let center = anchor?.midX ?? visibleFrame.maxX - size.width / 2 - 12
        let x = max(visibleFrame.minX, min(center - size.width / 2, visibleFrame.maxX - size.width))
        let top = min(visibleFrame.maxY, anchor?.minY ?? visibleFrame.maxY - 12)
        let arrowHeight = anchor == nil ? 0 : Self.arrowHeight
        let height = min(max(Self.minimumContentHeight, contentHeight) + arrowHeight, top - visibleFrame.minY)
        frame = CGRect(x: x, y: top - height, width: size.width, height: height)
        arrowX = anchor.map { $0.midX - x }
    }
}

struct MacMenuPanelContent<Content: View>: View {
    let content: Content
    let arrowX: CGFloat?
    var resize: ((CGFloat) -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = MacMenuBubbleShape(arrow: arrowX.map(MacMenuBubbleShape.Arrow.top), cornerRadius: 20)
        let arrowHeight = arrowX == nil ? 0 : MacMenuPanelPlacement.arrowHeight
        VStack(spacing: 0) {
            content
            if let resize {
                Capsule()
                    .fill(MacPalette(scheme).muted.opacity(0.55))
                    .frame(width: 32, height: 3)
                    .frame(maxWidth: .infinity)
                    .frame(height: 12)
                    .background(MacPalette(scheme).raised)
                    .overlay { MacMenuResizeHandle(arrowHeight: arrowHeight, resize: resize) }
                    .accessibilityHidden(true)
            }
        }
        .padding(.top, arrowHeight)
        .background(MacPalette(scheme).surface)
        .clipShape(shape)
        .overlay { shape.stroke(MacPalette(scheme).line, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct MacMenuResizeHandle: NSViewRepresentable {
    let arrowHeight: CGFloat
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.arrowHeight = arrowHeight
        view.resize = resize
    }

    final class HandleView: NSView {
        var arrowHeight: CGFloat = 0
        var resize: ((CGFloat) -> Void)?
        private var dragStart: (mouseY: CGFloat, height: CGFloat)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeUpDown)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            dragStart = (window.convertPoint(toScreen: event.locationInWindow).y, window.frame.height - arrowHeight)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let dragStart else { return }
            let mouseY = window.convertPoint(toScreen: event.locationInWindow).y
            resize?(dragStart.height + dragStart.mouseY - mouseY)
        }

        override func mouseUp(with event: NSEvent) {
            dragStart = nil
        }
    }
}

struct MacWorkspaceWindow: View {
    @ObservedObject var model: Model
    @ObservedObject var menu: MacMenuController
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ClipRelayPreferences.macMenuBarIcon) private var showMenuBarIcon: Bool
    @AppStorage(ClipRelayPreferences.macDockIcon) private var showDockIcon: Bool
    @AppStorage(MacMenuShortcut.keyCodeKey) private var shortcutKey = MacMenuShortcut.standard.key
    @AppStorage(MacMenuShortcut.modifiersKey) private var shortcutModifiers = MacMenuShortcut.standard.modifiers

    var body: some View {
        MacWorkspace(model: model, requestedPage: $menu.requestedPage)
            .modifier(MacAppearance())
            .background(MacWorkspaceWindowReference(menu: menu))
            .onAppear {
                let open = openWindow
                menu.configure(model: model) { open(id: "history") }
                applyPreferences()
            }
            .onChange(of: [showMenuBarIcon ? 1 : 0, showDockIcon ? 1 : 0, shortcutKey, shortcutModifiers]) {
                applyPreferences()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                applyPreferences()
            }
    }

    private func applyPreferences() {
        menu.preferences(menuBarVisible: showMenuBarIcon, dockVisible: showDockIcon,
                         shortcut: MacMenuShortcut(key: shortcutKey, modifiers: shortcutModifiers))
    }
}

private struct MacWorkspaceWindowReference: NSViewRepresentable {
    let menu: MacMenuController

    func makeNSView(context: Context) -> WindowView { WindowView(menu: menu) }

    func updateNSView(_ view: WindowView, context: Context) {}

    final class WindowView: NSView {
        private weak var menuController: MacMenuController?

        init(menu: MacMenuController) {
            menuController = menu
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { menuController?.workspaceWindow = window }
        }
    }
}
#endif
