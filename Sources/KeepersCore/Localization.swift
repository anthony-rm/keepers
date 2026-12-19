import Foundation

/// Localized lookup for the handful of user-visible strings Core builds in
/// code (the SwiftUI literals localize themselves through the app bundle).
///
/// `Bundle.main` is the app for the shipped .app; in unit tests it has no
/// Localizable.strings, so the English key is returned unchanged and every
/// exact-string test keeps asserting English. Format arguments use the usual
/// `%d` / `%@` placeholders from each language's Localizable.strings.
public func localized(_ key: String, _ arguments: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    guard !arguments.isEmpty else { return format }
    return String(format: format, locale: Locale.current, arguments: arguments)
}
