import Foundation

enum ClipRelayPreferences {
    enum Theme: String {
        case system, light, dark

        static func read(from store: UserDefaults = ClipRelayPreferences.defaults) -> Self {
            store.string(forKey: themeKey).flatMap(Self.init(rawValue:)) ?? .system
        }
    }

    struct Toggle {
        let key: String
        let defaultValue: Bool

        fileprivate init(_ key: String, defaultValue: Bool = false) {
            self.key = key
            self.defaultValue = defaultValue
        }

        func isEnabled(in store: UserDefaults = ClipRelayPreferences.defaults) -> Bool {
            if defaultValue { return store.object(forKey: key) as? Bool ?? true }
            return store.bool(forKey: key)
        }
    }

    static let macCapture = Toggle("clipboard.captureAutomatically", defaultValue: true)
    static let macAutoSend = Toggle("clipboard.sendAutomatically", defaultValue: true)
    static let macReconnectSync = Toggle("clipboard.flushOnReconnect", defaultValue: true)
    static let phoneReconnectSync = Toggle("phone.retry", defaultValue: true)
    static let phoneAutoSend = Toggle("phone.autoSend")
    static let phoneCapture = Toggle("phone.foregroundCapture")
    static let phoneDiscovery = Toggle("phone.discovery", defaultValue: true)
    static let macDiscovery = Toggle("mac.lanDiscovery", defaultValue: true)
    static let macMenuBarIcon = Toggle("mac.showMenuBarIcon", defaultValue: true)
    static let macDockIcon = Toggle("mac.showDockIcon", defaultValue: true)
    static let macSyncSound = Toggle("mac.playSyncSound")
    static let phoneSyncSound = Toggle("phone.syncSound")
    static let phoneMaskSensitive = Toggle("phone.maskSensitive", defaultValue: true)
    static let phoneMaskCodes = Toggle("phone.maskCodes")
    static let macMaskSensitive = Toggle("mac.maskSensitive", defaultValue: true)
    static let macMaskCodes = Toggle("mac.maskCodes")
    static let lanForwarding = Toggle("relay.lanForwarding")
    static let publishDirectory = Toggle("relay.publishDirectory")
    static let phoneHistoryLock = Toggle("phone.historyLock")
    static let macHistoryLock = Toggle("mac.requireBiometrics")

    static let themeKey = "ui.theme"
    static let languageKey = "ui.language"
    static let systemLanguage = "system"
    static let locales = ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es"]
    static let defaults: UserDefaults = {
        #if os(iOS)
        return AppGroup.identifier.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        #else
        return .standard
        #endif
    }()

    static func interfaceLocale(for language: String) -> Locale {
        Locale(identifier: language == systemLanguage ? match(Locale.preferredLanguages) : language)
    }

    #if os(macOS)
    static let historyRetentionKey = "mac.historyRetentionHours"
    #else
    static let historyRetentionKey = "phone.retentionHours"
    #endif
    static var historyRetentionHours: Int { defaults.integer(forKey: historyRetentionKey) }

    static func shortensHistoryRetention(from currentHours: Int, to newHours: Int) -> Bool {
        newHours > 0 && (currentHours == 0 || newHours < currentHours)
    }

    static let clipboardPauseKey = "clipboard.pauseUntil"

    static func pauseDeadline(in store: UserDefaults = defaults) -> Date? {
        #if os(macOS)
        return store.object(forKey: clipboardPauseKey) as? Date
        #else
        return Date(timeIntervalSince1970: store.double(forKey: clipboardPauseKey))
        #endif
    }

    static func activePauseDeadline(_ deadline: Date?, at now: Date = .now) -> Date? {
        deadline.flatMap { $0 > now ? $0 : nil }
    }

    static func setClipboardPaused(_ paused: Bool, in store: UserDefaults = defaults, at now: Date = .now) -> Date? {
        let deadline = paused ? now.addingTimeInterval(15 * 60) : nil
        #if os(macOS)
        store.set(deadline, forKey: clipboardPauseKey)
        #else
        store.set(deadline?.timeIntervalSince1970 ?? 0, forKey: clipboardPauseKey)
        #endif
        return deadline
    }

