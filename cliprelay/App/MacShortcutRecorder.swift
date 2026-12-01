#if os(macOS)
import AppKit
import Carbon
import SwiftUI

struct MacShortcutRecorder: NSViewRepresentable {
    let recording: Bool
    let cancel: () -> Void
    let record: (Int, Int) -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView() }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.cancel = cancel
        view.record = record
        view.setRecording(recording)
    }

    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.setRecording(false) }

    final class CaptureView: NSView {
        var cancel: (() -> Void)?
        var record: ((Int, Int) -> Void)?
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
                record?(key, MacMenuShortcut.doublePress)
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
            if !event.isARepeat, flags & (cmdKey | optionKey | controlKey) != 0 { record?(key, flags) }
            return true
        }
    }
}
#endif
