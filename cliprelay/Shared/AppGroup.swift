#if os(iOS)
import Foundation

enum AppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "ClipRelayAppGroup") as? String

    static var container: URL? {
        identifier.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }
}
#endif
