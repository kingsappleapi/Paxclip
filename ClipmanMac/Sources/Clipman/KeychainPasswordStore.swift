import Foundation
import Security

final class KeychainPasswordStore {
    /// Services used before the Clipman → ClipVault rename. Items saved by an
    /// older install are still readable, and reading one re-saves it under the
    /// current service so the fallback only has to happen once.
    private static let legacyServiceNames = [
        "ClipVault.clipdb.password": "Clipman.clipdb.password",
        "ClipVault.server.token": "Clipman.server.token"
    ]

    private let service: String

    init(service: String = "ClipVault.clipdb.password") {
        self.service = service
    }

    func password(for databasePath: String) -> String {
        if let password = readPassword(service: service, account: databasePath), !password.isEmpty {
            return password
        }
        guard let legacyService = Self.legacyServiceNames[service] else { return "" }
        for account in Self.legacyAccounts(for: databasePath) {
            guard let password = readPassword(service: legacyService, account: account), !password.isEmpty else {
                continue
            }
            try? save(password: password, for: databasePath)
            return password
        }
        return ""
    }

    func hasPassword(for databasePath: String) -> Bool {
        if itemExists(service: service, account: databasePath) {
            return true
        }
        guard let legacyService = Self.legacyServiceNames[service] else { return false }
        for account in Self.legacyAccounts(for: databasePath) {
            guard let password = readPassword(service: legacyService, account: account), !password.isEmpty else {
                continue
            }
            try? save(password: password, for: databasePath)
            return true
        }
        return false
    }

    func save(password: String, for databasePath: String) throws {
        let data = Data(password.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: databasePath
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.status(addStatus) }
            return
        }
        throw KeychainError.status(status)
    }

    func delete(for databasePath: String) throws {
        try deleteItem(service: service, account: databasePath)
        guard let legacyService = Self.legacyServiceNames[service] else { return }
        for account in Self.legacyAccounts(for: databasePath) {
            try? deleteItem(service: legacyService, account: account)
        }
    }

    // MARK: - Keychain items

    private func readPassword(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func itemExists(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    private func deleteItem(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    /// Keychain accounts are database paths. The rename changed both the folder
    /// and the default database file name, so try the current path first, then
    /// the paths an older install would have written.
    private static func legacyAccounts(for account: String) -> [String] {
        let folderMigrated = account.replacingOccurrences(of: "/Paxclip/", with: "/Clipman/")
        let fullyMigrated = folderMigrated.replacingOccurrences(
            of: LegacyDataMigration.historyFileName,
            with: LegacyDataMigration.legacyHistoryFileName
        )
        var accounts: [String] = []
        for candidate in [account, folderMigrated, fullyMigrated] where !accounts.contains(candidate) {
            accounts.append(candidate)
        }
        return accounts
    }
}

enum KeychainError: Error, LocalizedError {
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let status): "Keychain operation failed with status \(status)."
        }
    }
}
