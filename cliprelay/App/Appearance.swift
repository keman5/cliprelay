import SwiftUI

extension ClipRelayPreferences.Theme {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

struct InterfaceThemePicker: View {
    @Binding var theme: ClipRelayPreferences.Theme

    var body: some View {
        Picker("Appearance", selection: $theme) {
            Text("System").tag(ClipRelayPreferences.Theme.system)
            Text("Light").tag(ClipRelayPreferences.Theme.light)
            Text("Dark").tag(ClipRelayPreferences.Theme.dark)
        }
    }
}

struct InterfaceLanguagePicker: View {
    @Binding var language: String

    var body: some View {
        Picker("Language", selection: $language) {
            Text("System").tag(ClipRelayPreferences.systemLanguage)
            ForEach(ClipRelayPreferences.locales, id: \.self) { tag in
                Text(Locale(identifier: tag).localizedString(forIdentifier: tag) ?? tag).tag(tag)
            }
        }
    }
}
