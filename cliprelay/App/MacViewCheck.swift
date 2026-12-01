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
        try QA.testHistoryDuplicates(in: root.appendingPathComponent("duplicates"))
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
        let shortcuts = MacMenuController()
        let flags = cmdKey | optionKey | controlKey | shiftKey
        var occupied: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x51544352, id: 22)
        guard RegisterEventHotKey(UInt32(kVK_F18), UInt32(flags), id, GetApplicationEventTarget(),
                                  UInt32(kEventHotKeyExclusive), &occupied) == noErr, let occupied else { throw RelayFailure.invalid }
        defer { UnregisterEventHotKey(occupied) }
        guard shortcuts.registerShortcut(key: kVK_F19, modifiers: flags),
              !shortcuts.registerShortcut(key: kVK_F18, modifiers: flags),
              !shortcuts.registerShortcut(key: kVK_Tab, modifiers: cmdKey),
              shortcuts.registerShortcut(key: kVK_F20, modifiers: flags),
              shortcuts.registerShortcut(key: kVK_F19, modifiers: flags)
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
        try checkCopyToastPlacement(model, in: window)
        try checkOperationNoticeLayout(model, in: window)
        try checkClipboardToast(model, in: window)
        try checkMenuKeyboardAndToast(model)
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
        if let detail = try model.library?.macHistory().first {
            try render(MacClipDetail(model: model, row: detail), size: NSSize(width: 374, height: 510), in: window, name: "menu-detail-long")
        }
        print("PASS hidden Mac workspace pages and menu layout")
        try checkWorkspaceFocus(model, size: size)
        try checkShortcutRecorder(size: size)
        try checkDeleteShortcut(model, size: size)
    }

    @MainActor private static func checkMenuImage(in root: URL, window: NSWindow) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference: false]) { _, new in new },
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
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: MenuContent(model: model))
        window.contentView = host
        window.makeFirstResponder(window)

        func preview(in view: NSView) -> MacMenuPreviewContent? {
            if let anchor = view as? MacMenuPreviewAnchorView { return anchor.preview }
            return view.subviews.lazy.compactMap { preview(in: $0) }.first
        }
        func press(_ key: Int) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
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
        try press(kVK_UpArrow)
        try press(kVK_UpArrow)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        guard preview(in: host) == nil, !window.isVisible else { throw RelayFailure.invalid }
        print("PASS arrow keys switch between Markdown and a larger image and clear the preview on a short row")
    }

    @MainActor private static func checkMenuImagePreview(_ image: CGImage, in window: NSWindow) throws {
        let screen = CGRect(x: -1600, y: 30, width: 1600, height: 860)
        let menu = CGRect(x: -1220, y: 280, width: 374, height: 568)
        let nearRightEdge = menu.offsetBy(dx: 820, dy: 0)
        let imageSize = CGSize(width: image.width, height: image.height)
        guard let right = MacMenuPreviewPlacement(menu: menu, rowY: 820, visibleFrame: screen, imageSize: imageSize),
              let left = MacMenuPreviewPlacement(menu: nearRightEdge, rowY: 68, visibleFrame: screen, imageSize: imageSize),
              right.arrowOnLeft, !left.arrowOnLeft,
              right.frame.width == 684, left.frame.width == right.frame.width,
              right.frame.height < right.frame.width,
              right.frame.minX >= menu.maxX, left.frame.maxX <= nearRightEdge.minX,
              screen.contains(right.frame), screen.contains(left.frame),
              abs(right.frame.maxY - right.arrowY - 820) < 1,
              abs(left.frame.maxY - left.arrowY - 68) < 1
        else { throw RelayFailure.invalid }
        let narrowScreen = CGRect(x: 0, y: 0, width: 760, height: 640)
        let centeredMenu = CGRect(x: 230, y: 45, width: 374, height: 568)
        guard let compact = MacMenuPreviewPlacement(menu: centeredMenu, rowY: 350, visibleFrame: narrowScreen, imageSize: imageSize),
              !compact.arrowOnLeft, compact.frame.width < right.frame.width,
              narrowScreen.contains(compact.frame)
        else { throw RelayFailure.invalid }
        try render(MacMenuPreviewBubble(content: .image(image), position: right, scheme: .dark),
                   size: right.frame.size, in: window, name: "menu-image-right")
        try render(MacMenuPreviewBubble(content: .image(image), position: left, scheme: .light),
                   size: left.frame.size, in: window, name: "menu-image-left")
        print("PASS menu image preview prefers the right, flips left, and fits the visible display")
    }

    @MainActor private static func checkMenuTextPreview(in window: NSWindow) throws {
        func preview(_ clip: Clip, width: CGFloat = 240) -> AttributedString? {
            let row = Summary(id: clip.id.uuidString, name: clip.name, kind: clip.kind, source: "QA", pinned: false, type: clip.type)
            guard case let .text(text)? = MacMenuPreviewText.content(for: clip, row: row, titleWidth: width,
                                                                    maskSensitive: true, maskCodes: true, tint: .blue)
            else { return nil }
            return text
        }
        let plain = Clip.text("An ordinary string under eighty characters that is too wide for the row.")
        let sensitive = Clip.text(String(repeating: "Prefix ", count: 15) + " password: secret")
        let html = Clip(name: "HTML", type: UTType.html.identifier, bytes: Data("<h1>HTML title</h1><p><strong>Bold</strong> content</p>".utf8))
        let rtf = Clip(name: "RTF", type: UTType.rtf.identifier, bytes: Data(#"{\rtf1\ansi \b Rich text\b0  body}"#.utf8))
        let markdown = Clip(name: "note.md", type: UTType.plainText.identifier, bytes: Data("# File heading\n\n**Bold**".utf8), isFile: true)
        let long = Clip.text("Important clipboard text\n" + String(repeating: "More text wraps across the card to show more of the original clipboard item.\n", count: 100))
        let plainText = preview(plain, width: 90).map { String($0.characters) }
        let htmlText = preview(html).map { String($0.characters) }
        let rtfText = preview(rtf).map { String($0.characters) }
        let markdownText = preview(markdown).map { String($0.characters) }
        guard preview(.text("Short")) == nil, preview(sensitive) == nil,
              plain.name == plain.text, plainText == plain.text, preview(plain, width: 1000) == nil,
              htmlText?.hasPrefix("HTML title") == true, htmlText?.contains("Bold content") == true,
              rtfText?.contains("Rich text body") == true,
              markdownText == "File heading\nBold",
              let text = preview(long), text.characters.last == "…",
              let placement = MacMenuPreviewPlacement(menu: CGRect(x: 40, y: 100, width: 374, height: 568), rowY: 450,
                                                       visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), imageSize: nil),
              placement.frame.width == 564
        else {
            print("FAIL menu preview text formats, privacy, or truncation · HTML \(String(describing: htmlText)), RTF \(String(describing: rtfText)), Markdown \(String(describing: markdownText))")
            throw RelayFailure.invalid
        }
        try render(MacMenuPreviewBubble(content: .text(text), position: placement, scheme: .dark),
                   size: placement.frame.size, in: window, name: "menu-text")
        print("PASS menu preview renders text, Markdown, HTML, and RTF and respects privacy")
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

    @MainActor private static func checkShortcutRecorder(size: NSSize) throws {
        let window = HiddenFocusWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let recorder = MacShortcutRecorder.CaptureView()
        window.contentView = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView?.addSubview(recorder)
        var recorded: (Int, Int)?
        recorder.cancel = { [weak recorder] in recorder?.setRecording(false) }
        recorder.record = { [weak recorder] key, flags in
            recorded = (key, flags)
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
        guard recorded?.0 == kVK_ANSI_R, recorded?.1 == cmdKey | shiftKey,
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
            guard recorded?.0 == key, recorded?.1 == MacMenuShortcut.doublePress else {
                print("FAIL shortcut recorder did not capture double press for \(key)")
                throw RelayFailure.invalid
            }
        }
        print("PASS shortcut recorder captures combinations, left/right Control and other double-press keys, and Escape can cancel")
    }

    @MainActor private static func checkMenuKeyboardAndToast(_ model: Model) throws {
        let defaults = UserDefaults.standard
        let oldArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference: false]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(oldArguments, forName: UserDefaults.argumentDomain) }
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
    }

    @MainActor private static func checkDockVisibility(_ application: NSApplication, shortcuts: MacMenuController,
                                                       modifiers: Int) throws {
        defer { application.setActivationPolicy(.prohibited) }
        shortcuts.preferences(menuBarVisible: true, dockVisible: false, key: kVK_F19, modifiers: modifiers)
        guard application.activationPolicy() == .accessory, !application.isActive else { throw RelayFailure.invalid }
        shortcuts.preferences(menuBarVisible: true, dockVisible: true, key: kVK_F19, modifiers: modifiers)
        guard application.activationPolicy() == .regular, !application.isActive else { throw RelayFailure.invalid }
        print("PASS Dock visibility switches without activating the app")
    }

    @MainActor private static func checkMenuWorkspaceRouting(_ model: Model) throws {
        final class WorkspaceWindow: NSWindow {
            var presented = false
            override var isVisible: Bool { true }
            override func makeKeyAndOrderFront(_ sender: Any?) { presented = true }
        }

        let menu = MacMenuController()
        var openedPages: [MacWorkspace.Page?] = []
        menu.configure(model: model) { [weak menu] in openedPages.append(menu?.requestedPage) }
        menu.showWorkspace(on: .privacy)
        guard openedPages.isEmpty else { throw RelayFailure.invalid }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        guard openedPages == [.privacy] else { throw RelayFailure.invalid }

        let window = WorkspaceWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        menu.workspaceWindow = window
        menu.showWorkspace(on: nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        guard window.presented, menu.requestedPage == nil, openedPages == [.privacy], !NSApp.isActive
        else { throw RelayFailure.invalid }
        print("PASS menu routes Excluded apps to Privacy & Security and reuses an open workspace")
    }

    private static func checkLongHistorySearch(in root: URL) throws {
        let library = try Library(root)
        let prefix = String(repeating: "Lorem ipsum mixed English and 中文测试文字. ", count: 1_200)
        let clips = (0..<1_000).map { index in
            Clip.text(prefix + String(index) + (index == 144 ? " UniqueEnglishNeedle 唯一中文关键词" : ""))
        }
        try library.saveCopies(clips, source: "Search QA")
        let matchingID = clips[144].id.uuidString
        guard try library.macHistory().count == 1_000 else { throw RelayFailure.invalid }
        for query in ["uniqueenglishneedle", "唯一中文关键词", "absentneedle"] {
            let start = ContinuousClock.now
            let results = try library.macHistory(search: query)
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
        defaults.setVolatileDomain(oldArguments.merging([MacHistoryAuthentication.preference: false]) { _, new in new },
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
        guard try library.macHistory().map(\.name) == [text], window.firstResponder === editor, !window.isVisible else {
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
              editor.string == "Composer plain text", try library.macHistory(search: "composer-file").isEmpty else {
            print("FAIL paste should preserve the editable text and wait for submission")
            throw RelayFailure.invalid
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        let previousRows = Set(try library.macHistory().map(\.id))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let submitted = try library.macHistory().filter { !previousRows.contains($0.id) }.map { try library.clip($0.id) }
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
        overrides["clipboard.sendAutomatically"] = false
        defaults.setVolatileDomain(overrides, forName: domain)
        try model.save([.text("Local only")])
        guard try library.sharedSends(peer).isEmpty else { throw RelayFailure.invalid }

        overrides["clipboard.sendAutomatically"] = true
        defaults.setVolatileDomain(overrides, forName: domain)
        let outgoing = Clip.text("Sync to paired devices")
        try model.save([outgoing])
        guard try library.sharedSends(peer) == [outgoing.id.uuidString] else { throw RelayFailure.invalid }
        print("PASS Mac automatic sync queues items only when enabled")
    }

    @MainActor private static func checkClipboardPause(in root: URL) throws {
        let suite = "cliprelay.qa.pause.\(UUID())"
        guard let settings = UserDefaults(suiteName: suite) else { throw RelayFailure.invalid }
        defer { settings.removePersistentDomain(forName: suite) }
        settings.set(true, forKey: "clipboard.sendAutomatically")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let library = try Library(root)
        let local = try Identity(secret: Data(repeating: 71, count: 32), name: "Mac")
        let peer = try Identity(secret: Data(repeating: 72, count: 32), name: "Peer").peer
        try library.pair(peer)
        let model = Model(clipboardSettings: settings)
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
        guard try library.recordCount(kind: "") == 2,
              try library.sharedSends(peer) == [prior.id.uuidString]
        else { throw RelayFailure.invalid }

        model.recordTransfer("Cloud")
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
        guard try library.recordCount(kind: "") == 3,
              try library.sharedSends(peer).count == 2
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
        guard let library = model.library, let row = try library.macHistory().first,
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
        guard try library.macHistory(search: "full text match").map(\.id) == [first.id.uuidString] else {
            throw RelayFailure.invalid
        }
        try library.setPinned(ids)
        try library.setBurn(first.id.uuidString, true)
        do {
            try library.useClip(first.id.uuidString) { _ in throw RelayFailure.unavailable }
            throw RelayFailure.invalid
        } catch RelayFailure.unavailable {}
        guard try library.macHistory().allSatisfy(\.pinned) else { throw RelayFailure.invalid }
        try library.useClip(first.id.uuidString) { clip in
            guard clip.bytes == first.bytes else { throw RelayFailure.invalid }
        }
        guard try library.macHistory().map(\.id) == [second.id.uuidString] else { throw RelayFailure.invalid }
        try library.setExpiry(second.id.uuidString, after: 300, now: Date.now.addingTimeInterval(-600))
        guard try library.macHistory().isEmpty else { throw RelayFailure.invalid }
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

    private static func checkCopyOrder(in root: URL) throws {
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
        var history = MacHistorySession()
        history.update(try library.macHistory())
        let initialDate = history.rows.last?.macDisplayDate
        try library.useClip(first.id.uuidString) { _ in }
        history.update(try library.macHistory())
        let stored = try Library(root).macHistory()
        guard history.rows.map(\.id) == [second, first].map({ $0.id.uuidString }),
              history.rows.last?.macDisplayDate == initialDate,
              history.rows.last?.lastCopied == nil,
              stored.first?.id == first.id.uuidString, stored.first?.lastCopied != nil else {
            print("FAIL copying changed the visible history order or timestamp")
            throw RelayFailure.invalid
        }
        var reopened = MacHistorySession()
        reopened.update(stored)
        guard reopened.rows.first?.id == first.id.uuidString,
              reopened.rows.first?.lastCopied == stored.first?.lastCopied else { throw RelayFailure.invalid }
        _ = try library.saveCopies([third], source: "Local")
        try library.useClip(first.id.uuidString) { _ in }
        history.update(try library.macHistory())
        guard history.rows.map(\.id) == [third, second, first].map({ $0.id.uuidString }) else { throw RelayFailure.invalid }
        _ = try library.saveCopies([first], source: "TextEdit")
        history.update(try library.macHistory())
        guard history.rows.map(\.id) == [third, second, first].map({ $0.id.uuidString }),
              try history.ordered(library.macHistory(search: "First")).first?.macDisplayDate == initialDate else {
            throw RelayFailure.invalid
        }
        try library.pin(first.id.uuidString)
        history.update(try library.macHistory())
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
        try library.pair(peer)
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
        guard model.rows.count == 2, model.rows.allSatisfy({ $0.kind == "File" }),
              let note = model.rows.first(where: { $0.name == "notes.txt" }),
              let document = model.rows.first(where: { $0.name == "example.pdf" }),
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
        guard let imageRow = model.rows.first, imageRow.kind == "Image" else { throw RelayFailure.invalid }
        let attachment = ClipAttachment(try library.clip(imageRow.id))
        guard attachment.thumbnail?.width == 4, attachment.byteCount == png.count,
              try library.sharedSends(peer).isEmpty else { throw RelayFailure.invalid }

        let privateItem = NSPasteboardItem()
        privateItem.setString("Private", forType: .string)
        privateItem.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL, privateItem]),
              (try? model.recordClipboardCopies(in: pasteboard, source: "QA")) == nil,
              model.rows.count == 3 else { throw RelayFailure.invalid }

        func captureText(_ value: String) throws {
            pasteboard.clearContents()
            guard pasteboard.setString(value, forType: .string) else { throw RelayFailure.invalid }
            try model.recordClipboardCopies(in: pasteboard, source: "QA")
        }
        try captureText("Keep one copy")
        guard let original = model.rows.first else { throw RelayFailure.invalid }
        try captureText("Newer copy")
        try library.pin(original.id)
        model.reload()
        let movesWhenPinned = model.rows.first?.id == original.id && model.rows.first?.pinned == true
        try captureText("Keep one copy")
        let matches = model.rows.filter { $0.name == "Keep one copy" }
        guard matches.map(\.id) == [original.id], matches.first?.pinned == true,
              try library.sharedSends(peer).isEmpty else {
            print("FAIL copying identical content must reuse its pinned history entry without queuing a delivery")
            throw RelayFailure.invalid
        }
        guard movesWhenPinned else {
            print("FAIL pinned items must appear before newer unpinned items")
            throw RelayFailure.invalid
        }
        try library.pin(original.id)
        model.reload()
        guard model.rows.first?.id == original.id, model.rows.first?.pinned == false else {
            print("FAIL recopying must refresh the item's recency after unpinning")
            throw RelayFailure.invalid
        }
        print("PASS duplicate clipboard copies, pin ordering and local capture without a send queue")
    }
    private static func checkSettings(in root: URL) throws {
        let library = try Library(root)
        let peer = try Identity(secret: Data(repeating: 8, count: 32), name: "Settings peer").peer
        try library.pair(peer)
        guard let paired = try library.pairingDate(peer),
              abs(paired.timeIntervalSinceNow) < 5 else { throw RelayFailure.invalid }

        let defaults = UserDefaults.standard
        let key = "mac.historyRetentionHours"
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
        _ = try library.importArchive([(old, "QA", false), (pinned, "QA", true), (fresh, "QA", false)], sendToPeers: true)
        overrides[key] = 24
        defaults.setVolatileDomain(overrides, forName: domain)
        let ids = try Set(library.page().map(\.id))
        guard ids == [pinned.id.uuidString, fresh.id.uuidString] else { throw RelayFailure.invalid }

        let receipt = TerminalReceipt(id: UUID(), clip: fresh.id, digest: "qa")
        let wire = Data([1, 2, 3])
        let before = try library.usage()
        try library.save(fresh, source: "QA", terminalReceipt: (receipt, peer, wire))
        let queued = try library.usage()
        guard queued.jobs == before.jobs + 1, queued.queuedBytes == before.queuedBytes + Int64(wire.count)
        else { throw RelayFailure.invalid }
        library.clearReadCache()
        guard try library.recordCount(kind: "") == ids.count else { throw RelayFailure.invalid }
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
        guard try library.page().isEmpty, try library.sharedSends(peer).isEmpty,
              try library.usage().jobs == 0, try library.terminalReceipts(to: peer).isEmpty,
              try library.pairingDate(peer) == paired else { throw RelayFailure.invalid }
        try library.unpair(peer)
        guard try library.pairingDate(peer) == nil,
              MacHistoryPrivacy.isMasked("验证码：432198", sensitive: false, codes: true, forDetail: true),
              !MacHistoryPrivacy.isMasked("密码：example", sensitive: true, codes: false, forDetail: true),
              !MacHistoryPrivacy.isMasked("ordinary clipboard text", sensitive: true, codes: true, forDetail: false)
        else { throw RelayFailure.invalid }
        print("PASS Mac pairing dates, history retention, wipe and masking")
    }

}
#endif
