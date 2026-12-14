import CryptoKit
import Foundation

/// Minimal DER encoder used to build the device's self-signed ECDSA P-256
/// certificate. Apple platforms have no public API that creates a certificate,
/// so the X.509 structure is assembled here and signed by the caller's key.
/// Only the fields the protocol needs are emitted; the resulting bytes are
/// parseable by `SecCertificateCreateWithData`.
public enum FileTransferASN1 {
    public static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        var value = count
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    public static func element(tag: UInt8, content: Data) -> Data {
        var result = Data([tag])
        result.append(length(content.count))
        result.append(content)
        return result
    }

    public static func sequence(_ items: [Data]) -> Data {
        element(tag: 0x30, content: items.reduce(Data()) { $0 + $1 })
    }

    public static func set(_ items: [Data]) -> Data {
        element(tag: 0x31, content: items.reduce(Data()) { $0 + $1 })
    }

    public static func explicit(_ tag: UInt8, _ content: Data) -> Data {
        element(tag: tag, content: content)
    }

    public static func integer(_ value: Int) -> Data {
        guard value > 0 else { return element(tag: 0x02, content: Data([0])) }
        var bytes: [UInt8] = []
        var remaining = value
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return unsignedInteger(Data(bytes))
    }

    public static func unsignedInteger(_ bytes: Data) -> Data {
        var value = [UInt8](bytes)
        while value.count > 1, value[0] == 0, value[1] & 0x80 == 0 { value.removeFirst() }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return element(tag: 0x02, content: Data(value))
    }

    public static func bitString(_ bytes: Data, unusedBits: UInt8 = 0) -> Data {
        element(tag: 0x03, content: Data([unusedBits]) + bytes)
    }

    public static func octetString(_ bytes: Data) -> Data {
        element(tag: 0x04, content: bytes)
    }

    public static func boolean(_ value: Bool) -> Data {
        element(tag: 0x01, content: Data([value ? 0xFF : 0]))
    }

    public static func utf8String(_ text: String) -> Data {
        element(tag: 0x0C, content: Data(text.utf8))
    }

    public static func objectIdentifier(_ dotted: String) -> Data {
        let arcs = dotted.split(separator: ".").compactMap { Int($0) }
        guard arcs.count >= 2 else { return element(tag: 0x06, content: Data()) }
        var content: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) { content.append(contentsOf: base128(arc)) }
        return element(tag: 0x06, content: Data(content))
    }

    /// UTCTime for 1950–2049, GeneralizedTime outside that range.
    public static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = components.year ?? 1970
        let twoDigits = String(format: "%02d", year % 100)
        let rest = String(format: "%02d%02d%02d%02d%02d",
                          components.month ?? 1, components.day ?? 1,
                          components.hour ?? 0, components.minute ?? 0, components.second ?? 0)
        if (1950...2049).contains(year) {
            return element(tag: 0x17, content: Data("\(twoDigits)\(rest)Z".utf8))
        }
        return element(tag: 0x18, content: Data(String(format: "%04d%@", year, "\(rest)Z").utf8))
    }

    private static func base128(_ value: Int) -> [UInt8] {
        var groups: [UInt8] = []
        var remaining = value
        while remaining > 0 {
            groups.append(UInt8(remaining & 0x7F))
            remaining >>= 7
        }
        if groups.isEmpty { groups = [0] }
        var result = [UInt8](repeating: 0, count: groups.count)
        for index in 0..<groups.count {
            result[index] = groups[groups.count - 1 - index] | (index == groups.count - 1 ? 0 : 0x80)
        }
        return result
    }
}

public enum FileTransferCertificate {
    public static let signatureAlgorithmOID = "1.2.840.10045.4.3.2"
    public static let clientAuthOID = "1.3.6.1.5.5.7.3.2"
    public static let serverAuthOID = "1.3.6.1.5.5.7.3.1"

