import CryptoKit
import Foundation

/// Streaming-friendly SHA-256/HMAC helpers shared by scanning, sending and
/// verification. Ported from `src/FileTransferHashing.cs` plus the pairing
/// proof derivation in `src/FileTransferIdentity.cs`.
public enum FileTransferHashing {
    public static let bufferBytes = 64 * 1024

    public static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    public static func sha256Hex(_ data: Data) -> String {
        FileTransferProtocol.hex(sha256(data))
    }

    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    public static func hmacSHA256(key: Data, data: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let code = HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey)
        return Data(code)
    }

    /// Compares byte arrays without leaking the mismatch position through timing.
    public static func constantTimeEquals(_ left: Data, _ right: Data) -> Bool {
        guard left.count == right.count else { return false }
        var difference = 0
        for index in left.indices {
            difference |= Int(left[index] ^ right[index])
        }
        return difference == 0
    }

    /// `entry_id = first 32 hex chars of SHA256("entry/1\x1f" + relative_path)`.
    public static func entryID(for relativePath: String) -> String {
        let seed = Data("entry/1\u{1f}".utf8) + Data(relativePath.utf8)
        return String(sha256Hex(seed).prefix(32))
    }

    /// Hashes a file in bounded reads so large selections do not load into memory.
    /// Returns the lowercase hex digest and the number of bytes actually read.
    public static func hashFileHex(_ url: URL) throws -> (digest: String, bytesRead: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        var bytesRead: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: bufferBytes) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            bytesRead += Int64(chunk.count)
        }
        return (FileTransferProtocol.hex(Array(hasher.finalize())), bytesRead)
    }

    /// Hashes exactly `count` bytes starting at `offset`; used to verify a chunk
    /// without reading the whole file again.
    public static func hashFileRegion(_ url: URL, offset: UInt64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)

        var hasher = SHA256()
        var remaining = count
        while remaining > 0 {
            let chunk = try handle.read(upToCount: min(bufferBytes, remaining)) ?? Data()
            if chunk.isEmpty {
                throw FileTransferProtocolError("file_ended_early")
            }
            hasher.update(data: chunk)
            remaining -= chunk.count
        }
        return Data(hasher.finalize())
    }
}
