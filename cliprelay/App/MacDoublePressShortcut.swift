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

struct MacSecureControlGesture {
    // Quartz includes the IOKit left and right Control flags in its raw state.
    private static let leftControl = CGEventFlags(rawValue: 0x0001)
    private static let rightControl = CGEventFlags(rawValue: 0x2000)
    private static let relevantFlags: CGEventFlags = [
        .maskControl, leftControl, rightControl, .maskShift, .maskCommand, .maskAlternate, .maskSecondaryFn,
    ]

    private let key: Int
    private let pressedFlags: CGEventFlags
    private var previousFlags: CGEventFlags?
    private var previousKeyDownCount: UInt32?
    private var gesture = MacDoublePressGesture()

    init?(key: Int) {
        switch key {
        case kVK_Control: pressedFlags = [.maskControl, Self.leftControl]
        case kVK_RightControl: pressedFlags = [.maskControl, Self.rightControl]
        default: return nil
        }
        self.key = key
    }

    mutating func receive(flags: CGEventFlags, keyDownCount: UInt32, time: TimeInterval) -> Bool {
        let current = flags.intersection(Self.relevantFlags)
        let previous = previousFlags
        let keyDownOccurred = previousKeyDownCount != keyDownCount
        previousFlags = current
        previousKeyDownCount = keyDownCount

        guard let previous, !keyDownOccurred else {
            gesture = MacDoublePressGesture()
            return false
        }
        guard previous != current else { return false }
        let pressed = previous.isEmpty && current == pressedFlags
        let released = previous == pressedFlags && current.isEmpty
        guard pressed || released else {
            gesture = MacDoublePressGesture()
            return false
        }
        return gesture.receive(type: .flagsChanged, key: key, flags: pressed ? .control : [], time: time)
    }
}

@MainActor final class MacDoublePressMonitor {
    private var gesture = MacDoublePressGesture()
    private var local: Any?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var key: Int?
    private var secureControl: MacSecureControlGesture?
    private var secureInputTimer: Timer?
    var onTrigger: (() -> Void)?

    @discardableResult
    func start(key: Int) -> Bool {
        if self.key == key, let tap, CGPreflightListenEventAccess(), CGEvent.tapIsEnabled(tap: tap) { return true }
        if self.key == key, local != nil, !CGPreflightListenEventAccess() { return false }
        stop()
        self.key = key
        if CGPreflightListenEventAccess(), startGlobalTap() {
            startSecureControlPolling(key: key)
            return true
        }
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

    private func startSecureControlPolling(key: Int) {
        guard MacSecureControlGesture(key: key) != nil else { return }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollSecureControl(key: key) }
        }
        secureInputTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func pollSecureControl(key: Int) {
        guard IsSecureEventInputEnabled() else {
            secureControl = nil
            return
        }
        if secureControl == nil {
            gesture = MacDoublePressGesture()
            guard CGPreflightListenEventAccess() else { return }
            secureControl = MacSecureControlGesture(key: key)
        }
        // Secure Input can withhold events. Use only the modifier state and an
        // aggregate key-down count, which lets a Control chord cancel the gesture.
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let keyDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        if secureControl?.receive(flags: flags, keyDownCount: keyDownCount, time: ProcessInfo.processInfo.systemUptime) == true {
            onTrigger?()
        }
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
        secureControl = nil
        if gesture.receive(type: type, key: key, flags: flags, time: time, isRepeat: isRepeat), key == self.key {
            onTrigger?()
        }
    }

    func stop() {
        secureInputTimer?.invalidate()
        secureInputTimer = nil
        secureControl = nil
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
