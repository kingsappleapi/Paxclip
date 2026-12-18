import Foundation
import Security

/// Storage seam for the device identity. The app uses the Keychain; tests use
/// an in-memory implementation so they never add real keychain items.
enum KeychainError: Error {
    case status(OSStatus)
}

protocol FileTransferIdentityKeyStoring {
    func privateKey(tag: Data) throws -> SecKey?
    func createPrivateKey(tag: Data, label: String) throws -> SecKey
    func deletePrivateKey(tag: Data) throws
    func certificateDER(account: String) throws -> Data?
    func saveCertificateDER(_ der: Data, account: String) throws
    func deleteCertificateDER(account: String) throws
}

enum FileTransferIdentityError: Error, LocalizedError {
    case invalidMetadata
    case keyUnavailable
    case certificateUnavailable
    case publicKeyMismatch
    case signingFailed(String)
    case keyGenerationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMetadata: return "The stored file-transfer identity metadata is unreadable."
        case .keyUnavailable: return "The file-transfer identity key is unavailable."
        case .certificateUnavailable: return "The file-transfer identity certificate is unavailable."
        case .publicKeyMismatch: return "The stored certificate does not match the stored private key."
        case .signingFailed(let detail): return "Paxclip could not sign its identity certificate: \(detail)"
        case .keyGenerationFailed(let detail): return "Paxclip could not create its identity key: \(detail)"
        }
    }
}

/// Keychain implementation: the private key is a non-exportable EC key item
/// (`kSecClassKey`) and the certificate DER is stored as a generic password
/// item through the existing `KeychainPasswordStore` service convention.
final class FileTransferKeychainStore: FileTransferIdentityKeyStoring {
    private let service = "Paxclip.filetransfer.identity"

    private func readPassword(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func savePassword(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError.status(added) }
        } else if status != errSecSuccess {
            throw KeychainError.status(status)
        }
    }

    private func deletePassword(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }

    func privateKey(tag: Data) throws -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrApplicationTag as String: tag,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            if status == errSecItemNotFound { return nil }
            throw KeychainError.status(status)
        }
        return result as! SecKey
    }

    func createPrivateKey(tag: Data, label: String) throws -> SecKey {
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrApplicationTag as String: tag,
            kSecAttrLabel as String: label,
            kSecAttrIsPermanent as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw FileTransferIdentityError.keyGenerationFailed(
                error?.takeRetainedValue().localizedDescription ?? "unknown error"
            )
        }
        return key
    }

    func deletePrivateKey(tag: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrApplicationTag as String: tag
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    func certificateDER(account: String) throws -> Data? {
        let encoded = readPassword(account: account)
        guard !encoded.isEmpty else { return nil }
        return Data(base64Encoded: encoded)
    }

    func saveCertificateDER(_ der: Data, account: String) throws {
        try savePassword(der.base64EncodedString(), account: account)
    }

    func deleteCertificateDER(account: String) throws {
        try deletePassword(account: account)
    }
}

/// One self-signed ECDSA P-256 certificate whose private key stays in the
/// Keychain. The device id is derived from the certificate bytes, so pairing
/// pins the exact certificate rather than a user-retyped name.
final class FileTransferIdentity {
    static let identityFolderName = "Identity"
    static let metadataFileName = "identity.json"

    let directory: URL
    let certificate: SecCertificate
    let certificateDER: Data
    let pin: String
    let deviceID: String
    private(set) var name: String

    private let privateKey: SecKey

    var secIdentity: SecIdentity? {
        SecIdentityCreate(nil, certificate, privateKey)
    }

    private struct Metadata: Codable {
        var version: Int
        var name: String
        var deviceID: String
        var certificatePin: String
        var createdUnixMs: Int64

        private enum CodingKeys: String, CodingKey {
            case version, name
            case deviceID = "device_id"
            case certificatePin = "certificate_pin"
            case createdUnixMs = "created_unix_ms"
        }
    }

    private init(
        directory: URL,
        name: String,
        certificate: SecCertificate,
        certificateDER: Data,
        pin: String,
        privateKey: SecKey
    ) {
        self.directory = directory
        self.name = name
        self.certificate = certificate
        self.certificateDER = certificateDER
        self.pin = pin
        self.deviceID = FileTransferCertificate.deviceID(forPin: pin)
        self.privateKey = privateKey
    }

