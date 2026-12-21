import Foundation

/// Lightweight localization helper backed by native `Bundle.main` `.lproj/Localizable.strings`
/// compiled from `Resources/Localizable.xcstrings`.
enum L10n {
    static func tr(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
    }
}
