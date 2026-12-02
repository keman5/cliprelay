import SwiftUI

extension AppStorage where Value == Bool {
    init(_ preference: ClipRelayPreferences.Toggle, store: UserDefaults? = nil) {
        self.init(wrappedValue: preference.defaultValue, preference.key, store: store)
    }
}