    /// Builds the full DER certificate. `sign` receives the SHA-256 digest of
    /// the TBS block and must return a DER-encoded ECDSA signature, which is
    /// exactly what `SecKeyCreateSignature` produces.
    public static func buildDER(
        commonName: String,
        publicKeyPoint: Data,
        notBefore: Date,
        notAfter: Date,
        serial: Data,
        sign: (Data) throws -> Data
    ) throws -> Data {
        let algorithm = FileTransferASN1.sequence([
            FileTransferASN1.objectIdentifier(signatureAlgorithmOID)
        ])
        let name = FileTransferASN1.sequence([
            FileTransferASN1.set([
                FileTransferASN1.sequence([
                    FileTransferASN1.objectIdentifier("2.5.4.3"),
                    FileTransferASN1.utf8String(commonName)
                ])
            ])
        ])
        let validity = FileTransferASN1.sequence([
            FileTransferASN1.time(notBefore),
            FileTransferASN1.time(notAfter)
        ])
        let publicKeyInfo = FileTransferASN1.sequence([
            FileTransferASN1.sequence([
                FileTransferASN1.objectIdentifier("1.2.840.10045.2.1"),
                FileTransferASN1.objectIdentifier("1.2.840.10045.3.1.7")
            ]),
            FileTransferASN1.bitString(publicKeyPoint)
        ])

        // basicConstraints: cA defaults to false when omitted.
        let basicConstraints = FileTransferASN1.sequence([
            FileTransferASN1.objectIdentifier("2.5.29.19"),
            FileTransferASN1.boolean(true),
            FileTransferASN1.octetString(FileTransferASN1.sequence([]))
        ])
        // keyUsage: digitalSignature (bit 0) + keyEncipherment (bit 2) = 0xA0, 5 unused bits.
        let keyUsage = FileTransferASN1.sequence([
            FileTransferASN1.objectIdentifier("2.5.29.15"),
            FileTransferASN1.boolean(true),
            FileTransferASN1.octetString(FileTransferASN1.bitString(Data([0xA0]), unusedBits: 5))
        ])
        let extendedKeyUsage = FileTransferASN1.sequence([
            FileTransferASN1.objectIdentifier("2.5.29.37"),
            FileTransferASN1.octetString(FileTransferASN1.sequence([
                FileTransferASN1.objectIdentifier(clientAuthOID),
                FileTransferASN1.objectIdentifier(serverAuthOID)
            ]))
        ])

        let tbs = FileTransferASN1.sequence([
            FileTransferASN1.explicit(0xA0, FileTransferASN1.integer(2)),
            FileTransferASN1.unsignedInteger(serial),
            algorithm,
            name,
            validity,
            name,
            publicKeyInfo,
            FileTransferASN1.explicit(0xA3, FileTransferASN1.sequence([
                basicConstraints, keyUsage, extendedKeyUsage
            ]))
        ])
        let digest = Data(SHA256.hash(data: tbs))
        let signature = try sign(digest)
        return FileTransferASN1.sequence([tbs, algorithm, FileTransferASN1.bitString(signature)])
    }

    /// SHA-256 of the whole certificate DER, lowercase hex.
    public static func pin(certificateDER: Data) -> String {
        FileTransferHashing.sha256Hex(certificateDER)
    }

    /// `did:clipman:cert:` plus the first 32 hex characters of the pin.
    public static func deviceID(forPin pin: String) -> String {
        "did:clipman:cert:" + pin.prefix(32)
    }

    /// Matches `SafeCommonName` in the Windows implementation.
    public static func safeCommonName(_ name: String) -> String {
        var builder = ""
        for character in name {
            if ",=+;<>\"#".contains(character) {
                builder.append(" ")
            } else {
                builder.append(character)
            }
        }
        var value = builder.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = "Paxclip" }
        if value.count > 48 { value = String(value.prefix(48)) }
        return value
    }
}
