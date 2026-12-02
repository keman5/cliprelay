#if os(macOS)
import AppKit
import Carbon
import SwiftUI

struct MacMenuShortcut: Equatable {
    static let keyCodeKey = "mac.shortcutKeyCode"
    static let modifiersKey = "mac.shortcutModifiers"
    static let standard = Self(key: kVK_ANSI_V, modifiers: cmdKey | shiftKey)
    static let doublePress = -1

    let key: Int
    let modifiers: Int

    var isDoublePress: Bool { modifiers == Self.doublePress }

    var isReservedBySystem: Bool {
        if key == kVK_Tab && (modifiers == cmdKey || modifiers == cmdKey | shiftKey) { return true }
        if key == kVK_Escape && modifiers == cmdKey | optionKey { return true }
        let flags = isDoublePress ? 0 : modifiers
        var hotkeys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&hotkeys) == noErr,
              let entries = hotkeys?.takeRetainedValue() as? [[String: Any]] else { return false }
        return entries.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true
                && ($0[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue == key
                && ($0[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.intValue == flags
        }
    }

    var title: String {
        let flags = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        let glyphs = flags.filter { modifiers & $0.0 != 0 }.map(\.1).joined()
        let ansiKeys = [0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
                         11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
                         20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0", 31: "O",
                         32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M", 49: "Space"]
        let special = [kVK_Control: "⌃", kVK_RightControl: "⌃", kVK_Command: "⌘", kVK_RightCommand: "⌘",
                       kVK_Option: "⌥", kVK_RightOption: "⌥", kVK_Shift: "⇧", kVK_RightShift: "⇧",
                       kVK_CapsLock: "⇪", kVK_Function: "Fn", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤",
                       kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
                       kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let keyTitle = special[key] ?? ansiKeys[key] ?? "[\(key)]"
        return isDoublePress ? "\(keyTitle) ×2" : glyphs + keyTitle
    }
}

struct MacShortcutRecorder: NSViewRepresentable {
    let recording: Bool
    let cancel: () -> Void
    let record: (MacMenuShortcut) -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView() }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.cancel = cancel
        view.record = record
        view.setRecording(recording)
    }

    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.setRecording(false) }

    final class CaptureView: NSView {
        var cancel: (() -> Void)?
        var record: ((MacMenuShortcut) -> Void)?
        private var recording = false
        private var monitor: Any?
        private var doublePress = MacDoublePressGesture()
        private var escapeCancellation: Task<Void, Never>?

        override var acceptsFirstResponder: Bool { recording }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopMonitoring() }
            else if recording { beginCapture() }
        }

        func setRecording(_ value: Bool) {
            guard recording != value else { return }
            recording = value
            if value { beginCapture() }
            else {
                stopMonitoring()
                if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            }
        }

        private func beginCapture() {
            guard monitor == nil, let window, window.makeFirstResponder(self) else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: MacDoublePressGesture.eventMask) { [weak self] event in
                guard let self, let window = self.window, window.firstResponder === self,
                      event.window === window || (event.window == nil && window.isKeyWindow),
                      window.attachedSheet == nil else { return event }
                return self.capture(event) ? nil : event
            }
        }

        private func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            doublePress = MacDoublePressGesture()
            escapeCancellation?.cancel()
            escapeCancellation = nil
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned, recording {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.recording, self.window?.firstResponder !== self else { return }
                    self.cancel?()
                }
            }
            return resigned
        }

        private func capture(_ event: NSEvent) -> Bool {
            guard recording else { return false }
            let key = Int(event.keyCode)
            if doublePress.receive(event) {
                escapeCancellation?.cancel()
                escapeCancellation = nil
                record?(MacMenuShortcut(key: key, modifiers: MacMenuShortcut.doublePress))
                return true
            }
            guard event.type == .keyDown else { return event.type == .keyUp }
            let modifiers = event.modifierFlags
            if key == kVK_Escape, modifiers.intersection([.shift, .command, .control, .option]).isEmpty {
                if !event.isARepeat, escapeCancellation == nil {
                    escapeCancellation = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(2 * MacDoublePressGesture.interval)) } catch { return }
                        self?.cancel?()
                    }
                }
                return true
            }
            escapeCancellation?.cancel()
            escapeCancellation = nil
            var flags = 0
            if modifiers.contains(.command) { flags |= cmdKey }
            if modifiers.contains(.option) { flags |= optionKey }
            if modifiers.contains(.control) { flags |= controlKey }
            if modifiers.contains(.shift) { flags |= shiftKey }
            if !event.isARepeat, flags & (cmdKey | optionKey | controlKey) != 0 { record?(MacMenuShortcut(key: key, modifiers: flags)) }
            return true
        }
    }
}
#endif