    static func loadOrCreate(
        directory: URL,
        deviceName: String,
        machine: String,
        store: FileTransferIdentityKeyStoring = FileTransferKeychainStore()
    ) throws -> FileTransferIdentity {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let safeMachine = Self.safeMachineName(machine)
        let tag = Data("app.paxclip.filetransfer.identity.\(safeMachine)".utf8)
        let metadataURL = directory.appendingPathComponent(metadataFileName)

        if let metadata = try? readMetadata(from: metadataURL),
           let key = try store.privateKey(tag: tag),
           let der = try store.certificateDER(account: safeMachine),
           FileTransferCertificate.pin(certificateDER: der) == metadata.certificatePin,
           let certificate = SecCertificateCreateWithData(nil, der as CFData),
           Self.publicKeyMatches(certificate: certificate, key: key) {
            return FileTransferIdentity(
                directory: directory,
                name: metadata.name,
                certificate: certificate,
                certificateDER: der,
                pin: metadata.certificatePin,
                privateKey: key
            )
        }

        // A damaged or mismatched identity is replaced; pairings must then be remade.
        try? store.deletePrivateKey(tag: tag)
        try? store.deleteCertificateDER(account: safeMachine)

        let key = try store.createPrivateKey(tag: tag, label: "Paxclip File Transfer (\(safeMachine))")
        guard let publicKey = SecKeyCopyPublicKey(key),
              let publicData = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              publicData.count == 65, publicData.first == 0x04 else {
            throw FileTransferIdentityError.keyUnavailable
        }

        var serialBytes = [UInt8](repeating: 0, count: 16)
        let randomStatus = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        guard randomStatus == errSecSuccess else { throw KeychainError.status(randomStatus) }

        let now = Date()
        let der = try FileTransferCertificate.buildDER(
            commonName: FileTransferCertificate.safeCommonName(deviceName),
            publicKeyPoint: publicData,
            notBefore: now.addingTimeInterval(-24 * 60 * 60),
            notAfter: now.addingTimeInterval(10 * 365 * 24 * 60 * 60),
            serial: Data(serialBytes)
        ) { digest in
            var signingError: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(
                key, .ecdsaSignatureDigestX962SHA256, digest as CFData, &signingError
            ) as Data? else {
                let message = signingError?.takeRetainedValue().localizedDescription ?? "unknown error"
                throw FileTransferIdentityError.signingFailed(message)
            }
            return signature
        }

        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw FileTransferIdentityError.certificateUnavailable
        }
        let pin = FileTransferCertificate.pin(certificateDER: der)
        let identity = FileTransferIdentity(
            directory: directory,
            name: deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
            certificate: certificate,
            certificateDER: der,
            pin: pin,
            privateKey: key
        )

        try store.saveCertificateDER(der, account: safeMachine)
        let metadata = Metadata(
            version: 1,
            name: identity.name,
            deviceID: identity.deviceID,
            certificatePin: pin,
            createdUnixMs: FileTransferProtocol.nowUnixMs()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(metadata).write(to: metadataURL, options: [.atomic])
        return identity
    }

    func updateName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.name = trimmed
        let url = directory.appendingPathComponent(Self.metadataFileName)
        guard var metadata = try? Self.readMetadata(from: url) else { return }
        metadata.name = trimmed
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(metadata).write(to: url, options: [.atomic])
    }

    private static func readMetadata(from url: URL) throws -> Metadata {
        let data = try Data(contentsOf: url)
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        guard metadata.version == 1,
              FileTransferProtocol.isSha256Hex(metadata.certificatePin),
              metadata.deviceID == FileTransferCertificate.deviceID(forPin: metadata.certificatePin) else {
            throw FileTransferIdentityError.invalidMetadata
        }
        return metadata
    }

    private static func publicKeyMatches(certificate: SecCertificate, key: SecKey) -> Bool {
        guard let keyPublic = SecKeyCopyPublicKey(key),
              let certificateKey = SecCertificateCopyKey(certificate),
              let certificatePublic = SecKeyCopyPublicKey(certificateKey),
              let expected = SecKeyCopyExternalRepresentation(keyPublic, nil) as Data?,
              let actual = SecKeyCopyExternalRepresentation(certificatePublic, nil) as Data? else {
            return false
        }
        return expected == actual
    }

    private static func safeMachineName(_ value: String) -> String {
        let allowed = value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
        let name = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone" : name
    }
}
