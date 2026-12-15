import Foundation

/// Interface translation for the iOS client.
///
/// The macOS, Windows and Linux clients share ``locales/<language>.json`` packs keyed by
/// the English sentence.  iOS resolves those same sentences through its own
/// ``Localizable.strings`` resource, which ``Bundle.main`` loads for the selected
/// language.  SwiftUI literals localize automatically; strings that are assembled at
/// runtime (enum labels, status messages, summaries) go through this wrapper instead.
///
/// ``format`` fills ``{0}``-style placeholders in order, matching the convention used by
/// the other platforms.
enum Localization {
    /// Thread-safe translation provider.  Production resolves through ``Bundle.main``;
    /// unit tests install a dictionary-backed closure instead, which keeps the
    /// placeholder behaviour deterministic regardless of the device language.
    private final class LookupTable: @unchecked Sendable {
        private let lock = NSLock()
        private var lookup: (String) -> String

        init(_ lookup: @escaping (String) -> String) {
            self.lookup = lookup
        }

        func callAsFunction(_ key: String) -> String {
            lock.lock()
            defer { lock.unlock() }
            return lookup(key)
        }

        func install(_ lookup: @escaping (String) -> String) {
            lock.lock()
            self.lookup = lookup
            lock.unlock()
        }
    }

    private static let lookupTable = LookupTable(defaultLookup)

    /// Swaps the translation provider; used by the unit tests.
    static func installLookup(_ lookup: @escaping (String) -> String) {
        lookupTable.install(lookup)
    }

    /// Restores the production provider after ``installLookup(_:)``.
    static func restoreLookup() {
        lookupTable.install(defaultLookup)
    }

    /// Translates one English sentence. Missing entries return the key itself.
    static func t(_ key: String) -> String {
        guard !key.isEmpty else { return key }
        let translated = lookupTable(key)
        return translated.isEmpty ? key : translated
    }

    /// Translates a sentence and substitutes its ``{0}``-style placeholders in order.
    static func format(_ key: String, _ args: CVarArg...) -> String {
        var result = t(key)
        for (index, arg) in args.enumerated() {
            result = result.replacingOccurrences(of: "{\(index)}", with: "\(arg)")
        }
        return result
    }

    /// Production lookup: bundle resource first, English sentence as a fallback.
    private static func defaultLookup(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }
}
