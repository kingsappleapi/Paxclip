import Foundation

/// One DNS resource record in the mDNS subset Paxclip uses. Only A, PTR, TXT and SRV are needed to
/// advertise `_clipman-file._tcp.local`. Ported from `src/FileTransferDns.cs`.
public struct FileTransferDnsRecord: Sendable, Equatable {
    public static let typeA = 1
    public static let typePtr = 12
    public static let typeTxt = 16
    public static let typeSrv = 33

    public var name: String
    public var type: Int
    public var recordClass: Int
    public var ttl: Int
    public var target: String
    public var port: Int
    public var priority: Int
    public var weight: Int
    public var text: String
    public var texts: [String]
    public var address: String

    public init() {
        name = ""
        type = 0
        recordClass = 0
        ttl = 0
        target = ""
        port = 0
        priority = 0
        weight = 0
        text = ""
        texts = []
        address = ""
    }
}

/// A decoded or soon-to-be-encoded DNS message.
public struct FileTransferDnsMessage: Sendable, Equatable {
    public var id: Int
    public var isResponse: Bool
    public var opcode: Int
    public var authoritative: Bool
    public var truncated: Bool
    public var recursionDesired: Bool
    public var recursionAvailable: Bool
    public var responseCode: Int
    public var questions: [FileTransferDnsRecord]
    public var answers: [FileTransferDnsRecord]
    public var authorities: [FileTransferDnsRecord]
    public var additionals: [FileTransferDnsRecord]

    public init() {
        id = 0
        isResponse = false
        opcode = 0
        authoritative = false
        truncated = false
        recursionDesired = false
        recursionAvailable = false
        responseCode = 0
        questions = []
        answers = []
        authorities = []
        additionals = []
    }
}

public struct FileTransferDnsInvalidData: Error, CustomStringConvertible, Equatable {
    public let message: String
    public var description: String { message }

    init(_ message: String) {
        self.message = message
    }
}

/// The DNS wire subset mDNS needs: names with compression pointers, PTR, SRV, TXT and A records.
/// Written here rather than taken from a library so no new dependency is added and every platform
/// can produce byte-identical packets for the shared test vectors. Ported from
/// `src/FileTransferDns.cs`; the encodings must stay identical across platforms.
public enum FileTransferDns {
    public static let maximumPacketBytes = 9000
    public static let maximumNameLength = 255
    private static let maximumPointerJumps = 16

    public static func encode(_ message: FileTransferDnsMessage) throws -> Data {
        var output = Data()
        appendUInt16(&output, UInt16(truncatingIfNeeded: message.id))
        var flags: UInt16 = 0
        if message.isResponse { flags |= 0x8000 }
        flags |= UInt16(message.opcode & 0x0F) << 11
        if message.authoritative { flags |= 0x0400 }
        if message.truncated { flags |= 0x0200 }
        if message.recursionDesired { flags |= 0x0100 }
        if message.recursionAvailable { flags |= 0x0080 }
        flags |= UInt16(message.responseCode & 0x0F)
        appendUInt16(&output, flags)
        appendUInt16(&output, UInt16(message.questions.count))
        appendUInt16(&output, UInt16(message.answers.count))
        appendUInt16(&output, UInt16(message.authorities.count))
        appendUInt16(&output, UInt16(message.additionals.count))

        for question in message.questions {
            try appendName(&output, question.name)
            appendUInt16(&output, UInt16(question.type))
            appendUInt16(&output, UInt16(question.recordClass))
        }
        for record in message.answers { try appendRecord(&output, record) }
        for record in message.authorities { try appendRecord(&output, record) }
        for record in message.additionals { try appendRecord(&output, record) }

        guard output.count <= maximumPacketBytes else {
            throw FileTransferDnsInvalidData("The DNS packet exceeded the maximum size Paxclip will send.")
        }
        return output
    }

