import Foundation

/// A user-visible string, looked up in the app's Localizable.strings for the Mac's language. The English text is
/// the key, so a string nobody has translated yet shows in English. `Tools/extract-strings.py` collects every
/// `L("…")` into Player/Localization/en.lproj/Localizable.strings (the file translators start from).
func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }
