import Carbon
import Foundation

/// The time zone, locale and keyboard layout a Quick Install profile uses when it leaves them
/// empty: this Mac's, turned into names Linux installers know. When this Mac's language or
/// keyboard has no Linux equivalent Låda knows, it falls back (en_US.UTF-8, us) and says so in
/// `notes`, which the wizard and Settings show.
public struct QuickInstallHostDefaults: Equatable, Sendable {
    public var timeZone: String
    public var locale: String
    public var keyboard: String
    public var notes: [String] = []

    public static let fallbackLocale = "en_US.UTF-8"
    public static let fallbackKeyboard = "us"

    public init(timeZone: String, locale: String, keyboard: String, notes: [String] = []) {
        self.timeZone = timeZone
        self.locale = locale
        self.keyboard = keyboard
        self.notes = notes
    }

    /// This Mac's settings right now.
    @MainActor
    public static func current() -> QuickInstallHostDefaults {
        let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        func property(_ key: CFString) -> String? {
            guard let source, let raw = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        return make(timeZone: TimeZone.current.identifier, localeIdentifier: Locale.current.identifier,
                    inputSourceID: property(kTISPropertyInputSourceID), inputSourceName: property(kTISPropertyLocalizedName))
    }

    /// Pure: from a macOS locale identifier (`sv_SE`, `en_SE@rg=sezzzz`, `zh-Hans_CN`) and a
    /// keyboard layout input source id (`com.apple.keylayout.Swedish-Pro`).
    public static func make(timeZone: String, localeIdentifier: String, inputSourceID: String?,
                            inputSourceName: String?) -> QuickInstallHostDefaults {
        var notes: [String] = []
        let locale: String
        let mac = Locale(identifier: localeIdentifier)
        let language = mac.language.languageCode?.identifier ?? ""
        let region = mac.region?.identifier ?? ""
        // `en_US@rg=sezzzz`: English (US) with Sweden's formats; the language's own region counts too.
        let languageRegion = mac.language.region?.identifier ?? ""
        if supportedLocales.contains("\(language)_\(region)") {
            locale = "\(language)_\(region).UTF-8"
        } else if supportedLocales.contains("\(language)_\(languageRegion)") {
            locale = "\(language)_\(languageRegion).UTF-8"
        } else if let primary = supportedLocales.first(where: { $0.hasPrefix("\(language)_") }) {
            locale = "\(primary).UTF-8"
            notes.append("Linux has no locale for this Mac's language and region (\(localeIdentifier)); Quick Install uses \(locale). Set one in the profile to change it.")
        } else {
            locale = fallbackLocale
            notes.append("Låda knows no Linux locale for this Mac's language (\(localeIdentifier)); Quick Install uses \(fallbackLocale). Set one in the profile to change it.")
        }
        let keyboard: String
        if let id = inputSourceID, let layout = layout(forInputSourceID: id) {
            keyboard = layout
        } else {
            keyboard = fallbackKeyboard
            let name = inputSourceName ?? inputSourceID ?? "unknown"
            notes.append("Låda knows no Linux layout for this Mac's keyboard (\(name)); Quick Install uses \(fallbackKeyboard). Set one in the profile to change it.")
        }
        return QuickInstallHostDefaults(timeZone: timeZone, locale: locale, keyboard: keyboard, notes: notes)
    }

    /// The X11 layout (also what Ubuntu's autoinstall and Anaconda's `--xlayouts` take) for a
    /// macOS keyboard layout, or nil when Låda knows none.
    static func layout(forInputSourceID id: String) -> String? {
        let prefix = "com.apple.keylayout."
        guard id.hasPrefix(prefix) else { return nil }
        return macLayouts[String(id.dropFirst(prefix.count))]
    }

    private static let macLayouts: [String: String] = [
        "US": "us", "ABC": "us", "USExtended": "us", "USInternational-PC": "us", "Australian": "us",
        "British": "gb", "British-PC": "gb", "Irish": "ie", "Canadian": "us", "Canadian-CSA": "ca",
        "Swedish": "se", "Swedish-Pro": "se", "Norwegian": "no", "NorwegianExtended": "no", "Danish": "dk",
        "Finnish": "fi", "FinnishExtended": "fi", "FinnishSami-PC": "fi", "Icelandic": "is",
        "German": "de", "Austrian": "at", "SwissGerman": "ch", "SwissFrench": "ch", "French": "fr",
        "French-PC": "fr", "French-numerical": "fr", "Belgian": "be", "Dutch": "nl", "Spanish": "es",
        "Spanish-ISO": "es", "LatinAmerican": "latam", "Italian": "it", "Italian-Pro": "it",
        "Portuguese": "pt", "Brazilian": "br", "Brazilian-Pro": "br", "Polish": "pl", "PolishPro": "pl",
        "Czech": "cz", "Czech-QWERTY": "cz", "Slovak": "sk", "Slovak-QWERTY": "sk", "Hungarian": "hu",
        "Romanian": "ro", "Croatian": "hr", "Slovenian": "si", "Serbian-Latin": "rs", "Estonian": "ee",
        "Latvian": "lv", "Lithuanian": "lt", "Turkish": "tr", "Turkish-QWERTY": "tr", "Turkish-QWERTY-PC": "tr",
        "Greek": "gr", "Russian": "ru", "RussianWin": "ru", "Ukrainian": "ua", "Bulgarian": "bg",
        "Hebrew": "il", "Arabic": "ara"
    ]

    /// glibc UTF-8 locales (language_REGION) Låda offers as defaults; the first of a language is
    /// used when the Mac's region has none.
    static let supportedLocales: [String] = [
        "en_US", "en_GB", "en_AU", "en_CA", "en_IE", "en_NZ", "en_ZA", "en_IN", "en_SG", "en_DK",
        "sv_SE", "sv_FI", "nb_NO", "nn_NO", "da_DK", "fi_FI", "is_IS", "de_DE", "de_AT", "de_CH", "de_LU",
        "fr_FR", "fr_BE", "fr_CA", "fr_CH", "es_ES", "es_MX", "es_AR", "es_CL", "es_CO", "es_US",
        "it_IT", "it_CH", "nl_NL", "nl_BE", "pt_PT", "pt_BR", "pl_PL", "cs_CZ", "sk_SK", "hu_HU", "ro_RO",
        "bg_BG", "el_GR", "tr_TR", "ru_RU", "uk_UA", "et_EE", "lv_LV", "lt_LT", "sl_SI", "hr_HR", "sr_RS",
        "ja_JP", "ko_KR", "zh_CN", "zh_TW", "zh_HK", "he_IL", "ar_SA", "hi_IN", "th_TH", "vi_VN", "id_ID", "ms_MY"
    ]
}