    public static func decode(_ data: Data) throws -> FileTransferDnsMessage {
        guard data.count >= 12 else {
            throw FileTransferDnsInvalidData("A DNS packet was shorter than its header.")
        }
        guard data.count <= maximumPacketBytes else {
            throw FileTransferDnsInvalidData("A DNS packet was too large.")
        }
        var message = FileTransferDnsMessage()
        var position = 0
        message.id = Int(try readUInt16(data, &position))
        let flags = try readUInt16(data, &position)
        message.isResponse = (flags & 0x8000) != 0
        message.opcode = Int((flags >> 11) & 0x0F)
        message.authoritative = (flags & 0x0400) != 0
        message.truncated = (flags & 0x0200) != 0
        message.recursionDesired = (flags & 0x0100) != 0
        message.recursionAvailable = (flags & 0x0080) != 0
        message.responseCode = Int(flags & 0x0F)
        let questionCount = Int(try readUInt16(data, &position))
        let answerCount = Int(try readUInt16(data, &position))
        let authorityCount = Int(try readUInt16(data, &position))
        let additionalCount = Int(try readUInt16(data, &position))
        guard questionCount <= 64, answerCount <= 256, authorityCount <= 64, additionalCount <= 256 else {
            throw FileTransferDnsInvalidData("A DNS packet declared an unreasonable record count.")
        }
        // A packet with no questions and no records carries nothing; treating it as valid only
        // invites treating stale zero-filled buffers as mDNS traffic.
        guard questionCount + answerCount + authorityCount + additionalCount > 0 else {
            throw FileTransferDnsInvalidData("A DNS packet declared no questions or records.")
        }

        for _ in 0..<questionCount {
            var question = FileTransferDnsRecord()
            question.name = try readName(data, data.count, &position)
            question.type = Int(try readUInt16(data, &position))
            question.recordClass = Int(try readUInt16(data, &position))
            message.questions.append(question)
        }
        for _ in 0..<answerCount { message.answers.append(try readRecord(data, data.count, &position)) }
        for _ in 0..<authorityCount { message.authorities.append(try readRecord(data, data.count, &position)) }
        for _ in 0..<additionalCount { message.additionals.append(try readRecord(data, data.count, &position)) }
        return message
    }

    // MARK: - Record writing

    private static func appendRecord(_ stream: inout Data, _ record: FileTransferDnsRecord) throws {
        try appendName(&stream, record.name)
        appendUInt16(&stream, UInt16(record.type))
        appendUInt16(&stream, UInt16(record.recordClass == 0 ? 1 : record.recordClass))
        let ttl = min(max(record.ttl, 0), Int(Int32.max))
        appendUInt32(&stream, UInt32(ttl))
        let start = stream.count
        appendUInt16(&stream, 0)
        switch record.type {
        case FileTransferDnsRecord.typePtr:
            try appendName(&stream, record.target)
        case FileTransferDnsRecord.typeSrv:
            appendUInt16(&stream, UInt16(min(max(record.priority, 0), 65535)))
            appendUInt16(&stream, UInt16(min(max(record.weight, 0), 65535)))
            appendUInt16(&stream, UInt16(truncatingIfNeeded: record.port))
            try appendName(&stream, record.target)
        case FileTransferDnsRecord.typeTxt:
            let texts = record.texts.isEmpty ? [record.text] : record.texts
            for text in texts {
                let bytes = Array(text.utf8)
                guard bytes.count <= 255 else {
                    throw FileTransferDnsInvalidData("A TXT string exceeded 255 bytes.")
                }
                stream.append(UInt8(bytes.count))
                stream.append(contentsOf: bytes)
            }
        case FileTransferDnsRecord.typeA:
            let parts = record.address.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4 else {
                throw FileTransferDnsInvalidData("An A record needs an IPv4 address.")
            }
            for part in parts {
                guard let value = Int(part), value >= 0, value <= 255 else {
                    throw FileTransferDnsInvalidData("An A record needs a valid IPv4 address.")
                }
                stream.append(UInt8(value))
            }
        default:
            throw FileTransferDnsInvalidData("Unsupported DNS record type: \(record.type)")
        }
        let length = stream.count - start - 2
        stream[start] = UInt8((length >> 8) & 0xFF)
        stream[start + 1] = UInt8(length & 0xFF)
    }

    private static func appendName(_ stream: inout Data, _ name: String) throws {
        let value = name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if value.isEmpty {
            stream.append(0)
            return
        }
        let bytes = Array(value.utf8)
        guard bytes.count <= maximumNameLength - 2 else {
            throw FileTransferDnsInvalidData("A DNS name was longer than 255 bytes.")
        }
        var offset = 0
        while offset < bytes.count {
            var dot = -1
            for index in offset..<bytes.count where bytes[index] == UInt8(ascii: ".") {
                dot = index
                break
            }
            let end = dot < 0 ? bytes.count : dot
            let length = end - offset
            guard length > 0 else {
                throw FileTransferDnsInvalidData("A DNS name contained an empty label.")
            }
            guard length <= 63 else {
                throw FileTransferDnsInvalidData("A DNS label was longer than 63 bytes.")
            }
            stream.append(UInt8(length))
            stream.append(contentsOf: bytes[offset..<end])
            offset = dot < 0 ? bytes.count : dot + 1
        }
        stream.append(0)
    }

