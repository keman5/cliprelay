#if os(macOS) && DEBUG
import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

enum MacViewCheck {
    private final class HiddenFocusWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        var presentedSheet: NSWindow?

        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            // Record the confirmation without showing a window during QA.
            presentedSheet = sheetWindow
        }
    }
    @MainActor static func run() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let model = Model()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try QA.testStorage(in: root.appendingPathComponent("storage"))
        try QA.testCloudConfiguration()
        try QA.testSyncSchedule()
        try QA.testSyncRequest()
        try QA.testAppearancePreferences()
        guard SourceDevice.allCases.allSatisfy({
            NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title) != nil
        }) else { throw RelayFailure.invalid }
        try checkHistorySourceIcons()
        try checkHistoryTypeFilter()
        try checkClipboard(model, in: root)
        try checkComposerPaste(in: root.appendingPathComponent("composer"))
        try checkAutomaticSync(model)
        try checkClipboardPause(in: root.appendingPathComponent("pause"))
        let toast = MacCopyToastPanel()
        guard !toast.canBecomeKey, !toast.canBecomeMain, toast.ignoresMouseEvents,
              !toast.isVisible, toast.frame.width > 0, toast.frame.height > 0 else { throw RelayFailure.invalid }
        try checkCopyConfirmation(model)
        try checkItemActions(in: root.appendingPathComponent("actions"))
        try checkCopyOrder(in: root.appendingPathComponent("copy-order"))
        try checkHistoryScroll(in: root.appendingPathComponent("scroll"))
        try checkLongHistorySearch(in: root.appendingPathComponent("long-search"))
        try checkExclusions()
        try checkSecureControlShortcut()
        let shortcuts = MacMenuController()
        let flags = cmdKey | optionKey | controlKey | shiftKey
        var occupied: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x51544352, id: 22)
        guard RegisterEventHotKey(UInt32(kVK_F18), UInt32(flags), id, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &occupied) == noErr, let occupied else { throw RelayFailure.invalid }
        defer { UnregisterEventHotKey(occupied) }
        guard shortcuts.registerShortcut(.init(key: kVK_F19, modifiers: flags)),
              !shortcuts.registerShortcut(.init(key: kVK_F18, modifiers: flags)),
              !shortcuts.registerShortcut(.init(key: kVK_Tab, modifiers: cmdKey)),
              shortcuts.registerShortcut(.init(key: kVK_F20, modifiers: flags)),
              shortcuts.registerShortcut(.init(key: kVK_F19, modifiers: flags))
        else { throw RelayFailure.invalid }
        print("PASS conflicting shortcut rejected and an available shortcut replaces the previous one")
        try checkDockVisibility(application, shortcuts: shortcuts, modifiers: flags)
        try checkMenuWorkspaceRouting(model)
        try checkSettings(in: root.appendingPathComponent("settings"))
        let size = NSSize(width: 980, height: 600)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        try checkMenuImage(in: root.appendingPathComponent("menu-image"), window: window)
        try checkMenuPanelArrow(model, in: window)
        try checkMenuResize(model, in: window)
        try checkCopyToastPlacement(model, in: window)
        try checkOperationNoticeLayout(model, in: window)
        try checkClipboardToast(model, in: window)
        try checkMenuKeyboardAndToast(in: root.appendingPathComponent("menu-keyboard"))
        try checkMenuPaste(in: root.appendingPathComponent("menu-paste"))
        for page in MacWorkspace.Page.allCases {
            try render(MacWorkspace(model: model, initialPage: page), size: size, in: window, name: String(describing: page))
        }
        try render(MacCopyToast(), size: NSSize(width: 180, height: 60), in: window, name: "copy-toast-dark")
        try render(MacCopyToast().environment(\.colorScheme, .light), size: NSSize(width: 180, height: 60), in: window, name: "copy-toast-light")
        try render(MenuContent(model: model), size: NSSize(width: 480, height: 540), in: window, name: "menu")
        let long = Clip.text(String(repeating: "A long clipboard entry for checking the preview scroll area.\n", count: 36))
        try model.library?.save(long, source: "TextEdit")
        model.reload()
        try render(MacWorkspace(model: model), size: NSSize(width: 860, height: 520), in: window, name: "history-long")
        try checkDetailHover(model, in: window)
        if let detail = try model.library?.history().first {
            try render(MacClipDetail(model: model, row: detail), size: NSSize(width: 374, height: 510), in: window, name: "menu-detail-long")
        }
        print("PASS hidden Mac workspace pages and menu layout")
        try checkWorkspaceFocus(model, size: size)
        try checkShortcutRecorder(size: size)
        try checkDeleteShortcut(model, size: size)
    }

    private static func checkHistorySourceIcons() throws {
        func row(_ source: String, _ device: SourceDevice? = nil, received: Bool? = true) -> Summary {
            Summary(id: UUID().uuidString, name: "QA text", kind: "Text", source: source, pinned: false,
                    received: received, sourceDevice: device)
        }
        let local = row("iPhone", received: false)
        let localWithDevice = row("TextEdit", SourceDevice.current, received: false)
        let mini = row("Desk computer", .macMini)
        let oldMini = row("Desk computer")
        let iPad = row("Office tablet", .iPad)
        let iPhone = row("QA iPhone 17")
        let book = row("QA MacBook Pro")
        let unnamed = row("Office device")
        let oldPhone = row("iPhone", received: nil)
        let unpairedLegacy = row("Other iPhone", received: nil)
        let paired = try Identity(secret: Data(repeating: 36, count: 32), name: "iPhone").peer
        let sources = MacHistorySources(rows: [local, mini, oldMini, iPad, iPhone, book, unnamed, oldPhone], peers: [paired])
        guard sources.source(for: local) == .thisMac,
              sources.source(for: oldPhone) == .peer("iPhone", nil),
              sources.source(for: unpairedLegacy) == .thisMac,
              oldPhone.sourceDevice == nil,
              sources.source(for: mini) == sources.source(for: oldMini),
              sources.source(for: mini) == .peer(mini.source, .macMini),
              sources.source(for: iPad) == .peer(iPad.source, .iPad),
              oldMini.sourceDevice == nil,
              sources.source(for: iPhone) == .peer(iPhone.source, nil),
              sources.source(for: book) == .peer(book.source, nil),
              sources.source(for: unnamed) == .peer(unnamed.source, nil),
              MacHistorySources.confirmedDevice(in: [mini]) == .macMini,
              MacHistorySources.confirmedDevice(in: [mini, oldMini]) == nil,
              MacHistorySources.confirmedDevice(in: [localWithDevice, local]) == nil,
              MacHistorySources.confirmedDevice(in: [unnamed]) == nil
        else { throw RelayFailure.invalid }
        print("PASS Mac history uses confirmed device types and keeps legacy peer grouping")
    }

    private static func checkHistoryTypeFilter() throws {
        let text = Summary(id: "text", name: "Meeting notes", kind: "Text", source: "Local", pinned: true)
        let link = Summary(id: "link", name: "https://example.com", kind: "Text", source: "Local", pinned: false)
        let code = Summary(id: "code", name: "let value = 42", kind: "Text", source: "Local", pinned: false)
        let rows = [text, link, code]
        func matched(_ kinds: Set<HistoryKind>, pinnedOnly: Bool = false) -> [String] {
            rows.filter { $0.matchesHistoryFilter(kinds: kinds, pinnedOnly: pinnedOnly) }.map(\.id)
        }
        guard matched([]) == ["text", "link", "code"],
              matched([], pinnedOnly: true) == ["text"],
              matched([.link]) == ["link"],
              matched([.link], pinnedOnly: true).isEmpty,
              matched([.text, .code]) == ["text", "code"],
              matched([.text, .code], pinnedOnly: true) == ["text"]
        else { throw RelayFailure.invalid }
        print("PASS history type selection combines with pinned-only filtering")
    }

    @MainActor private static func checkMenuImage(in root: URL, window: NSWindow) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference.key: false]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
        let library = try Library(root)
        let model = Model()
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 19, count: 32), name: "QA"))
        guard let fixture = CGContext(data: nil, width: 1000, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw RelayFailure.invalid }
        fixture.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
        fixture.fill(CGRect(x: 0, y: 0, width: 1000, height: 500))
        guard let image = fixture.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw RelayFailure.invalid }
        try library.save(Clip(name: "Preview.png", type: UTType.png.identifier, bytes: png), source: "QA")
        try library.save(.text("# Release notes\n\n**More text** beyond the compact row.\n\n" +
                               String(repeating: "- More clipboard content with room to wrap across the preview.\n", count: 40)), source: "QA")
        try library.save(.text("Text row"), source: "QA")
        model.reload()

        let size = NSSize(width: 374, height: 568)
        let host = NSHostingView(rootView: MenuContent(model: model))
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        for _ in 0..<10 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw RelayFailure.invalid }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let tileCenter = Int(33 * CGFloat(bitmap.pixelsWide) / size.width)
            let hasImage = (0..<bitmap.pixelsHigh).contains { y in
                guard let color = bitmap.colorAt(x: tileCenter, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return min(color.redComponent, color.blueComponent) - color.greenComponent > 0.5
            }
            if hasImage {
                print("PASS menu history renders the stored image thumbnail")
                try checkMenuPreviewSelection(model, size: size)
                try checkMenuImagePreview(image, in: window)
                try checkMenuTextPreview(in: window)
                return
            }
        }
        print("FAIL menu history does not show the stored image thumbnail")
        throw RelayFailure.invalid
    }

    @MainActor private static func checkMenuPreviewSelection(_ model: Model, size: NSSize) throws {
        let suite = "ClipRelay.MenuPreviewQA." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw RelayFailure.invalid }
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var host = NSHostingView(rootView: MenuContent(model: model).defaultAppStorage(defaults))
        window.contentView = host
        window.makeFirstResponder(window)

        func preview(in view: NSView) -> MacMenuPreviewContent? {
            if let anchor = view as? MacMenuPreviewAnchorView { return anchor.preview }
            return view.subviews.lazy.compactMap { preview(in: $0) }.first
        }
        func press(_ key: Int, modifiers: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) throws {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))
            else { throw RelayFailure.invalid }
            NSApp.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            host.layoutSubtreeIfNeeded()
        }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        try press(kVK_DownArrow)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        guard preview(in: host) == nil else { throw RelayFailure.invalid }
        try press(kVK_DownArrow)
        for _ in 0..<10 where preview(in: host) == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard case let .text(text)? = preview(in: host),
              String(text.characters).hasPrefix("Release notes\nMore text"),
              String(text.characters).contains("• More clipboard")
        else {
            print("FAIL arrow-key selection should render Markdown beyond the row title")
            throw RelayFailure.invalid
        }
        try press(kVK_DownArrow)
        for _ in 0..<10 where preview(in: host)?.imageSize == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard preview(in: host)?.imageSize?.width == 1000 else {
            print("FAIL arrow-key selection should load a larger image preview")
            throw RelayFailure.invalid
        }
        func pointerTracker(in view: NSView) -> MacMenuPointerExit.TrackingView? {
            if let tracker = view as? MacMenuPointerExit.TrackingView { return tracker }
            return view.subviews.lazy.compactMap { pointerTracker(in: $0) }.first
        }
        guard let tracker = pointerTracker(in: host),
              let area = tracker.trackingAreas.first,
              let exit = NSEvent.enterExitEvent(with: .mouseExited, location: NSPoint(x: -1, y: -1),
                  modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                  context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
        else { throw RelayFailure.invalid }
        (area.owner as? NSView)?.mouseExited(with: exit)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        host.layoutSubtreeIfNeeded()
        guard preview(in: host) == nil else { throw RelayFailure.invalid }
        try press(kVK_DownArrow)
        for _ in 0..<10 where preview(in: host)?.imageSize == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard preview(in: host)?.imageSize?.width == 1000 else {
            print("FAIL Down at the last row should restore its preview after the pointer leaves")
            throw RelayFailure.invalid
        }
        (area.owner as? NSView)?.mouseExited(with: exit)
        try press(kVK_UpArrow)
        for _ in 0..<10 where preview(in: host) == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard case .text? = preview(in: host) else { throw RelayFailure.invalid }
        try press(kVK_UpArrow)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        guard preview(in: host) == nil, !window.isVisible else { throw RelayFailure.invalid }
        print("PASS leaving the menu hides its preview and arrow keys restore it, including at the end of the list")

        try press(kVK_DownArrow)
        for _ in 0..<10 where preview(in: host) == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard case .text? = preview(in: host) else { throw RelayFailure.invalid }
        let responder = window.firstResponder
        try press(kVK_Option, modifiers: .option, type: .flagsChanged)
        try press(kVK_LeftArrow, modifiers: .option)
        try press(kVK_Option, type: .flagsChanged)
        guard case .text? = preview(in: host) else {
            print("FAIL Option combined with another key should keep the preview visible")
            throw RelayFailure.invalid
        }
        try press(kVK_Option, modifiers: .option, type: .flagsChanged)
        try press(kVK_Option, type: .flagsChanged)
        guard preview(in: host) == nil, window.firstResponder === responder else {
            print("FAIL tapping Option should hide the preview without moving focus")
            throw RelayFailure.invalid
        }
        try press(kVK_DownArrow)
        guard preview(in: host) == nil else { throw RelayFailure.invalid }

        host = NSHostingView(rootView: MenuContent(model: model, openedByShortcut: true).defaultAppStorage(defaults))
        window.contentView = host
        window.makeFirstResponder(window)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        try press(kVK_DownArrow)
        guard preview(in: host) == nil else {
            print("FAIL reopening the menu should keep previews hidden")
            throw RelayFailure.invalid
        }
        try press(kVK_RightOption, modifiers: .option, type: .flagsChanged)
        try press(kVK_RightOption, type: .flagsChanged)
        for _ in 0..<10 where preview(in: host) == nil {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            host.layoutSubtreeIfNeeded()
        }
        guard case .text? = preview(in: host) else {
            print("FAIL tapping right Option should show the selected entry's preview")
            throw RelayFailure.invalid
        }
        try press(kVK_Tab)
        guard case .text? = preview(in: host), defaults.bool(forKey: "mac.menuPreviewsEnabled") else {
            print("FAIL Tab should leave the saved preview setting enabled")
            throw RelayFailure.invalid
        }
        print("PASS either Option key toggles menu previews and remembers their visibility when reopened")
    }

    @MainActor private static func checkMenuImagePreview(_ image: CGImage, in window: NSWindow) throws {
        let screen = CGRect(x: -1600, y: 30, width: 1600, height: 860)
        let menu = CGRect(x: -990, y: 280, width: 374, height: 568)
        let roomOnBothSides = CGRect(x: -1700, y: 30, width: 1900, height: 860)
        let nearRightEdge = menu.offsetBy(dx: 600, dy: 0)
        let content = MacMenuPreviewContent.image(image)
        guard let top = MacMenuPreviewPlacement(menu: menu, rowY: 820, visibleFrame: roomOnBothSides, content: content),
              let bottom = MacMenuPreviewPlacement(menu: nearRightEdge, rowY: 68, visibleFrame: screen, content: content),
              top.frame.width == 684, bottom.frame.width == top.frame.width,
              top.frame.height < top.frame.width,
              top.frame.maxX - menu.minX == 15,
              bottom.frame.maxX - nearRightEdge.minX == 15,
              roomOnBothSides.contains(top.frame), screen.contains(bottom.frame),
              abs(top.frame.maxY - top.arrowY - 820) < 1,
              abs(bottom.frame.maxY - bottom.arrowY - 68) < 1
        else { throw RelayFailure.invalid }
        let narrowScreen = CGRect(x: 0, y: 0, width: 760, height: 640)
        let centeredMenu = CGRect(x: 230, y: 45, width: 374, height: 568)
        guard let compact = MacMenuPreviewPlacement(menu: centeredMenu, rowY: 350, visibleFrame: narrowScreen, content: content),
              compact.frame.width < top.frame.width,
              compact.frame.maxX - centeredMenu.minX == 15,
              compact.frame.minX == narrowScreen.minX + 10,
              narrowScreen.contains(compact.frame),
              MacMenuPreviewPlacement(menu: CGRect(x: 100, y: 100, width: 374, height: 568),
                                      rowY: 450, visibleFrame: CGRect(x: 0, y: 0, width: 1200, height: 800), content: content) == nil
        else { throw RelayFailure.invalid }
        try render(MacMenuPreviewBubble(content: content, position: top, scheme: .dark),
                   size: top.frame.size, in: window, name: "menu-image-left-dark")
        try render(MacMenuPreviewBubble(content: content, position: bottom, scheme: .light),
                   size: bottom.frame.size, in: window, name: "menu-image-left-light")
        print("PASS image previews stay left with the correct horizontal offset")
    }

    @MainActor private static func checkMenuPanelArrow(_ model: Model, in window: NSWindow) throws {
        let screen = CGRect(x: -1600, y: 30, width: 1600, height: 860)
        let anchors = [-1584.0, -800.0, -16.0].map { x in
            CGRect(x: x - 12, y: 890, width: 24, height: 24)
        }
        for anchor in anchors {
            let placement = MacMenuPanelPlacement(visibleFrame: screen, anchor: anchor)
            guard let arrowX = placement.arrowX,
                  placement.frame.minX + arrowX == anchor.midX,
                  placement.frame.maxY == anchor.minY,
                  placement.frame.height == MenuContent.size.height + MacMenuPanelPlacement.arrowHeight,
                  screen.contains(placement.frame) else { throw RelayFailure.invalid }
        }
        let unanchored = MacMenuPanelPlacement(visibleFrame: screen, anchor: nil)
        guard unanchored.arrowX == nil, unanchored.frame.size == MenuContent.size else { throw RelayFailure.invalid }
        let placement = MacMenuPanelPlacement(visibleFrame: screen, anchor: anchors[2])
        try render(MacMenuPanelContent(content: MenuContent(model: model), arrowX: placement.arrowX),
                   size: placement.frame.size, in: window, name: "menu-panel-arrow")
        print("PASS menu panel arrow tracks the icon center, including at the edges of a secondary display")
    }

    @MainActor private static func checkMenuResize(_ model: Model, in window: NSWindow) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference.key: false]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
        let screen = CGRect(x: -1600, y: 30, width: 1600, height: 860)
        let anchor = CGRect(x: -812, y: screen.maxY, width: 24, height: 24)
        let initial = MacMenuPanelPlacement(visibleFrame: screen, anchor: anchor)
        let root = MacMenuPanelContent(content: MenuContent(model: model, height: nil), arrowX: initial.arrowX) { height in
            let placement = MacMenuPanelPlacement(visibleFrame: screen, anchor: anchor, contentHeight: height)
            window.setFrame(placement.frame, display: false)
        }
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        window.contentViewController = host
        defer { window.contentViewController = nil }
        window.setFrame(initial.frame, display: false)
        host.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))

        func views(in view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { views(in: $0) }
        }
        let subviews = views(in: host.view)
        guard let handle = subviews.compactMap({ $0 as? MacMenuResizeHandle.HandleView }).first,
              let history = subviews.compactMap({ $0 as? NSScrollView }).max(by: { $0.frame.height < $1.frame.height }),
              handle.frame.height == 12, history.frame.height > 100 else {
            print("FAIL resize handle or history list did not lay out")
            throw RelayFailure.invalid
        }
        let initialListHeight = history.frame.height
        let handleCenter = NSPoint(x: handle.bounds.midX, y: handle.bounds.midY)
        guard host.view.hitTest(handle.convert(handleCenter, to: host.view.superview)) === handle else {
            print("FAIL bottom handle does not receive clicks")
            throw RelayFailure.invalid
        }
        let mouseStart = window.convertPoint(toScreen: handle.convert(handleCenter, to: nil))
        func event(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
            let point = window.convertPoint(fromScreen: NSPoint(x: mouseStart.x, y: mouseStart.y + offset))
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                clickCount: 1, pressure: 1) else { throw RelayFailure.invalid }
            return event
        }
        handle.mouseDown(with: try event(.leftMouseDown, offset: 0))
        handle.mouseDragged(with: try event(.leftMouseDragged, offset: -140))
        host.view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        guard window.frame.maxY == initial.frame.maxY, window.frame.height == initial.frame.height + 140,
              abs(history.frame.height - initialListHeight - 140) < 1 else {
            print("FAIL drag should grow the list with the panel · panel \(window.frame.height) · list \(history.frame.height)")
            throw RelayFailure.invalid
        }
        handle.mouseDragged(with: try event(.leftMouseDragged, offset: -1200))
        guard window.frame.minY == screen.minY else { throw RelayFailure.invalid }
        handle.mouseDragged(with: try event(.leftMouseDragged, offset: 1200))
        guard window.frame.height == MacMenuPanelPlacement.minimumContentHeight + MacMenuPanelPlacement.arrowHeight else {
            throw RelayFailure.invalid
        }
        handle.mouseUp(with: try event(.leftMouseUp, offset: 1200))
        print("PASS menu bottom drag resizes the history list within screen and minimum height bounds")
    }

    @MainActor private static func checkMenuTextPreview(in window: NSWindow) throws {
        func preview(_ clip: Clip, width: CGFloat = 240, hovering: Bool = false) -> AttributedString? {
            let row = Summary(id: clip.id.uuidString, name: clip.name, kind: clip.kind, source: "QA", pinned: false, type: clip.type)
            guard case let .text(text)? = MacMenuPreviewText.content(for: clip, row: row, titleWidth: width,
                                                                    maskSensitive: true, maskCodes: true, tint: .blue,
                                                                    includeUntruncatedText: hovering)
            else { return nil }
            return text
        }
        let plain = Clip.text("An ordinary string under eighty characters that is too wide for the row.")
        let sensitive = Clip.text(String(repeating: "Prefix ", count: 15) + " password: secret")
        let html = Clip(name: "HTML", type: UTType.html.identifier, bytes: Data("<h1>HTML title</h1><p><strong>Bold</strong> content</p>".utf8))
        let unicodeHTML = "<p><strong>随贴中文</strong> 🌏 &amp; café</p>"
        let fragment = Clip(name: "HTML fragment", type: UTType.html.identifier, bytes: Data(unicodeHTML.utf8))
        let document = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body>" + unicodeHTML + "</body></html>"
        let htmlFile = Clip(name: "test.html", type: UTType.html.identifier, bytes: Data(document.utf8), isFile: true)
        guard let utf16Data = unicodeHTML.data(using: .utf16) else { throw RelayFailure.invalid }
        let utf16HTML = Clip(name: "UTF-16 HTML", type: UTType.html.identifier, bytes: utf16Data)
        for clip in [fragment, htmlFile, utf16HTML] {
            let rendered = preview(clip)
            let renderedText = rendered.map { String($0.characters).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            guard renderedText == "随贴中文 🌏 & café",
                  rendered?.runs.first?.inlinePresentationIntent == .stronglyEmphasized else {
                print("FAIL menu preview HTML encoding · \(clip.name) · \(String(describing: renderedText))")
                throw RelayFailure.invalid
            }
        }
        let rtf = Clip(name: "RTF", type: UTType.rtf.identifier, bytes: Data(#"{\rtf1\ansi \b Rich text\b0  body}"#.utf8))
        let markdown = Clip(name: "note.md", type: UTType.plainText.identifier, bytes: Data("# File heading\n\n**Bold**".utf8), isFile: true)
        let long = Clip.text("Important clipboard text\n" + String(repeating: "More text wraps across the card to show more of the original clipboard item.\n", count: 100))
        let plainText = preview(plain, width: 90).map { String($0.characters) }
        let htmlText = preview(html).map { String($0.characters) }
        let rtfText = preview(rtf).map { String($0.characters) }
        let markdownText = preview(markdown).map { String($0.characters) }
        guard preview(.text("Short")) == nil, preview(sensitive) == nil,
              preview(.text("Short"), hovering: true).map({ String($0.characters) }) == "Short",
              preview(sensitive, hovering: true) == nil,
              plain.name == plain.text, plainText == plain.text, preview(plain, width: 1000) == nil,
              htmlText?.hasPrefix("HTML title") == true, htmlText?.contains("Bold content") == true,
              rtfText?.contains("Rich text body") == true,
              markdownText == "File heading\nBold",
              let text = preview(long), text.characters.last == "…"
        else {
            print("FAIL menu preview text formats, privacy, or truncation · HTML \(String(describing: htmlText)), RTF \(String(describing: rtfText)), Markdown \(String(describing: markdownText))")
            throw RelayFailure.invalid
        }
        print("PASS menu preview renders text, Markdown, HTML, and RTF and respects privacy")

        let menu = CGRect(x: 600, y: 100, width: 374, height: 568)
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 900)
        let rowY: CGFloat = 450
        let short = MacMenuPreviewContent.text(AttributedString("Short"))
        let wrapped = MacMenuPreviewContent.text(AttributedString("An ordinary string that wraps when the preview has less room."))
        let narrowMenu = menu.offsetBy(dx: -400, dy: 0)
        guard let single = MacMenuPreviewPlacement(menu: menu, rowY: rowY, visibleFrame: screen, content: short),
              let wide = MacMenuPreviewPlacement(menu: menu, rowY: rowY, visibleFrame: screen, content: wrapped),
              let narrow = MacMenuPreviewPlacement(menu: narrowMenu, rowY: rowY, visibleFrame: screen, content: wrapped),
              let capped = MacMenuPreviewPlacement(menu: menu, rowY: rowY, visibleFrame: screen, content: .text(text)),
              single.frame.height > 30, single.frame.height < 56,
              wide.frame.height == single.frame.height, wide.frame.width == 564,
              single.arrowY == single.frame.height / 2, single.frame.midY == rowY,
              narrow.frame.height > wide.frame.height, narrow.frame.width < wide.frame.width,
              capped.frame.height == 328,
              [single, wide, capped].allSatisfy({
                  $0.frame.maxX - menu.minX == 15 && screen.contains($0.frame)
              }),
              narrow.frame.maxX - narrowMenu.minX == 15, screen.contains(narrow.frame)
        else {
            print("FAIL menu text preview should fit one line, grow with wrapping and cap long content on the left")
            throw RelayFailure.invalid
        }
        try render(MacMenuPreviewBubble(content: short, position: single, scheme: .light),
                   size: single.frame.size, in: window, name: "menu-text-single-line")
        try render(MacMenuPreviewBubble(content: .text(text), position: capped, scheme: .dark),
                   size: capped.frame.size, in: window, name: "menu-text")
        print("PASS menu text previews fit one line, grow with wrapping and cap long content on the left")
    }

    @MainActor private static func checkClipboardToast(_ model: Model, in window: NSWindow) throws {
        let size = NSSize(width: 860, height: 520)
        let host = NSHostingView(rootView: MacHistory(model: model))
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        defer { model.macClipboardToast.dismiss() }

        func snapshot(_ rect: NSRect) throws -> Data {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { throw RelayFailure.invalid }
            host.cacheDisplay(in: rect, to: image)
            guard let data = image.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
            return data
        }
        let bottom = host.isFlipped ? size.height : 0
        let composer = NSRect(x: 0, y: host.isFlipped ? bottom - 36 : 0, width: 540, height: 36)
        let aboveComposer = NSRect(x: 225, y: host.isFlipped ? bottom - 146 : 56, width: 310, height: 90)
        let before = try (snapshot(composer), snapshot(aboveComposer))
        model.macClipboardToast.show("Saved 0 items\n\nExample.txt — Invalid data")
        let composerStable = try snapshot(composer) == before.0
        let toastVisible = try snapshot(aboveComposer) != before.1
        guard composerStable, toastVisible else {
            print("FAIL clipboard toast layout (composer stable: \(composerStable), toast visible: \(toastVisible))")
            throw RelayFailure.invalid
        }

        let state = MacClipboardToastState(duration: .milliseconds(200))
        let pointer = UUID()
        state.show("First report")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        state.setHovered(true, by: pointer)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.30))
        guard state.message == "First report" else { throw RelayFailure.invalid }
        state.show("New report")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.30))
        guard state.message == "New report" else { throw RelayFailure.invalid }
        state.setHovered(false, by: pointer)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))
        guard state.message == nil else { throw RelayFailure.invalid }
        print("PASS clipboard toast floats above the composer and pauses dismissal while hovered")
    }

    private static func checkSecureControlShortcut() throws {
        let left: CGEventFlags = [.maskControl, CGEventFlags(rawValue: 0x0001)]
        let right: CGEventFlags = [.maskControl, CGEventFlags(rawValue: 0x2000)]
        typealias Sample = (flags: CGEventFlags, keyDownCount: UInt32, time: TimeInterval)

        func triggers(_ key: Int, _ samples: [Sample]) -> [Int] {
            guard var gesture = MacSecureControlGesture(key: key) else { return [] }
            return samples.enumerated().compactMap { index, sample in
                gesture.receive(flags: sample.flags, keyDownCount: sample.keyDownCount, time: sample.time) ? index : nil
            }
        }

        let leftTaps: [Sample] = [([], 1, 0), (left, 1, 0.04), (left, 1, 0.06), ([], 1, 0.08),
                                  (left, 1, 0.16), ([], 1, 0.20), ([], 1, 0.24)]
        let rightTaps: [Sample] = [([], 1, 0), (right, 1, 0.04), ([], 1, 0.08), (right, 1, 0.16), ([], 1, 0.20)]
        let mixedSides: [Sample] = [([], 1, 0), (left, 1, 0.04), ([], 1, 0.08), (right, 1, 0.16), ([], 1, 0.20)]
        let chord: [Sample] = [([], 1, 0), (left, 1, 0.04), (left, 2, 0.06), ([], 2, 0.08),
                               (left, 2, 0.16), ([], 2, 0.20)]
        let withShift: [Sample] = [([], 1, 0), (left, 1, 0.04), (left.union(.maskShift), 1, 0.06),
                                   (left, 1, 0.08), ([], 1, 0.10), (left, 1, 0.16), ([], 1, 0.20)]
        let overlapping: [Sample] = [([], 1, 0), (left, 1, 0.04), (left.union(right), 1, 0.06),
                                     (left, 1, 0.08), ([], 1, 0.10), (left, 1, 0.16), ([], 1, 0.20)]
        let alreadyHeld: [Sample] = [(left, 1, 0), ([], 1, 0.04), (left, 1, 0.08), ([], 1, 0.12)]
        let longHold: [Sample] = [([], 1, 0), (left, 1, 0.02), ([], 1, 0.48), (left, 1, 0.54), ([], 1, 0.58)]
        let slowTaps: [Sample] = [([], 1, 0), (left, 1, 0.02), ([], 1, 0.04), (left, 1, 0.48), ([], 1, 0.52)]
        guard triggers(kVK_Control, leftTaps) == [5], triggers(kVK_RightControl, rightTaps) == [4],
              triggers(kVK_Control, rightTaps).isEmpty, triggers(kVK_Control, mixedSides).isEmpty,
              triggers(kVK_Control, chord).isEmpty, triggers(kVK_Control, withShift).isEmpty,
              triggers(kVK_Control, overlapping).isEmpty, triggers(kVK_Control, alreadyHeld).isEmpty,
              triggers(kVK_Control, longHold).isEmpty, triggers(kVK_Control, slowTaps).isEmpty else {
            throw RelayFailure.invalid
        }
        print("PASS Secure Input Control shortcut recognizes two clean taps and rejects chords, mixed sides, and long presses")
    }

    @MainActor private static func checkShortcutRecorder(size: NSSize) throws {
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let recorder = MacShortcutRecorder.CaptureView()
        window.contentView = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView?.addSubview(recorder)
        var recorded: MacMenuShortcut?
        recorder.cancel = { [weak recorder] in recorder?.setRecording(false) }
        recorder.record = { [weak recorder] shortcut in
            recorded = shortcut
            recorder?.setRecording(false)
        }

        var timestamp: TimeInterval = 0
        func press(_ character: String, key: Int, modifiers: NSEvent.ModifierFlags = [],
                   type: NSEvent.EventType = .keyDown) throws {
            timestamp += 0.06
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: timestamp, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(key)) else {
                throw RelayFailure.invalid
            }
            NSApp.sendEvent(event)
        }

        recorder.setRecording(true)
        guard window.firstResponder === recorder else { throw RelayFailure.invalid }
        try press("r", key: kVK_ANSI_R)
        guard recorded == nil else { throw RelayFailure.invalid }
        try press("r", key: kVK_ANSI_R, modifiers: [.command, .shift])
        guard recorded == .init(key: kVK_ANSI_R, modifiers: cmdKey | shiftKey),
              window.firstResponder !== recorder else {
            print("FAIL shortcut recorder should capture a command key equivalent")
            throw RelayFailure.invalid
        }
        recorded = nil
        recorder.setRecording(true)
        try press("\u{1b}", key: kVK_Escape)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.9))
        guard recorded == nil, window.firstResponder !== recorder, !window.isVisible else { throw RelayFailure.invalid }
        for key in [kVK_Control, kVK_RightControl, kVK_ANSI_R, kVK_DownArrow, kVK_Escape] {
            recorded = nil
            recorder.setRecording(true)
            for _ in 0..<2 {
                if key == kVK_Control || key == kVK_RightControl {
                    try press("", key: key, modifiers: .control, type: .flagsChanged)
                    try press("", key: key, type: .flagsChanged)
                } else {
                    try press("", key: key)
                    try press("", key: key, type: .keyUp)
                }
            }
            guard recorded?.key == key, recorded?.isDoublePress == true else {
                print("FAIL shortcut recorder did not capture double press for \(key)")
                throw RelayFailure.invalid
            }
        }
        print("PASS shortcut recorder captures combinations, left/right Control and other double-press keys, and Escape can cancel")
    }

    @MainActor private static func checkMenuKeyboardAndToast(in root: URL) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference.key: false]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
        let model = Model()
        let library = try Library(root)
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 22, count: 32), name: "QA"))
        try library.saveCopies((0..<24).map { .text("Menu keyboard fixture \($0)") }, source: "QA")
        model.reload()
        let size = NSSize(width: 374, height: 568)
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        guard model.macHistoryRows.count >= 2 else { throw RelayFailure.invalid }
        let rows = model.macHistoryRows.sorted { $0.historyRank > $1.historyRank }
        var copied: [String] = []
        var confirmations = 0
        var closed = false
        let host = NSHostingView(rootView: MenuContent(model: model, close: { closed = true }, showCopyConfirmation: { confirmations += 1 },
                                                       openedByShortcut: true, copyItem: { copied.append($0.id); return true }))
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        window.makeFirstResponder(window)
        func press(_ key: Int, characters: String = "", modifiers: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(key)) else {
                throw RelayFailure.invalid
            }
            NSApp.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        }
        for key in [kVK_Return, kVK_DownArrow, kVK_Return, kVK_UpArrow, kVK_Return] { try press(key) }
        guard copied == [rows[0].id, rows[1].id, rows[0].id], confirmations == 3 else {
            print("FAIL menu keyboard opening, row movement or Return (\(copied.count) copies, \(confirmations) confirmations)")
            throw RelayFailure.invalid
        }
        try press(kVK_ANSI_F, characters: "f", modifiers: .command)
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else {
            print("FAIL Command-F should focus menu search")
            throw RelayFailure.invalid
        }
        try press(kVK_DownArrow)
        try press(kVK_Return, characters: "\r")
        guard copied.count == 3 else { throw RelayFailure.invalid }
        try press(kVK_Escape, characters: "\u{1b}")
        guard !closed, window.firstResponder === window else {
            print("FAIL Escape should return from search to the menu list")
            throw RelayFailure.invalid
        }
        for key in [kVK_DownArrow, kVK_Return, kVK_UpArrow, kVK_Return] { try press(key) }
        guard copied.suffix(2) == [rows[1].id, rows[0].id], confirmations == 5 else {
            print("FAIL menu arrow keys and Return should work after leaving search")
            throw RelayFailure.invalid
        }
        func snapshot(_ rect: NSRect) throws -> Data {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.09))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { throw RelayFailure.invalid }
            host.cacheDisplay(in: rect, to: bitmap)
            guard let bytes = bitmap.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
            return bytes
        }
        let composer = NSRect(x: 0, y: host.isFlipped ? size.height - 36 : 0, width: size.width, height: 36)
        let list = NSRect(x: 55, y: host.isFlipped ? size.height - 145 : 56, width: 310, height: 89)
        let before = try (snapshot(composer), snapshot(list))
        defer { model.macClipboardToast.dismiss() }
        model.macClipboardToast.show("Saved 0 items\n\nExample.txt — Invalid data")
        guard try snapshot(composer) == before.0, try snapshot(list) != before.1 else {
            print("FAIL menu toast should float above the composer")
            throw RelayFailure.invalid
        }
        print("PASS menu Command-F focuses search, Escape returns to the list, and arrow keys and Return copy the selected row")
        model.macClipboardToast.dismiss()

        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }
        guard let scroll = scrollViews(in: host).max(by: { $0.frame.height < $1.frame.height }),
              let document = scroll.documentView else { throw RelayFailure.invalid }
        let rowHeight = document.frame.height / CGFloat(rows.count)
        let firstScroll = Int(scroll.contentView.bounds.height / rowHeight) - 3
        let top = scroll.contentView.bounds.minY
        guard firstScroll > 1 else { throw RelayFailure.invalid }
        for _ in 1..<firstScroll { try press(kVK_DownArrow) }
        guard abs(scroll.contentView.bounds.minY - top) < 1 else { throw RelayFailure.invalid }
        try press(kVK_DownArrow)
        guard scroll.contentView.bounds.minY > top else {
            print("FAIL Down Arrow should scroll as the selection enters the last three visible rows")
            throw RelayFailure.invalid
        }
        for _ in firstScroll..<(rows.count - 1) { try press(kVK_DownArrow) }
        let bottom = scroll.contentView.bounds.minY
        let firstFullyVisibleRow = Int(ceil((bottom - 0.5) / rowHeight))
        let firstUpScroll = firstFullyVisibleRow + 2
        for _ in (firstUpScroll + 1)..<(rows.count - 1) { try press(kVK_UpArrow) }
        guard abs(scroll.contentView.bounds.minY - bottom) < 1 else { throw RelayFailure.invalid }
        try press(kVK_UpArrow)
        guard scroll.contentView.bounds.minY < bottom else {
            print("FAIL Up Arrow should scroll as the selection enters the first three visible rows")
            throw RelayFailure.invalid
        }
        try press(kVK_Return)
        guard copied.last == rows[firstUpScroll].id else { throw RelayFailure.invalid }
        print("PASS menu keyboard scrolls three rows ahead in both directions")

        try press(kVK_ANSI_F, characters: "f", modifiers: .command)
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              let match = rows.first(where: { $0.name == "Menu keyboard fixture 19" }) else {
            throw RelayFailure.invalid
        }
        editor.insertText("fixture 19", replacementRange: editor.selectedRange())
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        try press(kVK_Escape, characters: "\u{1b}")
        try press(kVK_Return)
        guard copied.last == match.id else {
            print("FAIL menu search did not select the matching row")
            throw RelayFailure.invalid
        }

        let replacement = Clip.text("New fixture 19")
        try library.deleteClips([match.id])
        try library.save(replacement, source: "QA")
        model.reload()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        try press(kVK_Return)
        guard copied.last == replacement.id.uuidString else {
            print("FAIL menu search did not refresh results for the same query")
            throw RelayFailure.invalid
        }
        print("PASS menu search filters keyboard actions and refreshes the active query")
    }

    @MainActor private static func checkDockVisibility(_ application: NSApplication, shortcuts: MacMenuController,
                                                       modifiers: Int) throws {
        defer { application.setActivationPolicy(.prohibited) }
        shortcuts.preferences(menuBarVisible: true, dockVisible: false, shortcut: .init(key: kVK_F19, modifiers: modifiers))
        guard application.activationPolicy() == .accessory, !application.isActive else { throw RelayFailure.invalid }
        shortcuts.preferences(menuBarVisible: true, dockVisible: true, shortcut: .init(key: kVK_F19, modifiers: modifiers))
        guard application.activationPolicy() == .regular, !application.isActive else { throw RelayFailure.invalid }
        print("PASS Dock visibility switches without activating the app")
    }

    @MainActor private static func checkMenuWorkspaceRouting(_ model: Model) throws {
        final class WorkspaceWindow: NSWindow {
            var shown = true
            var presented = false
            override var isVisible: Bool { shown }
            override func makeKeyAndOrderFront(_ sender: Any?) { presented = true }
        }

        let menu = MacMenuController()
        var openedPages: [MacWorkspace.Page?] = []
        menu.configure(model: model) { [weak menu] in openedPages.append(menu?.requestedPage) }
        var completionSawWindow = false
        menu.showWorkspace(on: .privacy) { completionSawWindow = openedPages == [.privacy] }
        guard openedPages.isEmpty else { throw RelayFailure.invalid }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        guard openedPages == [.privacy], completionSawWindow else { throw RelayFailure.invalid }

        let statusMenu = menu.makeStatusMenu()
        let expectedItems: [(String, MacWorkspace.Page?)] = [
            ("Open ClipRelay", nil), ("Settings", .general),
            ("Devices & Pairing", .devices), ("Privacy & Security", .privacy)
        ]
        guard statusMenu.items.count == expectedItems.count + 2,
              statusMenu.items[expectedItems.count].isSeparatorItem,
              statusMenu.items.last?.title == ClipRelayPreferences.localized("Quit")
        else { throw RelayFailure.invalid }

        let window = WorkspaceWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        menu.workspaceWindow = window
        for (item, expected) in zip(statusMenu.items, expectedItems) {
            window.presented = false
            guard item.title == ClipRelayPreferences.localized(expected.0),
                  let action = item.action, NSApp.sendAction(action, to: item.target, from: item)
            else { throw RelayFailure.invalid }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            guard window.presented, menu.requestedPage == expected.1, openedPages == [.privacy], !NSApp.isActive
            else { throw RelayFailure.invalid }
        }

        window.shown = false
        window.presented = false
        menu.showWorkspace(on: .privacy)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        guard window.presented, menu.requestedPage == .privacy, openedPages == [.privacy, .privacy], !NSApp.isActive
        else { throw RelayFailure.invalid }
        print("PASS status menu routes Settings, Devices & Pairing, and Privacy & Security to the workspace")
    }

    private static func checkLongHistorySearch(in root: URL) throws {
        let library = try Library(root)
        let prefix = String(repeating: "Lorem ipsum mixed English and 中文测试文字. ", count: 1_200)
        let clips = (0..<1_000).map { index in
            Clip.text(prefix + String(index) + (index == 144 ? " UniqueEnglishNeedle 唯一中文关键词" : ""))
        }
        try library.saveCopies(clips, source: "Search QA")
        let matchingID = clips[144].id.uuidString
        guard try library.history().count == 1_000 else { throw RelayFailure.invalid }
        for query in ["uniqueenglishneedle", "唯一中文关键词", "absentneedle"] {
            let start = ContinuousClock.now
            let results = try library.history(search: query)
            let expected = query == "absentneedle" ? [] : [matchingID]
            guard results.map(\.id) == expected else { throw RelayFailure.invalid }
            print("PASS 1,000 × \(prefix.utf8.count)-byte history search (\(query)) in \(start.duration(to: .now))")
        }
    }

    @MainActor private static func checkDetailHover(_ model: Model, in window: NSWindow) throws {
        let size = NSSize(width: 860, height: 520)
        window.setContentSize(size)
        window.acceptsMouseMovedEvents = true
        let host = NSHostingView(rootView: MacWorkspace(model: model))
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        host.layoutSubtreeIfNeeded()

        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }

        let detail = scrollViews(in: host).first { $0.convert($0.bounds, to: host).minX > 540 }
        guard let detail else {
            print("FAIL detail scroll view not found")
            throw RelayFailure.invalid
        }
        detail.scrollerStyle = .overlay
        host.layoutSubtreeIfNeeded()
        let initialFrame = detail.convert(detail.bounds, to: host)
        let previewWidth = detail.contentView.bounds.width
        detail.scrollerStyle = .legacy
        host.layoutSubtreeIfNeeded()
        guard detail.contentView.bounds.width == previewWidth,
              let document = detail.documentView, document.frame.height > initialFrame.height else {
            print("FAIL long detail text should keep its width with either scrollbar style")
            throw RelayFailure.invalid
        }
        detail.contentView.scroll(to: CGPoint(x: 0, y: 100))
        detail.reflectScrolledClipView(detail.contentView)
        let initialContent = detail.contentView.bounds
        guard initialContent.minY > 0 else {
            print("FAIL long detail text should still scroll")
            throw RelayFailure.invalid
        }
        model.reload()
        let positions = [(320, 400), (570, 420), (795, 350), (845, 300), (686, 80), (215, 240)]
        for (x, y) in positions + positions {
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: x, y: y), modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else {
                throw RelayFailure.invalid
            }
            window.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            host.layoutSubtreeIfNeeded()
            guard detail.convert(detail.bounds, to: host) == initialFrame,
                  detail.contentView.bounds == initialContent, !window.isVisible else {
                print("FAIL detail preview changed its position while moving the pointer")
                throw RelayFailure.invalid
            }
        }
        print("PASS Mac detail preview keeps its width and scroll position during pointer movement and history refresh")
    }

    @MainActor private static func checkMenuPaste(in root: URL) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference.key: false]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
        let model = Model()
        let library = try Library(root)
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 21, count: 32), name: "QA"))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let size = NSSize(width: 374, height: 568)
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MenuContent(model: model, pasteboard: pasteboard))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))

        func press(_ character: String, key: Int, modifiers: NSEvent.ModifierFlags = .command) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: UInt16(key))
            else { throw RelayFailure.invalid }
            NSApp.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
        }

        let text = "Pasted from the menu"
        guard window.makeFirstResponder(window), pasteboard.setString(text, forType: .string) else {
            throw RelayFailure.invalid
        }
        try press("v", key: kVK_ANSI_V)
        guard model.macHistoryRows.first?.name == text, window.firstResponder === window else {
            print("FAIL Command-V should add an item directly to the menu history without focusing a control")
            throw RelayFailure.invalid
        }
        pasteboard.clearContents()
        guard pasteboard.setString("Search-only paste", forType: .string) else { throw RelayFailure.invalid }
        try press("f", key: kVK_ANSI_F)
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { throw RelayFailure.invalid }
        try press("v", key: kVK_ANSI_V)
        guard try library.history().map(\.name) == [text], window.firstResponder === editor, !window.isVisible else {
            print("FAIL Command-V should leave history alone while menu search is focused")
            throw RelayFailure.invalid
        }
        print("PASS menu Command-V adds to history only outside text editing")
    }

    @MainActor private static func checkComposerPaste(in root: URL) throws {
        let model = Model()
        let library = try Library(root)
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 9, count: 32), name: "QA"))
        let size = NSSize(width: 500, height: 140)
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MacClipComposer(model: model))
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))

        func textView(in view: NSView) -> NSTextView? {
            (view as? NSTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        guard let editor = textView(in: host), window.makeFirstResponder(editor) else {
            print("FAIL composer editor unavailable for paste")
            throw RelayFailure.invalid
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let image = NSPasteboardItem()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let png = bitmap.representation(using: .png, properties: [:]),
              let jpeg = bitmap.representation(using: .jpeg, properties: [:]) else { throw RelayFailure.invalid }
        image.setData(png, forType: .png)
        guard pasteboard.writeObjects([image]), editor.readSelection(from: pasteboard) else {
            print("FAIL composer rejects image-only paste")
            throw RelayFailure.invalid
        }
        let photo = NSPasteboardItem()
        photo.setData(jpeg, forType: .init(UTType.jpeg.identifier))
        pasteboard.clearContents()
        guard pasteboard.writeObjects([photo]), editor.readSelection(from: pasteboard) else {
            print("FAIL composer rejects a JPEG with no plain text fallback")
            throw RelayFailure.invalid
        }

        let file = root.appendingPathComponent("composer-file.pdf")
        let fileData = Data("%PDF-composer".utf8)
        try fileData.write(to: file)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL]), editor.readSelection(from: pasteboard) else {
            print("FAIL composer rejects a Finder file")
            throw RelayFailure.invalid
        }
        let rich = NSPasteboardItem()
        let rtf = Data("{\\rtf1\\ansi \\b Composer rich text}".utf8)
        rich.setData(rtf, forType: .rtf)
        rich.setString("Composer rich text", forType: .string)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([rich]), editor.readSelection(from: pasteboard) else { throw RelayFailure.invalid }
        pasteboard.clearContents()
        guard pasteboard.setString("Composer plain text", forType: .string), editor.readSelection(from: pasteboard),
              editor.string == "Composer plain text", try library.history(search: "composer-file").isEmpty else {
            print("FAIL paste should preserve the editable text and wait for submission")
            throw RelayFailure.invalid
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        let previousRows = Set(try library.history().map(\.id))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let submitted = try library.history().filter { !previousRows.contains($0.id) }.map { try library.clip($0.id) }
        guard submitted.count == 5,
              submitted.contains(where: { $0.kind == "Image" && $0.bytes == png }),
              submitted.contains(where: { $0.kind == "Image" && $0.bytes == jpeg }),
              submitted.contains(where: { $0.kind == "File" && $0.bytes == fileData }),
              submitted.contains(where: { $0.kind == "Rich text" && $0.bytes == rtf }),
              submitted.contains(where: { $0.kind == "Text" && $0.text == "Composer plain text" }) else {
            print("FAIL Return should save the original image, file, rich text and plain text")
            throw RelayFailure.invalid
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        guard editor.string.isEmpty, window.firstResponder === window, !window.isVisible else {
            print("FAIL submission should clear the draft and Escape should release composer focus")
            throw RelayFailure.invalid
        }
        print("PASS Mac composer pastes and saves images, Finder files, rich text and editable plain text")
    }

    @MainActor private static func checkCopyToastPlacement(_ model: Model, in window: NSWindow) throws {
        let target = "device.fingerprint.test"
        let size = NSSize(width: 400, height: 300)
        let host = NSHostingView(rootView: Color.clear
            .overlay(alignment: .topLeading) {
                Color.clear.frame(width: 160, height: 30)
                    .macFeedbackTarget(target)
                    .padding(.leading, 100)
                    .padding(.top, 80)
            }
            .macFeedbackOverlay(model.macFeedback, copyConfirmation: model.macCopyConfirmation))
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        let nearItem = NSRect(x: 100, y: 135, width: 170, height: 53)
        let windowTop = NSRect(x: 0, y: 250, width: 400, height: 50)

        func snapshot(_ rect: NSRect) throws -> Data {
            guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { throw RelayFailure.invalid }
            host.cacheDisplay(in: rect, to: image)
            guard let data = image.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
            return data
        }

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        let before = try snapshot(nearItem)
        let topBefore = try snapshot(windowTop)
        model.macCopy(at: target) {}
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        guard try snapshot(nearItem) != before, try snapshot(windowTop) == topBefore, !window.isVisible else {
            print("FAIL copy toast should appear next to its target")
            throw RelayFailure.invalid
        }
        print("PASS copy toast renders next to its target")
    }

    @MainActor private static func checkCopyConfirmation(_ model: Model) throws {
        let target = "detail.copy"
        defer { model.showMacFeedback("", at: target) }
        var confirmations: [String] = []
        let subscription = model.macCopyConfirmation.sink { confirmations.append($0) }
        defer { subscription.cancel() }
        model.macCopy(at: target) {}
        guard confirmations == [target], model.macFeedback == nil else { throw RelayFailure.invalid }
        model.macCopy(at: target) {}
        model.macCopy(at: target) { throw RelayFailure.unavailable }
        guard confirmations == [target, target], model.macFeedback?.target == target,
              model.macFeedback?.message == RelayFailure.unavailable.localizedDescription else { throw RelayFailure.invalid }
        print("PASS Mac copy success requests the shared toast and failure stays by its button")
    }

    @MainActor private static func checkOperationNoticeLayout(_ model: Model, in window: NSWindow) throws {
        let target = "settings.testRelay"
        defer { model.showMacFeedback("", at: target) }
        let size = NSSize(width: 860, height: 520)
        let host = NSHostingView(rootView: MacWorkspace(model: model, initialPage: .sync)
            .environment(\.colorScheme, .dark))
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)

        func snapshot(_ name: String) throws -> (image: Data, bottom: Data) {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            host.layoutSubtreeIfNeeded()
            func capture(_ rect: NSRect) throws -> Data {
                guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { throw RelayFailure.invalid }
                host.cacheDisplay(in: rect, to: image)
                guard let data = image.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
                return data
            }
            let image = try capture(host.bounds)
            if let directory = ProcessInfo.processInfo.environment["CLIPRELAY_QA_IMAGES"] {
                try image.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
            let bottom = try capture(NSRect(x: 0, y: 0, width: size.width, height: 20))
            return (image, bottom)
        }

        let before = try snapshot("relay-before")
        model.showMacFeedback("Relay connection is healthy · 20 ms", at: target)
        let success = try snapshot("relay-success")
        model.macOperation(at: target) { throw RelayFailure.unavailable }
        let failure = try snapshot("relay-failure")
        guard model.macFeedback?.target == target, model.macFeedback?.message == RelayFailure.unavailable.localizedDescription,
              before.image != success.image, success.image != failure.image,
              before.bottom == success.bottom, before.bottom == failure.bottom, window.contentView?.frame.size == size else {
            print("FAIL relay feedback should appear by its button without changing the bottom of the workspace")
            throw RelayFailure.invalid
        }
        print("PASS relay success and failure render without moving the workspace")
    }

    @MainActor private static func checkAutomaticSync(_ model: Model) throws {
        guard let library = model.library, let peer = model.peers.first else { throw RelayFailure.invalid }
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let previous = defaults.volatileDomain(forName: domain)
        defer { defaults.setVolatileDomain(previous, forName: domain) }
        var overrides = previous
        overrides[ClipRelayPreferences.macAutoSend.key] = false
        defaults.setVolatileDomain(overrides, forName: domain)
        try model.save([.text("Local only")])
        guard try library.deliveries.sharedSends(peer).isEmpty else { throw RelayFailure.invalid }

        overrides[ClipRelayPreferences.macAutoSend.key] = true
        defaults.setVolatileDomain(overrides, forName: domain)
        let outgoing = Clip.text("Sync to paired devices")
        try model.save([outgoing])
        guard try library.deliveries.sharedSends(peer) == [outgoing.id.uuidString] else { throw RelayFailure.invalid }
        print("PASS Mac automatic sync queues items only when enabled")
    }

    @MainActor private static func checkClipboardPause(in root: URL) throws {
        let suite = "cliprelay.qa.pause.\(UUID())"
        guard let settings = UserDefaults(suiteName: suite) else { throw RelayFailure.invalid }
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set(true, forKey: ClipRelayPreferences.macAutoSend.key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let library = try Library(root)
        let local = try Identity(secret: Data(repeating: 71, count: 32), name: "Mac")
        let peer = try Identity(secret: Data(repeating: 72, count: 32), name: "Peer").peer
        try library.devices.pair(peer)
        settings.set("LAN", forKey: "mac.lastTransferRoute")
        let model = Model(clipboardSettings: settings)
        guard model.lastTransferRoute == "LAN" else { throw RelayFailure.invalid }
        model.transfer = Exchange(library, local)
        let prior = Clip.text("Already waiting")
        try model.save([prior])
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(15 * 60)
        model.setMacPaused(true, in: board, at: start)
        board.clearContents()
        guard board.setString("Copied during pause", forType: .string),
              model.macPauseUntil == end,
              model.newClipboardVersion(in: board, at: start.addingTimeInterval(1)) == nil
        else { throw RelayFailure.invalid }
        try model.recordClipboardCopies(in: board, source: "QA", sendToPeers: true)
        let manual = Clip.text("Manually added during pause")
        try model.save([manual])
        guard try library.history().count == 2,
              try library.deliveries.sharedSends(peer) == [prior.id.uuidString]
        else { throw RelayFailure.invalid }

        model.recordTransfer(.cloud)
        let restarted = Model(clipboardSettings: settings)
        guard restarted.lastTransferRoute == "Cloud", restarted.macNearbyPeers.isEmpty else { throw RelayFailure.invalid }
        restarted.transfer = model.transfer
        guard restarted.macPauseUntil == end,
              restarted.newClipboardVersion(in: board, at: end) == nil,
              restarted.macPauseUntil == nil,
              restarted.newClipboardVersion(in: board, at: end) == nil
        else { throw RelayFailure.invalid }

        board.clearContents()
        guard board.setString("Copied after pause", forType: .string),
              restarted.newClipboardVersion(in: board, at: end) == board.changeCount
        else { throw RelayFailure.invalid }
        try restarted.recordClipboardCopies(in: board, source: "QA", sendToPeers: true)
        guard try library.history().count == 3,
              try library.deliveries.sharedSends(peer).count == 2
        else { throw RelayFailure.invalid }
        print("PASS 15-minute clipboard pause persists across restart and skips paused copies")
    }

    @MainActor private static func checkWorkspaceFocus(_ model: Model, size: NSSize) throws {
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MacWorkspace(model: model))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Simulate AppKit selecting a key view while the window opens, without
        // making the test window visible or activating the app.
        let control = NSButton(title: "Focus probe", target: nil, action: nil)
        host.addSubview(control)
        window.initialFirstResponder = control
        guard window.makeFirstResponder(control), window.firstResponder === control else {
            throw RelayFailure.invalid
        }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        guard !window.isVisible, window.firstResponder === window else {
            print("FAIL workspace should open without a focused control")
            throw RelayFailure.invalid
        }

        func press(_ key: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { throw RelayFailure.invalid }
            NSApp.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        // Verify forward navigation both on opening and after Escape.
        for _ in 0..<2 {
            try press("\t", code: 48)
            guard window.firstResponder === control else {
                print("FAIL Tab should enter the window's key-view loop")
                throw RelayFailure.invalid
            }
            try press("\u{1b}", code: 53)
            guard window.firstResponder === window else {
                print("FAIL Escape should release keyboard focus")
                throw RelayFailure.invalid
            }
        }
        print("PASS Mac workspace opens without focus, Tab enters focus, and Escape clears it")
    }

    @MainActor private static func checkDeleteShortcut(_ model: Model, size: NSSize) throws {
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                       styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MacWorkspace(model: model))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        guard let library = model.library, let row = try library.history().first,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
                                           isARepeat: false, keyCode: 51) else { throw RelayFailure.invalid }
        let editor = NSTextView()
        host.addSubview(editor)
        guard window.makeFirstResponder(editor) else { throw RelayFailure.invalid }
        NSApp.sendEvent(event)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        guard window.presentedSheet == nil else {
            print("FAIL Delete should leave the history alone while editing text")
            throw RelayFailure.invalid
        }
        guard window.makeFirstResponder(window) else { throw RelayFailure.invalid }
        NSApp.sendEvent(event)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        guard window.presentedSheet != nil, try library.clip(row.id).id.uuidString == row.id else {
            print("FAIL Delete should request confirmation for the selected item before deleting it")
            throw RelayFailure.invalid
        }
        print("PASS Delete opens history confirmation without deleting and leaves text editing alone")
    }

    @MainActor private static func render<V: View>(_ view: V, size: NSSize, in window: NSWindow, name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.colorScheme, .dark))
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(size)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard !window.isVisible, host.fittingSize.width > 0, host.fittingSize.height > 0 else {
            throw RelayFailure.invalid
        }
        if let directory = ProcessInfo.processInfo.environment["CLIPRELAY_QA_IMAGES"] {
            let target = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw RelayFailure.invalid }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
            try png.write(to: target)
        }
    }

    private static func checkItemActions(in root: URL) throws {
        let library = try Library(root)
        let first = Clip.text(String(repeating: "a", count: 85) + " full text match")
        let second = Clip.text("Keep me")
        let ids = try library.saveCopies([first, second], source: "Local")
        guard try library.history(search: "full text match").map(\.id) == [first.id.uuidString] else {
            throw RelayFailure.invalid
        }
        try library.setPinned(ids)
        try library.setBurn(first.id.uuidString, true)
        do {
            try library.useClip(first.id.uuidString) { _ in throw RelayFailure.unavailable }
            throw RelayFailure.invalid
        } catch RelayFailure.unavailable {}
        guard try library.history().allSatisfy(\.pinned) else { throw RelayFailure.invalid }
        try library.useClip(first.id.uuidString) { clip in
            guard clip.bytes == first.bytes else { throw RelayFailure.invalid }
        }
        guard try library.history().map(\.id) == [second.id.uuidString] else { throw RelayFailure.invalid }
        try library.setExpiry(second.id.uuidString, after: 300, now: Date.now.addingTimeInterval(-600))
        guard try library.history().isEmpty else { throw RelayFailure.invalid }
        print("PASS full-text search, bulk pin, burn after successful copy, and local expiry")
    }

    @MainActor private static func checkHistoryScroll(in root: URL) throws {
        let model = Model()
        let library = try Library(root)
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 18, count: 32), name: "Scroll QA"))
        let clips = (0..<300).map { Clip.text("Scroll history fixture \($0)") }
        try library.saveCopies(clips, source: "Scroll QA")
        model.reload()
        let size = NSSize(width: 670, height: 510)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MacHistory(model: model))
        window.contentView = host
        func settle() {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.06))
            host.layoutSubtreeIfNeeded()
        }
        func historyScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.convert(scroll.bounds, to: host).minX < 30 { return scroll }
            return view.subviews.lazy.compactMap { historyScroll(in: $0) }.first
        }
        settle()
        guard let scroll = historyScroll(in: host), let document = scroll.documentView else { throw RelayFailure.invalid }
        for index in [35, 275, 70, 295] {
            let maximum = document.frame.height - scroll.contentView.bounds.height
            scroll.contentView.scroll(to: CGPoint(x: 0, y: min(CGFloat(index * 58), maximum)))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
            let offset = scroll.contentView.bounds.minY
            model.reload()
            settle()
            guard offset > 1_740, scroll.contentView.bounds.minY == offset else {
                print("FAIL history moved on refresh at row \(index): \(offset) → \(scroll.contentView.bounds.minY)")
                throw RelayFailure.invalid
            }
        }
        let offset = scroll.contentView.bounds.minY
        try library.save(.text("New item during scroll"), source: "Scroll QA")
        model.reload()
        settle()
        guard abs(scroll.contentView.bounds.minY - offset) <= 60 else {
            print("FAIL incoming item moved history away from its visible rows")
            throw RelayFailure.invalid
        }
        func scrollBy(_ delta: CGFloat) {
            let clip = scroll.contentView
            let destination = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta))
            clip.scroll(to: destination.origin)
            scroll.reflectScrolledClipView(clip)
        }
        for _ in 0..<3 {
            for _ in 0..<10 { scrollBy(-2_000) }
            settle()
            guard abs(scroll.contentView.bounds.minY) < 1 else {
                print("FAIL fast upward scroll stopped short of the top: \(scroll.contentView.bounds.minY)")
                throw RelayFailure.invalid
            }
            scrollBy(180)
            settle()
            guard scroll.contentView.bounds.minY > 0 else {
                print("FAIL history stayed stuck at the top after reversing direction")
                throw RelayFailure.invalid
            }
        }
        print("PASS Mac history crossed 30 rows and reached the bottom through refreshes and an incoming item")
        print("PASS fast upward scroll reaches the top and reverses immediately")
    }

    @MainActor private static func checkCopyOrder(in root: URL) throws {
        let library = try Library(root)
        let first = Clip.text("First")
        let second = Clip.text("Second")
        let third = Clip.text("Third")
        let png = Summary(id: "image", name: "Screenshot", kind: "Image", source: "Local", pinned: false,
                          type: UTType.png.identifier)
        let rtf = Summary(id: "rich", name: "Formatted text", kind: "Rich text", source: "Local", pinned: false,
                          type: UTType.rtf.identifier)
        guard png.macFormat == "PNG", rtf.macFormat == "RTF" else { throw RelayFailure.invalid }
        _ = try library.saveCopies([first, second], source: "Local")
        let history = MacHistorySession()
        history.update(try library.history())
        let initialDate = history.rows.last?.macDisplayDate
        try library.useClip(first.id.uuidString) { _ in }
        history.update(try library.history())
        let stored = try Library(root).history()
        guard history.rows.map(\.id) == [second, first].map({ $0.id.uuidString }),
              history.rows.last?.macDisplayDate == initialDate,
              history.rows.last?.lastCopied == nil,
              stored.first?.id == first.id.uuidString, stored.first?.lastCopied != nil else {
            print("FAIL copying changed the visible history order or timestamp")
            throw RelayFailure.invalid
        }
        let reopened = MacHistorySession()
        reopened.update(stored)
        guard reopened.rows.first?.id == first.id.uuidString,
              reopened.rows.first?.lastCopied == stored.first?.lastCopied else { throw RelayFailure.invalid }
        _ = try library.saveCopies([third], source: "Local")
        try library.useClip(first.id.uuidString) { _ in }
        history.update(try library.history())
        guard history.rows.map(\.id) == [third, second, first].map({ $0.id.uuidString }) else { throw RelayFailure.invalid }
        _ = try library.saveCopies([first], source: "TextEdit")
        history.update(try library.history())
        guard history.rows.map(\.id) == [third, second, first].map({ $0.id.uuidString }),
              try history.ordered(library.history(search: "First")).first?.macDisplayDate == initialDate else {
            throw RelayFailure.invalid
        }
        try library.pin(first.id.uuidString)
        history.update(try library.history())
        guard history.rows.first?.id == first.id.uuidString, history.rows.first?.pinned == true else { throw RelayFailure.invalid }
        print("PASS copy order and timestamps stay stable until reopening, including search results")
    }

    private static func checkExclusions() throws {
        let defaults = ClipboardExclusions.ids(saved: nil, legacy: "org.example.notes, org.example.notes")
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let withTextEdit = ClipboardExclusions.adding([textEdit, textEdit], to: defaults)
        guard ClipboardExclusions.contains("com.apple.keychainaccess", in: defaults),
              ClipboardExclusions.contains("com.lunabee.sg.onesafemac", in: defaults),
              ClipboardExclusions.contains("com.agilebits.onepassword7", in: defaults),
              withTextEdit.count == defaults.count + 1,
              ClipboardExclusions.contains("com.apple.TextEdit", in: withTextEdit),
              defaults.filter({ $0 == "org.example.notes" }).count == 1,
              ClipboardExclusions.ids(saved: "", legacy: "org.example.notes").isEmpty,
              ClipboardExclusions.ids(saved: "com.apple.passwords", legacy: nil) == ["com.apple.passwords"] else {
            throw RelayFailure.invalid
        }
        print("PASS clipboard exclusion defaults, migration and removal")
    }

    @MainActor private static func checkClipboard(_ model: Model, in root: URL) throws {
        let library = try Library(root)
        let peer = try Identity(secret: Data(repeating: 2, count: 32), name: "Peer").peer
        try library.devices.pair(peer)
        model.transfer = Exchange(library, try Identity(secret: Data(repeating: 1, count: 32), name: "QA"))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let file = root.appendingPathComponent("notes.txt")
        let pdf = root.appendingPathComponent("example.pdf")
        let text = Data("Text fixture".utf8)
        try text.write(to: file)
        try Data("%PDF-fixture".utf8).write(to: pdf)
        let oversized = root.appendingPathComponent("oversized.bin")
        FileManager.default.createFile(atPath: oversized.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(Clip.limit + 1))
        try handle.close()
        guard pasteboard.writeObjects([file as NSURL, oversized as NSURL, pdf as NSURL]) else { throw RelayFailure.invalid }
        let partial = try clipboardClips(in: pasteboard)
        guard partial.clips.map(\.name) == ["notes.txt", "example.pdf"],
              partial.failures.count == 1,
              partial.failures.first?.contains("oversized.bin") == true else { throw RelayFailure.invalid }
        let saved = partial.save { clip in
            if clip.name == "example.pdf" { throw RelayFailure.storage }
        }
        guard saved.clips.map(\.name) == ["notes.txt"], saved.failures.count == 2,
              saved.report("Saved %lld items").contains("example.pdf") else { throw RelayFailure.invalid }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL, pdf as NSURL]) else { throw RelayFailure.invalid }
        try model.recordClipboardCopies(in: pasteboard, source: "QA")
        guard model.macHistoryRows.count == 2, model.macHistoryRows.allSatisfy({ $0.kind == "File" }),
              let note = model.macHistoryRows.first(where: { $0.name == "notes.txt" }),
              let document = model.macHistoryRows.first(where: { $0.name == "example.pdf" }),
              ClipAttachment(try library.clip(note.id)).byteCount == text.count,
              ClipAttachment(try library.clip(document.id)).symbol == "doc.richtext"
        else { throw RelayFailure.invalid }

        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        image.setColor(.systemBlue, atX: 0, y: 0)
        guard let png = image.representation(using: .png, properties: [:]) else { throw RelayFailure.invalid }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString("Image source", forType: .string)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw RelayFailure.invalid }
        try model.recordClipboardCopies(in: pasteboard, source: "QA")
        guard let imageRow = model.macHistoryRows.first, imageRow.kind == "Image" else { throw RelayFailure.invalid }
        let attachment = ClipAttachment(try library.clip(imageRow.id))
        guard attachment.thumbnail?.width == 4, attachment.byteCount == png.count,
              try library.deliveries.sharedSends(peer).isEmpty else { throw RelayFailure.invalid }

        let privateItem = NSPasteboardItem()
        privateItem.setString("Private", forType: .string)
        privateItem.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL, privateItem]),
              (try? model.recordClipboardCopies(in: pasteboard, source: "QA")) == nil,
              model.macHistoryRows.count == 3 else { throw RelayFailure.invalid }

        func captureText(_ value: String) throws {
            pasteboard.clearContents()
            guard pasteboard.setString(value, forType: .string) else { throw RelayFailure.invalid }
            try model.recordClipboardCopies(in: pasteboard, source: "QA")
        }
        try captureText("Keep one copy")
        guard let original = model.macHistoryRows.first else { throw RelayFailure.invalid }
        try captureText("Newer copy")
        try library.pin(original.id)
        model.reload()
        let movesWhenPinned = model.macHistoryRows.first?.id == original.id && model.macHistoryRows.first?.pinned == true
        try captureText("Keep one copy")
        let matches = model.macHistoryRows.filter { $0.name == "Keep one copy" }
        guard matches.map(\.id) == [original.id], matches.first?.pinned == true,
              try library.deliveries.sharedSends(peer).isEmpty else {
            print("FAIL copying identical content must reuse its pinned history entry without queuing a delivery")
            throw RelayFailure.invalid
        }
        guard movesWhenPinned else {
            print("FAIL pinned items must appear before newer unpinned items")
            throw RelayFailure.invalid
        }
        try library.pin(original.id)
        model.reload()
        guard model.macHistoryRows.first?.id == original.id, model.macHistoryRows.first?.pinned == false else {
            print("FAIL recopying must refresh the item's recency after unpinning")
            throw RelayFailure.invalid
        }
        print("PASS duplicate clipboard copies, pin ordering and local capture without a send queue")
    }
    private static func checkSettings(in root: URL) throws {
        let library = try Library(root)
        let peer = try Identity(secret: Data(repeating: 8, count: 32), name: "Settings peer").peer
        try library.devices.pair(peer)
        guard let paired = try library.devices.pairingDate(peer),
              abs(paired.timeIntervalSinceNow) < 5 else { throw RelayFailure.invalid }

        let defaults = UserDefaults.standard
        let key = ClipRelayPreferences.historyRetentionKey
        let domain = UserDefaults.argumentDomain
        let previous = defaults.volatileDomain(forName: domain)
        defer { defaults.setVolatileDomain(previous, forName: domain) }
        var overrides = previous
        overrides[key] = 0
        defaults.setVolatileDomain(overrides, forName: domain)
        var old = Clip.text("Old item")
        old.date = Date.now.addingTimeInterval(-172_800)
        var pinned = Clip.text("Old pinned item")
        pinned.date = old.date
        let fresh = Clip.text("Fresh item")
        try library.saveCopies([old, pinned, fresh], source: "QA", mode: .sendToPeers)
        try library.pin(pinned.id.uuidString)
        overrides[key] = 24
        defaults.setVolatileDomain(overrides, forName: domain)
        let ids = try Set(library.history().map(\.id))
        guard ids == [pinned.id.uuidString, fresh.id.uuidString],
              try Set(library.deliveries.sharedSends(peer)) == ids else { throw RelayFailure.invalid }

        let receipt = TerminalReceipt(id: UUID(), clip: fresh.id, digest: "qa")
        let wire = Data([1, 2, 3])
        let before = try library.usage()
        try library.receive(fresh, source: "QA", receipt: (receipt, peer, wire))
        let queued = try library.usage()
        guard queued.jobs == before.jobs + 1, queued.queuedBytes == before.queuedBytes + Int64(wire.count)
        else { throw RelayFailure.invalid }
        library.clearReadCache()
        guard try library.historyPage().count == ids.count else { throw RelayFailure.invalid }
        let emoji = String(repeating: "👨‍👩‍👧‍👦", count: 80)
        let unicodeClip = Clip.text(emoji)
        try unicodeClip.validate()
        guard unicodeClip.text == emoji, unicodeClip.name.utf8.count <= 512 else { throw RelayFailure.invalid }
        let filename = String(repeating: "a", count: 130) + ".txt"
        let url = root.appendingPathComponent(filename)
        try wire.write(to: url)
        guard try fileClip(url).name == filename else { throw RelayFailure.invalid }
        do { _ = try fileClip(root); throw RelayFailure.invalid }
        catch RelayFailure.unsupportedFile {}
        try library.clearHistory()
        guard try library.history().isEmpty, try library.deliveries.sharedSends(peer).isEmpty,
              try library.usage().jobs == 0, try library.deliveries.terminalReceipts(to: peer).isEmpty,
              try library.devices.pairingDate(peer) == paired else { throw RelayFailure.invalid }
        try library.unpair(peer)
        guard try library.devices.pairingDate(peer) == nil,
              HistoryPrivacy.masksDetail("验证码：432198", codes: true),
              HistoryPrivacy.masksSummary("密码：example", sensitive: true, codes: false),
              HistoryPrivacy.masksSummary("验证码：432198", sensitive: true, codes: false),
              !HistoryPrivacy.masksDetail("验证码：432198", codes: false),
              !HistoryPrivacy.masksDetail("密码：example", codes: true),
              !HistoryPrivacy.masksSummary("ordinary clipboard text", sensitive: true, codes: true)
        else { throw RelayFailure.invalid }
        print("PASS Mac pairing dates, history retention, wipe and masking")
    }

}
#endif
