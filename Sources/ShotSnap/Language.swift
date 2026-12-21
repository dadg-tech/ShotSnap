import Foundation

enum AppLanguage: String, CaseIterable {
    case system, ru, en

    private static let key = "shotsnap.language"

    static var preference: Self {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    func resolved(preferred: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        for identifier in preferred {
            if let code = Locale(identifier: identifier).language.languageCode?.identifier,
               let match = Self(rawValue: code), match != .system { return match }
        }
        return .en
    }
}

/// Both AppKit and SwiftUI use the same preference, including in the standalone executable.
func localized(_ russian: String, _ english: String) -> String {
    AppLanguage.preference.resolved() == .ru ? russian : english
}
