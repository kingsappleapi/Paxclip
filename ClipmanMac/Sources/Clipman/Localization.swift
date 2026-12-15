import Foundation

/// Interface translation for the macOS client.
///
/// The Windows and Linux clients look translations up in ``locales/<language>.json``
/// using the English sentence as the key.  The Mac client resolves the same packs
/// against its ``Localizable.strings`` resource, so the key convention is identical and
/// untranslated sentences fall back to English.
///
/// All user-facing sentences go through ``Localization/t(_:)``.  Besides translating, it
/// remembers which English key produced a rendered string, so features that must match a
/// stable identifier (for example the F1 contextual help dictionary) can recover the
/// English key after the visible title has been translated.
///
/// Sentences that embed a value use ``Localization.format``, which fills ``{0}``-style
/// placeholders and therefore cannot throw when a translation orders or counts its
/// placeholders differently from the caller.
enum Localization {
    /// Thread-safe ``rendered string -> English key`` table used by contextual help.
    private final class ReverseTable: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]

        func store(_ key: String, for rendered: String) {
            lock.lock()
            storage[rendered.lowercased()] = key
            lock.unlock()
        }

        func key(for rendered: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return storage[rendered.lowercased()]
        }
    }

    /// Thread-safe translation provider.  Production resolves through ``NSLocalizedString``;
    /// unit tests install a dictionary-backed closure instead, which keeps the placeholder
    /// and reverse-lookup behaviour deterministic regardless of the host language.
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

    private static let reverseTable = ReverseTable()
    private static let lookupTable = LookupTable(defaultLookup)

    /// Swaps the translation provider; used by the unit tests.
    static func installLookup(_ lookup: @escaping (String) -> String) {
        lookupTable.install(lookup)
    }

    /// Restores the production provider after ``installLookup(_:)``.
    static func restoreLookup() {
        lookupTable.install(defaultLookup)
    }

    /// Translates one English sentence. Missing or empty entries return the key itself.
    static func t(_ key: String) -> String {
        guard !key.isEmpty else { return key }
        let translated = lookupTable(key)
        let result = translated.isEmpty ? key : translated
        if result != key {
            reverseTable.store(key, for: result)
        }
        return result
    }

    /// Recovers the English key that produced a previously rendered string, if known.
    static func englishKey(for rendered: String) -> String? {
        reverseTable.key(for: rendered)
    }

    /// Translates a sentence and substitutes its ``{0}``-style placeholders in order.
    static func format(_ key: String, _ args: String...) -> String {
        replacePlaceholders(key, with: args)
    }

    /// Variant for numeric and object arguments that are not already ``String``.
    static func format(_ key: String, _ args: CVarArg...) -> String {
        replacePlaceholders(key, with: args.map { "\($0)" })
    }

    /// Shared implementation; a plain array parameter avoids passing an array as a single
    /// bridged ``CVarArg`` (``NSArray``) value, which used to recurse into the variadic
    /// overloads forever.
    private static func replacePlaceholders(_ key: String, with args: [String]) -> String {
        var result = t(key)
        for (index, arg) in args.enumerated() {
            result = result.replacingOccurrences(of: "{\(index)}", with: arg)
        }
        return result
    }

    /// Production lookup: bundle resource first, English sentence as a fallback.
    private static func defaultLookup(_ key: String) -> String {
        let translated = NSLocalizedString(key, comment: "")
        return translated.isEmpty ? key : translated
    }
}