    static var paused: Bool { activePauseDeadline(pauseDeadline()) != nil }
    #if os(iOS)
    enum ClipboardCapture: String, CaseIterable {
        case phone = "phone.captureVersion"
        case keyboard = "keyboard.pasteboardVersion"

        private var resumeKey: String { rawValue + ".resume" }

        func recordVersion(_ version: Int, in store: UserDefaults = defaults) {
            store.set(version, forKey: rawValue)
        }

        func skipAutomaticCopy(version: Int, in store: UserDefaults = defaults) -> Bool {
            let paused = activePauseDeadline(pauseDeadline(in: store)) != nil
            if paused || store.bool(forKey: resumeKey) {
                // iOS provides no copy timestamp after suspension.
                recordVersion(version, in: store)
                if !paused { store.removeObject(forKey: resumeKey) }
                return true
            }
            return store.object(forKey: rawValue) as? Int == version
        }

        fileprivate func resetForPause(_ paused: Bool, version: Int, in store: UserDefaults) {
            recordVersion(version, in: store)
            store.set(paused, forKey: resumeKey)
        }
    }

    static func setPhoneCapture(_ enabled: Bool, version: Int) {
        ClipboardCapture.phone.recordVersion(version)
        defaults.set(enabled, forKey: phoneCapture.key)
    }

    static func setPhoneClipboardPaused(_ paused: Bool, version: Int, in store: UserDefaults = defaults, at now: Date = .now) {
        for capture in ClipboardCapture.allCases {
            capture.resetForPause(paused, version: version, in: store)
        }
        _ = setClipboardPaused(paused, in: store, at: now)
    }

    static func recordClipboardWrite(version: Int) {
        for capture in ClipboardCapture.allCases { capture.recordVersion(version) }
    }
    #endif
    static var discoveryEnabled: Bool {
        #if os(macOS)
        macDiscovery.isEnabled()
        #else
        phoneDiscovery.isEnabled()
        #endif
    }

    static var keyboardStartsWithClipboard: Bool {
        get { defaults.object(forKey: "keyboard.startsWithClipboard") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keyboard.startsWithClipboard") }
    }

    static var keyboardCapturesClipboard: Bool {
        get { defaults.bool(forKey: "keyboard.capturesClipboard") }
        set { defaults.set(newValue, forKey: "keyboard.capturesClipboard") }
    }

    static var keyboardSendsClipboard: Bool {
        get { defaults.bool(forKey: "keyboard.sendsClipboard") }
        set { defaults.set(newValue, forKey: "keyboard.sendsClipboard") }
    }

    static func match(_ preferred: [String]) -> String {
        for tag in preferred {
            let code = tag.replacingOccurrences(of: "_", with: "-")
            let parts = code.lowercased().split(separator: "-")
            guard let base = parts.first else { continue }
            if base == "zh" {
                if parts.contains("hant") { return "zh-Hant" }
                if parts.contains("hans") { return "zh-Hans" }
                return parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) ? "zh-Hant" : "zh-Hans"
            }
            if locales.contains(String(base)) { return String(base) }
        }
        return "en"
    }

    static var resolvedLanguage: String {
        let language = defaults.string(forKey: languageKey) ?? systemLanguage
        return match(language == systemLanguage ? Locale.preferredLanguages : [language])
    }

    static func localized(_ key: String) -> String {
        guard let path = Bundle.main.path(forResource: resolvedLanguage, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

enum MacHistoryPrivacy {
    static func isMasked(_ text: String, sensitive: Bool, codes: Bool, forDetail: Bool) -> Bool {
        let code = text.range(of: #"^\s*[0-9]{4,8}\s*$|(?:验证码|verification code|one.time code|\bOTP\b)[^0-9]{0,16}[0-9]{4,8}\b"#,
                              options: [.regularExpression, .caseInsensitive]) != nil
        if code { return codes || (sensitive && !forDetail) }
        return sensitive && !forDetail && text.range(
            of: #"(?:密码|口令|password|passcode|api[_ -]?key|access[_ -]?token)\s*[:：=]\s*\S+"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }
}
