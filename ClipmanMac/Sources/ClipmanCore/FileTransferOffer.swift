import Foundation

/// The `OFFER` frame of `file-transfer/2`: what the sender wants to hand over before a single
/// byte moves. It deliberately carries estimates rather than per-file hashes, so producing one
/// only needs a stat pass (ADR-003). Mirrors `tools/file-transfer-vectors/offer-cases.json`.
public struct FileTransferOffer: Sendable, Equatable {
    public var transferID: String
    public var operation: String
    public var payload: String
    public var layout: String
    public var rootName: String
    public var topLevel: [String]
    public var entriesEstimate: Int64?
    public var bytesEstimate: Int64?
    public var chunkSize: Int
    public var createdUnixMs: Int64
    public var expiresUnixMs: Int64

    public init(
        transferID: String = "",
        operation: String = FileTransferProtocol.operationCopy,
        payload: String = FileTransferProtocol.payloadFiles,
        layout: String = FileTransferProtocol.layoutSingleRoot,
        rootName: String = "",
        topLevel: [String] = [],
        entriesEstimate: Int64? = nil,
        bytesEstimate: Int64? = nil,
        chunkSize: Int = FileTransferProtocol.defaultChunkSize,
        createdUnixMs: Int64 = FileTransferProtocol.nowUnixMs(),
        expiresUnixMs: Int64 = FileTransferProtocol.nowUnixMs() + FileTransferProtocol.offerTTLMilliseconds
    ) {
        self.transferID = transferID
        self.operation = operation
        self.payload = payload
        self.layout = layout
        self.rootName = rootName
        self.topLevel = topLevel
        self.entriesEstimate = entriesEstimate
        self.bytesEstimate = bytesEstimate
        self.chunkSize = chunkSize
        self.createdUnixMs = createdUnixMs
        self.expiresUnixMs = expiresUnixMs
    }

    /// `expires_unix_ms` is always `created_unix_ms + 60_000`; both peers use the same rule.
    public static func expiration(createdUnixMs: Int64) -> Int64 {
        createdUnixMs + FileTransferProtocol.offerTTLMilliseconds
    }

    public func isExpired(now: Int64 = FileTransferProtocol.nowUnixMs()) -> Bool {
        now > expiresUnixMs
    }

    // MARK: - JSON

    public func toJSON() throws -> String {
        var map: [String: Any] = [
            "transfer_id": transferID,
            "operation": operation,
            "payload": payload,
            "layout": layout,
            "root_name": rootName,
            "top_level": topLevel,
            "chunk_size": chunkSize,
            "created_unix_ms": createdUnixMs,
            "expires_unix_ms": expiresUnixMs
        ]
        map["entries_estimate"] = entriesEstimate.map { NSNumber(value: $0) } ?? NSNull()
        map["bytes_estimate"] = bytesEstimate.map { NSNumber(value: $0) } ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func parse(_ json: String) throws -> FileTransferOffer {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let source = object as? [String: Any] else {
            throw FileTransferProtocolError("offer_invalid")
        }
        var offer = FileTransferOffer()
        offer.transferID = try requireString(source, "transfer_id", max: 64)
        offer.operation = string(source, "operation", FileTransferProtocol.operationCopy)
        offer.payload = string(source, "payload", FileTransferProtocol.payloadFiles)
        offer.layout = string(source, "layout", FileTransferProtocol.layoutFlat)
        offer.rootName = try requireString(source, "root_name", max: 4096)
        offer.topLevel = stringArray(source, "top_level")
        offer.entriesEstimate = optionalInt64(source, "entries_estimate")
        offer.bytesEstimate = optionalInt64(source, "bytes_estimate")
        offer.chunkSize = Int(number(source, "chunk_size")?.int64Value ?? Int64(FileTransferProtocol.defaultChunkSize))
        let created = number(source, "created_unix_ms")?.int64Value ?? 0
        offer.createdUnixMs = created
        // The wire form always carries both timestamps, but a missing expiry still follows the
        // shared `created + 60s` rule instead of silently disabling the check.
        offer.expiresUnixMs = number(source, "expires_unix_ms")?.int64Value
            ?? FileTransferOffer.expiration(createdUnixMs: created)
        return offer
    }

    // MARK: - Validation

    /// Receiver-side checks in the exact order fixed by `06-direct-send-adr.md` §3.3:
    /// payload, layout, root name, chunk size, entry count, expiry, free space. Returns the
    /// stable `reason` on refusal (the `message` is user-facing only).
    public func validate(
        limits: FileTransferLimits = FileTransferLimits(),
        now: Int64 = FileTransferProtocol.nowUnixMs(),
        availableBytes: Int64? = nil
    ) -> (reason: String, message: String)? {
        if payload != FileTransferProtocol.payloadFiles {
            return ("payload_not_supported", "The sender offered something other than files; direct send only accepts files.")
        }
        if layout != FileTransferProtocol.layoutFlat && layout != FileTransferProtocol.layoutSingleRoot {
            return ("layout_not_supported", "The sending device used a folder layout this version does not understand.")
        }
        if let reason = FileTransferPathPolicy.validateOfferRootName(rootName, limits: limits) {
            return (reason, "The sending device used an unusable top-level name.")
        }
        if chunkSize < FileTransferProtocol.minimumChunkSize || chunkSize > FileTransferProtocol.maximumChunkSize {
            return ("chunk_size_out_of_range", "The sending device proposed an unsupported chunk size.")
        }
        if let estimate = entriesEstimate, estimate > Int64(limits.maximumEntries) {
            // ADR-012.4: name the real constraint (item count, not size) and offer both
            // workarounds — compress into one archive, or send per subfolder in batches.
            return (
                "too_many_entries",
                "This selection has \(estimate) items, over the \(limits.maximumEntries)-item limit for one direct send. Compress them into a single archive first, or send them in batches by subfolder."
            )
        }
        if expiresUnixMs > 0, now > expiresUnixMs {
            return ("offer_expired", "The offer expired before it was answered.")
        }
        if let estimate = bytesEstimate, let available = availableBytes,
           available < estimate + FileTransferProtocol.diskHeadroomBytes {
            return ("no_disk_space", "There is not enough free disk space to save this selection.")
        }
        return nil
    }

    public var formattedEstimates: String {
        let entries = entriesEstimate.map { "\($0)" } ?? "unknown"
        let bytes = bytesEstimate.map { FileTransferManifest.formatBytes($0) } ?? "unknown"
        return "\(entries) item(s), \(bytes)"
    }

    // MARK: - Internals

    private static func requireString(_ dict: [String: Any], _ key: String, max: Int) throws -> String {
        guard let value = dict[key] as? String, value.utf8.count <= max else {
            throw FileTransferProtocolError("invalid_\(key)")
        }
        return value
    }

    private static func string(_ dict: [String: Any], _ key: String, _ fallback: String) -> String {
        dict[key] as? String ?? fallback
    }

    private static func number(_ dict: [String: Any], _ key: String) -> NSNumber? {
        dict[key] as? NSNumber
    }

    private static func optionalInt64(_ dict: [String: Any], _ key: String) -> Int64? {
        guard let value = dict[key], !(value is NSNull) else { return nil }
        return (value as? NSNumber)?.int64Value
    }

    private static func stringArray(_ dict: [String: Any], _ key: String) -> [String] {
        guard let values = dict[key] as? [Any] else { return [] }
        return values.compactMap { $0 as? String }
    }
}
