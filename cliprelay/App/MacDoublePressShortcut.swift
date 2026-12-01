#if os(macOS)
import AppKit
import Carbon

struct MacDoublePressGesture {
    static let eventMask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
    static let interval: TimeInterval = 0.4
    private var down: (key: Int, time: TimeInterval)?
    private var firstTap: (key: Int, time: TimeInterval)?

    mutating func receive(type: NSEvent.EventType, key: Int, flags rawFlags: NSEvent.ModifierFlags,
                          time: TimeInterval, isRepeat: Bool = false) -> Bool {
        let flags = rawFlags.intersection([.control, .command, .option, .shift])
        let modifier = Self.modifier(for: key)
        if type == .flagsChanged, key == kVK_CapsLock, flags.isEmpty {
            down = nil
            if let firstTap, firstTap.key == key, (0...Self.interval).contains(time - firstTap.time) {
                self.firstTap = nil
                return true
            }
            firstTap = (key, time)
            return false
        }
        guard !isRepeat, type != .flagsChanged || !modifier.isEmpty,
              flags.subtracting(modifier).isEmpty else {
            self = Self()
            return false
        }
        if type == .keyDown || (type == .flagsChanged && rawFlags.contains(modifier)) {
            guard down == nil else {
                self = Self()
                return false
            }
            down = (key, time)
            return false
        }
        guard let down, down.key == key, (0...Self.interval).contains(time - down.time) else {
            self = Self()
            return false
        }
        self.down = nil
        if let firstTap, firstTap.key == key, (0...Self.interval).contains(down.time - firstTap.time) {
            self.firstTap = nil
            return true
        }
        firstTap = down
        return false
    }

    mutating func receive(_ event: NSEvent) -> Bool {
        receive(type: event.type, key: Int(event.keyCode), flags: event.modifierFlags, time: event.timestamp,
                isRepeat: event.type == .keyDown && event.isARepeat)
    }

    private static func modifier(for key: Int) -> NSEvent.ModifierFlags {
        switch key {
        case kVK_Control, kVK_RightControl: .control
        case kVK_Command, kVK_RightCommand: .command
        case kVK_Option, kVK_RightOption: .option
        case kVK_Shift, kVK_RightShift: .shift
        case kVK_Function: .function
        case kVK_CapsLock: .capsLock
        default: []
        }
    }
}

@MainActor final class MacDoublePressMonitor {
    private var gesture = MacDoublePressGesture()
    private var local: Any?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var key: Int?
    var onTrigger: (() -> Void)?

    @discardableResult
    func start(key: Int) -> Bool {
        if self.key == key, let tap, CGPreflightListenEventAccess(), CGEvent.tapIsEnabled(tap: tap) { return true }
        if self.key == key, local != nil, !CGPreflightListenEventAccess() { return false }
        stop()
        self.key = key
        if CGPreflightListenEventAccess(), startGlobalTap() { return true }
        local = NSEvent.addLocalMonitorForEvents(matching: MacDoublePressGesture.eventMask) { [weak self] event in
            self?.receive(type: event.type, key: Int(event.keyCode), flags: event.modifierFlags, time: event.timestamp,
                          isRepeat: event.type == .keyDown && event.isARepeat)
            return event
        }
        return false
    }

    private func startGlobalTap() -> Bool {
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: MacDoublePressGesture.eventMask.rawValue,
                                           callback: { _, type, event, context in
            if let context {
                let monitor = Unmanaged<MacDoublePressMonitor>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.receive(type, event: event) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let runLoopSource = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        tap = port
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    private func receive(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            gesture = MacDoublePressGesture()
            if let tap, CGPreflightListenEventAccess() { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let eventType: NSEvent.EventType = type == .flagsChanged ? .flagsChanged : type == .keyUp ? .keyUp : .keyDown
        receive(type: eventType, key: Int(event.getIntegerValueField(.keyboardEventKeycode)),
                flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                time: Double(event.timestamp) / 1_000_000_000,
                isRepeat: type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    }

    private func receive(type: NSEvent.EventType, key: Int, flags: NSEvent.ModifierFlags,
                         time: TimeInterval, isRepeat: Bool) {
        guard !IsSecureEventInputEnabled() else {
            gesture = MacDoublePressGesture()
            return
        }
        if gesture.receive(type: type, key: key, flags: flags, time: time, isRepeat: isRepeat), key == self.key {
            onTrigger?()
        }
    }

    func stop() {
        if let local { NSEvent.removeMonitor(local) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        local = nil
        tap = nil
        source = nil
        key = nil
        gesture = MacDoublePressGesture()
    }

    isolated deinit { stop() }
}
#endif
