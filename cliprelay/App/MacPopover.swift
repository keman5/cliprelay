#if os(macOS)
import AppKit
import Carbon
import SwiftUI

enum MacMenuShortcut {
    static let defaultKeyCode = kVK_ANSI_V
    static let defaultModifiers = cmdKey | shiftKey
    static let doublePress = -1

    static func systemReserves(key: Int, modifiers: Int) -> Bool {
        if key == kVK_Tab && (modifiers == cmdKey || modifiers == cmdKey | shiftKey) { return true }
        if key == kVK_Escape && modifiers == cmdKey | optionKey { return true }
        let flags = modifiers == doublePress ? 0 : modifiers
        var hotkeys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&hotkeys) == noErr,
              let entries = hotkeys?.takeRetainedValue() as? [[String: Any]] else { return false }
        return entries.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true
                && ($0[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue == key
                && ($0[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.intValue == flags
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: Model
    var openMain: () -> Void = {}
    var openPrivacy: () -> Void = {}
    var close: () -> Void = {}
    var showCopyConfirmation: () -> Void = {}
    var openedByShortcut = false
    var copyItem: ((Summary) -> Bool)? = nil
    var pasteboard: NSPasteboard = .general
    @State private var kind: MacClipKind?
    @State private var pinnedOnly = false
    @State private var search = MacHistorySearch()
    @State private var matches: (request: MacHistorySearch, rows: [Summary])?
    @State private var pairing = false
    @State private var selectedID: String?
    @State private var keyboardSelection: String?
    @State private var pasteScrollRequest = 0
    @State private var historyVisible = false
    @State private var session = MacHistorySession()
    @FocusState private var searching: Bool
    @State private var keyboardNavigation = false
    @AppStorage("mac.maskSensitive") private var maskSensitive = true
    @AppStorage("mac.maskCodes") private var maskCodes = false
    @Environment(\.colorScheme) private var scheme
    private var palette: MacPalette { MacPalette(scheme) }

    var body: some View {
        let detail = session.rows.first { $0.id == selectedID }
        return VStack(spacing: 0) {
            if pairing {
                HStack(spacing: 9) {
                    icon("chevron.left", "Back") { pairing = false }
                    Text("Scan pairing QR code").font(.system(size: 17, weight: .bold))
                    Spacer()
                    icon("xmark", "Close", action: close)
                }
                .padding(14)
                ScrollView {
                    MacPairingPanel(model: model, showInvitation: true)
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
                            .onDisappear { historyVisible = false }
                            .task(id: search) { [search] in await findMatches(for: search) }
                    }
                }
            }
        }
        .frame(width: 374, height: 568)
        .background(palette.surface)
        .foregroundStyle(palette.text)
        .focusEffectDisabled(!keyboardNavigation)
        .background(MacWorkspaceFocus(keyboardNavigation: $keyboardNavigation, handleKey: handleHistoryKey))
        .macFeedbackOverlay(pairing ? nil : model.macFeedback)
        .onReceive(model.$macHistoryRows) {
            session.update($0)
            search.revision += 1
        }
        .onExitCommand {
            if searching { searching = false }
            else if pairing { pairing = false }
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
                TextField("Search history…", text: $search.query)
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
                icon("qrcode.viewfinder", "Scan pairing QR code") { pairing = true }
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
                    ForEach(MacClipKind.allCases) { option in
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
                        if let id { reader.scrollTo(id) }
                    }
                    .onChange(of: pasteScrollRequest) {
                        if let id = rows.first?.id { reader.scrollTo(id, anchor: .top) }
                    }
                    .macClipboardToast(model.macClipboardToast)
            }
            MacClipComposer(model: model, compact: true)
        }
    }

    private func historyRows(_ rows: [Summary], highlighted: String?) -> some View {
        let preview = rows.first {
            $0.id == highlighted && !searching && MacMenuPreviewText.supports($0) &&
            !MacHistoryPrivacy.isMasked($0.name, sensitive: maskSensitive, codes: maskCodes, forDetail: false)
        }
        return ScrollView {
            if rows.isEmpty && (search.query.isEmpty || matches?.request.query == search.query) {
                Text(search.query.isEmpty && !pinnedOnly && kind == nil ? "No clipboard history" : "No matching items")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.line, style: StrokeStyle(dash: [4, 4])) }
                    .padding(14)
            } else if !search.query.isEmpty && matches?.request.query != search.query {
                ProgressView("Searching…").controlSize(.small).padding()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        VStack(spacing: 0) {
                            Button { copyAndClose(row) } label: { label(for: row, previewing: row.id == preview?.id) }
                                .buttonStyle(MacMenuRowStyle())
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
                                       scheme: scheme, maskSensitive: maskSensitive, maskCodes: maskCodes)
                            .id(preview.id)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private var connectionBar: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let nearby = model.macNearbyPeers
            let pauseUntil = model.macPauseUntil.flatMap { $0 > context.date ? $0 : nil }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    if model.peers.isEmpty {
                        Button { pairing = true } label: {
                            Label("Connect a device", systemImage: "qrcode.viewfinder")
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
                Spacer()
                Menu {
                    if pauseUntil == nil {
                        Button("Pause for 15 minutes") { model.setMacPaused(true) }
                    } else {
                        Button("Resume clipboard capture and sync") { model.setMacPaused(false) }
                    }
                    Button("Excluded apps", action: openPrivacy)
                } label: {
                    Label("Clipboard privacy", systemImage: pauseUntil == nil ? "hand.raised" : "pause.circle.fill")
                        .labelStyle(.iconOnly)
                }
                .fixedSize()
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 9)
    }

    func copyAndClose(_ row: Summary) {
        if copyItem?(row) ?? model.copy(row, showConfirmation: false) { showCopyConfirmation() }
        else { model.showMacFeedback(model.notice, at: selectedID == row.id ? "detail.copy" : "menu.row.\(row.id)") }
    }

    private func highlightedRow(in rows: [Summary]) -> Summary? {
        rows.first { $0.id == keyboardSelection } ?? (openedByShortcut || keyboardSelection != nil ? rows.first : nil)
    }

    private func handleHistoryKey(_ event: NSEvent, window: NSWindow) -> Bool {
        guard historyVisible, !pairing, selectedID == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let editor = window.firstResponder as? NSTextView
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            keyboardNavigation = false
            searching = true
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v" {
            guard !searching, editor?.isEditable != true else { return false }
            if !event.isARepeat, MacClipComposer.pasteClipboard(pasteboard, into: model) {
                search.query = ""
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
            keyboardSelection = highlightedRow(in: rows)?.id ?? rows.first?.id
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
            keyboardSelection = rows[next].id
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
        let found = matches?.request.query == search.query ? matches?.rows ?? [] : []
        let rows = search.query.isEmpty ? session.rows : found
        return rows
            .filter { (!pinnedOnly || $0.pinned) && (kind == nil || $0.macKind == kind) }
            .sorted { $0.historyRank > $1.historyRank }
    }

    private func findMatches(for request: MacHistorySearch) async {
        guard !Task.isCancelled, search == request else { return }
        guard !request.query.isEmpty, let root = model.library?.root else {
            matches = (request, [])
            return
        }
        do {
            let rows = try await Library.searchMacHistory(in: root, for: request.query)
            guard !Task.isCancelled, search == request else { return }
            matches = (request, session.ordered(rows))
        } catch {
            guard !Task.isCancelled, search == request else { return }
            matches = (request, [])
            model.showMacFeedback(error.localizedDescription, at: "menu.search")
        }
    }

    private func label(for row: Summary, previewing: Bool) -> some View {
        let masked = MacHistoryPrivacy.isMasked(row.name, sensitive: maskSensitive, codes: maskCodes, forDetail: false)
        return HStack(spacing: 9) {
            MacClipTile(row: row, imageLibrary: masked ? nil : model.library)
            Text(masked ? "••••••••" : row.name)
                .font(MacMenuPreviewText.titleFont(for: row))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .anchorPreference(key: MacMenuPreviewAnchors.self, value: .bounds) {
                    MacMenuPreviewAnchors(title: previewing ? $0 : nil)
                }
            MacClipStatus(row: row)
            if let date = row.macDisplayDate {
                Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .font(.system(size: 10))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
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
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || hovering ? MacPalette(scheme).raised : .clear)
            .onHover { hovering = $0 }
    }
}

@MainActor final class MacMenuController: NSObject, ObservableObject, NSWindowDelegate, NSPopoverDelegate {
    @Published var requestedPage: MacWorkspace.Page?
    private var status: NSStatusItem?
    private let popover = NSPopover()
    private var panel: NSPanel?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var copyToast: MacCopyToastPanel?
    private var copyToastTask: Task<Void, Never>?
    private var hotKey: EventHotKeyRef?
    private var registeredShortcut: (key: Int, modifiers: Int)?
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
        guard status == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "list.clipboard", accessibilityDescription: "ClipRelay")
        item.button?.target = self
        item.button?.action = #selector(statusPressed)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        status = item
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self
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

    func preferences(menuBarVisible: Bool, dockVisible: Bool, key: Int, modifiers: Int) {
        _ = registerShortcut(key: key, modifiers: modifiers)
        status?.isVisible = menuBarVisible || (!dockVisible && (registeredShortcut == nil || model?.doublePressNeedsPermission == true))
        let policy: NSApplication.ActivationPolicy = dockVisible ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    func registerShortcut(key: Int, modifiers: Int) -> Bool {
        if registeredShortcut?.key == key, registeredShortcut?.modifiers == modifiers {
            refreshDoublePressMonitoring()
            return true
        }
        guard let keyCode = UInt32(exactly: key), !MacMenuShortcut.systemReserves(key: key, modifiers: modifiers)
        else { return shortcutConflict() }
        let identifier = EventHotKeyID(signature: Self.hotKeySignature, id: hotKeyID == 1 ? 2 : 1)
        var replacement: EventHotKeyRef?
        if modifiers == MacMenuShortcut.doublePress {
            let result = RegisterEventHotKey(keyCode, 0, identifier, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &replacement)
            if result == eventHotKeyExistsErr { return shortcutConflict() }
            if let probe = replacement { UnregisterEventHotKey(probe) }
            replacement = nil
        } else {
            installShortcutHandler()
            guard handler != nil, let flags = UInt32(exactly: modifiers) else { return shortcutConflict() }
            let result = RegisterEventHotKey(keyCode, flags, identifier, GetApplicationEventTarget(),
                                             UInt32(kEventHotKeyExclusive), &replacement)
            guard result == noErr, replacement != nil else { return shortcutConflict() }
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = replacement
        hotKeyID = replacement == nil ? 0 : identifier.id
        registeredShortcut = (key, modifiers)
        model?.shortcutAvailable = true
        if modifiers == MacMenuShortcut.doublePress {
            doublePressMonitor.onTrigger = { [weak self] in
                guard let self, self.onRecordingShortcut == nil else { return }
                Task { @MainActor in
                    guard self.onRecordingShortcut == nil,
                          self.registeredShortcut?.key == key,
                          self.registeredShortcut?.modifiers == MacMenuShortcut.doublePress else { return }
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
        guard let shortcut = registeredShortcut, shortcut.modifiers == MacMenuShortcut.doublePress else { return }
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
        let menu = NSMenu()
        let open = NSMenuItem(
            title: ClipRelayPreferences.localized("Open ClipRelay"),
            action: #selector(showMain), keyEquivalent: ""
        )
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(withTitle: ClipRelayPreferences.localized("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        status.menu = menu
        status.button?.performClick(nil)
        status.menu = nil
    }

    @objc private func showMain() {
        showWorkspace(on: nil)
    }

    func showWorkspace(on page: MacWorkspace.Page?) {
        // Let AppKit finish dispatching the menu action before closing its host.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.close()
                self.requestedPage = page
                NSApp.activate()
                if let window = self.workspaceWindow, window.isVisible || window.isMiniaturized {
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                } else {
                    self.openMain()
                }
            }
        }
    }

    private func toggle(fromShortcut: Bool = false) {
        if popover.isShown || panel != nil {
            close()
            return
        }
        guard let model else { return }
        let content = MenuContent(model: model, openMain: showMain, openPrivacy: { [weak self] in self?.showWorkspace(on: .privacy) },
                                  close: close, showCopyConfirmation: showCopied, openedByShortcut: fromShortcut)
            .modifier(MacAppearance())
        if !fromShortcut, let status, status.isVisible, let button = status.button, button.window?.isVisible == true {
            popover.contentViewController = NSHostingController(rootView: content)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        } else if let screen = statusButton?.window?.screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let anchor = statusButtonFrame
            let x = min(max(frame.minX, (anchor?.midX ?? frame.maxX - 199) - 187), frame.maxX - 374)
            let y = max(frame.minY, min(frame.maxY, anchor?.minY ?? frame.maxY - 12) - 568)
            let rect = NSRect(x: x, y: y, width: 374, height: 568)
            let floating = MacMenuPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            floating.level = .popUpMenu
            floating.hasShadow = true
            floating.isOpaque = false
            floating.backgroundColor = .clear
            floating.delegate = self
            floating.contentViewController = NSHostingController(rootView: content.clipShape(RoundedRectangle(cornerRadius: 20)))
            panel = floating
            floating.makeKeyAndOrderFront(nil)
        }
        if popover.isShown || panel != nil { watchOutsideClicks() }
    }

    private func close() {
        stopWatchingOutsideClicks()
        popover.close()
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
            // A native submenu can extend outside the popover.
            guard RunLoop.current.currentMode != .eventTracking else { return event }
            let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            self?.closeIfOutside(location)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeIfOutside(NSEvent.mouseLocation) }
        }
    }

    private func closeIfOutside(_ location: NSPoint) {
        let menu = panel ?? (popover.isShown ? popover.contentViewController?.view.window : nil)
        if menu?.frame.contains(location) != true, statusButtonFrame?.contains(location) != true { close() }
    }

    private func stopWatchingOutsideClicks() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatchingOutsideClicks()
        popover.contentViewController = nil
    }

    private func showCopied() {
        let statusButton = status?.isVisible == true ? status?.button : nil
        let statusWindow = statusButton?.window
        let menuWindow = popover.contentViewController?.view.window ?? panel
        let screen = menuWindow?.screen ?? statusWindow?.screen ?? NSScreen.main
        let anchor = statusWindow.flatMap { window in
            statusButton.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        } ?? menuWindow?.frame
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

struct MacWorkspaceWindow: View {
    @ObservedObject var model: Model
    @ObservedObject var menu: MacMenuController
    @Environment(\.openWindow) private var openWindow
    @AppStorage("mac.showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("mac.showDockIcon") private var showDockIcon = true
    @AppStorage("mac.shortcutKeyCode") private var shortcutKey = MacMenuShortcut.defaultKeyCode
    @AppStorage("mac.shortcutModifiers") private var shortcutModifiers = MacMenuShortcut.defaultModifiers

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
                         key: shortcutKey, modifiers: shortcutModifiers)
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
