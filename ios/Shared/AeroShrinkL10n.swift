import Foundation

/// Reads `app_locale_override` from the App Group and loads the matching `.lproj`.
/// Shared by Runner and ShareExtension. No Flutter import.
final class AeroShrinkL10nMarker: NSObject {}

enum AeroShrinkL10n {
    static let appGroup = "group.com.tbapp.aeroshrink"
    static let prefsKey = "app_locale_override"

    static func string(_ key: String, _ args: CVarArg...) -> String {
        let template = lookup(key)
        guard !args.isEmpty else { return template }
        return String(
            format: template,
            locale: Locale(identifier: "en_US_POSIX"),
            arguments: args
        )
    }

    static func currentLanguageTag() -> String {
        let override = savedOverride()
        if override != "system" {
            return override
        }
        let preferred = Locale.preferredLanguages.first ?? "en"
        return resolvePreferred(preferred)
    }

    static func lookup(_ key: String) -> String {
        let bundle = resourceBundle(override: savedOverride())
        let missing = "\u{0}"
        let value = bundle.localizedString(forKey: key, value: missing, table: nil)
        if value != missing && value != key {
            return value
        }
        if let en = lprojBundle(named: "en", in: hostBundle()) {
            let fallback = en.localizedString(forKey: key, value: key, table: nil)
            return fallback
        }
        return key
    }

    private static func savedOverride() -> String {
        let raw = UserDefaults(suiteName: appGroup)?.string(forKey: prefsKey) ?? "system"
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "system" : trimmed
    }

    private static func hostBundle() -> Bundle {
        Bundle(for: AeroShrinkL10nMarker.self)
    }

    private static func resourceBundle(override: String) -> Bundle {
        let host = hostBundle()
        if override == "system" {
            return host
        }
        return lprojBundle(named: lprojName(override), in: host) ?? host
    }

    private static func lprojBundle(named name: String, in host: Bundle) -> Bundle? {
        guard let path = host.path(forResource: name, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }

    static func lprojName(_ tag: String) -> String {
        switch tag {
        case "pt":
            return "pt-BR"
        case "zh-Hans", "zh-Hant":
            return tag
        default:
            return tag
        }
    }

    static func resolvePreferred(_ identifier: String) -> String {
        let parts = identifier
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .map { String($0) }
        let language = parts.first?.lowercased() ?? "en"
        if language == "zh" {
            let hasHant = parts.contains { $0.compare("hant", options: .caseInsensitive) == .orderedSame }
            let region = parts.map { $0.uppercased() }.first { ["TW", "HK", "MO", "CN"].contains($0) }
            if hasHant || region == "TW" || region == "HK" || region == "MO" {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        if language == "pt" { return "pt" }
        if language == "in" { return "id" }
        return language
    }
}