    private static func readRecord(_ data: Data, _ limit: Int, _ position: inout Int) throws -> FileTransferDnsRecord {
        var record = FileTransferDnsRecord()
        record.name = try readName(data, limit, &position)
        record.type = Int(try readUInt16(data, &position))
        record.recordClass = Int(try readUInt16(data, &position))
        record.ttl = Int(try readUInt32(data, &position))
        let length = Int(try readUInt16(data, &position))
        guard position + length <= limit else {
            throw FileTransferDnsInvalidData("A DNS record overran the packet.")
        }
        let end = position + length
        switch record.type {
        case FileTransferDnsRecord.typePtr:
            record.target = try readName(data, end, &position)
        case FileTransferDnsRecord.typeSrv:
            record.priority = Int(try readUInt16(data, &position))
            record.weight = Int(try readUInt16(data, &position))
            record.port = Int(try readUInt16(data, &position))
            record.target = try readName(data, end, &position)
        case FileTransferDnsRecord.typeTxt:
            while position < end {
                let count = Int(data[position])
                position += 1
                if count == 0 {
                    record.texts.append("")
                    continue
                }
                guard position + count <= end else {
                    throw FileTransferDnsInvalidData("A TXT string overran its record.")
                }
                record.texts.append(String(decoding: data[position..<(position + count)], as: UTF8.self))
                position += count
            }
            record.text = record.texts.first ?? ""
        case FileTransferDnsRecord.typeA:
            guard length == 4, position + 4 <= end else {
                throw FileTransferDnsInvalidData("An A record must be four bytes.")
            }
            record.address = "\(data[position]).\(data[position + 1]).\(data[position + 2]).\(data[position + 3])"
            position += 4
        default:
            // Unknown types are ignored rather than treated as an error, as mDNS requires.
            break
        }
        position = end
        return record
    }

    /// Reads a possibly compressed name. `limit` is the end of the record being parsed so a pointer
    /// cannot wander past it; jumps are bounded to reject hostile packets.
    private static func readName(_ data: Data, _ limit: Int, _ position: inout Int) throws -> String {
        var builder: [String] = []
        var cursor = position
        var jumps = 0
        var jumped = false
        while true {
            guard cursor < limit else {
                throw FileTransferDnsInvalidData("A DNS name overran the packet.")
            }
            let count = Int(data[cursor])
            if count == 0 {
                cursor += 1
                if !jumped { position = cursor }
                break
            }
            if (count & 0xC0) == 0xC0 {
                guard cursor + 1 < limit else {
                    throw FileTransferDnsInvalidData("A DNS pointer was truncated.")
                }
                let pointer = ((count & 0x3F) << 8) | Int(data[cursor + 1])
                if !jumped { position = cursor + 2 }
                jumped = true
                jumps += 1
                guard jumps <= maximumPointerJumps, pointer < limit else {
                    throw FileTransferDnsInvalidData("A DNS name used an unusable compression pointer.")
                }
                cursor = pointer
                continue
            }
            guard (count & 0xC0) == 0 else {
                throw FileTransferDnsInvalidData("A DNS label used an unsupported length form.")
            }
            cursor += 1
            guard cursor + count <= limit else {
                throw FileTransferDnsInvalidData("A DNS label overran the packet.")
            }
            builder.append(String(decoding: data[cursor..<(cursor + count)], as: UTF8.self))
            cursor += count
            guard builder.joined(separator: ".").utf8.count <= maximumNameLength else {
                throw FileTransferDnsInvalidData("A DNS name was too long.")
            }
        }
        return builder.joined(separator: ".")
    }

    // MARK: - Primitives

    private static func appendUInt16(_ stream: inout Data, _ value: UInt16) {
        stream.append(UInt8((value >> 8) & 0xFF))
        stream.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32(_ stream: inout Data, _ value: UInt32) {
        stream.append(UInt8((value >> 24) & 0xFF))
        stream.append(UInt8((value >> 16) & 0xFF))
        stream.append(UInt8((value >> 8) & 0xFF))
        stream.append(UInt8(value & 0xFF))
    }

    private static func readUInt16(_ data: Data, _ position: inout Int) throws -> UInt16 {
        guard position + 2 <= data.count else {
            throw FileTransferDnsInvalidData("A DNS packet ended unexpectedly.")
        }
        let value = (UInt16(data[position]) << 8) | UInt16(data[position + 1])
        position += 2
        return value
    }

    private static func readUInt32(_ data: Data, _ position: inout Int) throws -> UInt32 {
        guard position + 4 <= data.count else {
            throw FileTransferDnsInvalidData("A DNS packet ended unexpectedly.")
        }
        let value = (UInt32(data[position]) << 24) | (UInt32(data[position + 1]) << 16)
            | (UInt32(data[position + 2]) << 8) | UInt32(data[position + 3])
        position += 4
        return value
    }
}
