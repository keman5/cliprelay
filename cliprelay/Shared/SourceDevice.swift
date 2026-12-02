import Foundation
#if os(macOS)
import IOKit.ps
#endif

enum SourceDevice: String, CaseIterable, Sendable {
    case macBook, macMini, mac, iPad, iPhone

    var title: String {
        switch self {
        case .macBook: "MacBook"
        case .macMini: "Mac mini"
        case .mac: "Mac"
        case .iPad: "iPad"
        case .iPhone: "iPhone"
        }
    }

    var symbol: String {
        switch self {
        case .macBook: "macbook"
        case .macMini: "macmini"
        case .mac: "desktopcomputer"
        case .iPad: "ipad"
        case .iPhone: "iphone"
        }
    }

    static let current: Self? = {
        #if os(macOS)
        let model = hardwareIdentifier("hw.model")
        let notebook: Bool
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            notebook = sources.contains { source in
                let properties = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any]
                return properties?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            }
        } else {
            notebook = false
        }
        return macModel(model, hasInternalBattery: notebook)
        #else
        #if targetEnvironment(simulator)
        let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #else
        let model = hardwareIdentifier("hw.machine")
        #endif
        return mobileModel(model)
        #endif
    }()

    static func macModel(_ model: String, hasInternalBattery: Bool) -> Self {
        // Recent Mac minis use the generic Mac model identifier prefix.
        let minis = ["Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"]
        if model.hasPrefix("Macmini") || minis.contains(model) { return .macMini }
        return model.hasPrefix("MacBook") || hasInternalBattery ? .macBook : .mac
    }

    static func mobileModel(_ model: String) -> Self? {
        if model.hasPrefix("iPad") { return .iPad }
        if model.hasPrefix("iPhone") { return .iPhone }
        return nil
    }

    private static func hardwareIdentifier(_ key: String) -> String {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
