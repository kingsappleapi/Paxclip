import Foundation

public struct FileTransferPairedDevice: Codable, Sendable, Equatable {
    public var deviceID: String
    public var name: String
    public var certificatePin: String
    public var address: String
    public var port: Int
    public var pairedUnixMs: Int64
    public var lastSeenUnixMs: Int64
    public var preferred: Bool

    public init(
        deviceID: String = "",
        name: String = "",
        certificatePin: String = "",
        address: String = "",
        port: Int = 0,
        pairedUnixMs: Int64 = 0,
        lastSeenUnixMs: Int64 = 0,
        preferred: Bool = false
    ) {
        self.deviceID = deviceID
        self.name = name
        self.certificatePin = certificatePin
        self.address = address
        self.port = port
        self.pairedUnixMs = pairedUnixMs
        self.lastSeenUnixMs = lastSeenUnixMs
        self.preferred = preferred
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case name
        case certificatePin = "certificate_pin"
        case address
        case port
        case pairedUnixMs = "paired_unix_ms"
        case lastSeenUnixMs = "last_seen_unix_ms"
        case preferred
    }
}

/// The list of devices this Mac will exchange files with. Only a device whose
/// certificate pin is stored here is trusted. Ported from
/// `src/FileTransferIdentity.cs` (`FileTransferTrustStore`).
public final class FileTransferTrustStore {
    public static let fileName = "paired-devices.json"

    private let fileURL: URL
    private let lock = NSLock()
    private var devices: [FileTransferPairedDevice] = []

    public var path: String { fileURL.path }

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent(Self.fileName)
        load()
    }

    private struct Document: Codable {
        var version: Int
        var devices: [FileTransferPairedDevice]
    }

    public func load() {
        lock.lock()
        defer { lock.unlock() }
        devices = []
        guard let data = try? Data(contentsOf: fileURL),
              let document = try? JSONDecoder().decode(Document.self, from: data) else { return }
        devices = document.devices
            .filter { $0.certificatePin.count == 64 && !$0.deviceID.isEmpty }
            .map { device in
                var sanitized = device
                if !sanitized.address.isEmpty && !FileTransferLocalNetworkPolicy.isAllowedLiteral(sanitized.address) {
                    sanitized.address = ""
                    sanitized.port = 0
                }
                return sanitized
            }
    }

    public func snapshot() -> [FileTransferPairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return devices
    }

    public func findByPin(_ pin: String) -> FileTransferPairedDevice? {
        guard !pin.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return devices.first { $0.certificatePin.caseInsensitiveCompare(pin) == .orderedSame }
    }

    public func findByID(_ deviceID: String) -> FileTransferPairedDevice? {
        guard !deviceID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return devices.first { $0.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame }
    }

    public func isTrusted(_ pin: String) -> Bool {
        findByPin(pin) != nil
    }

    @discardableResult
    public func upsert(
        pin: String,
        deviceID: String,
        name: String,
        address: String,
        port: Int,
        now: Int64 = FileTransferProtocol.nowUnixMs()
    ) throws -> FileTransferPairedDevice {
        guard !pin.isEmpty else { throw FileTransferProtocolError("certificate_pin_required") }
        lock.lock()
        defer { lock.unlock() }

        let index = devices.firstIndex { $0.certificatePin.caseInsensitiveCompare(pin) == .orderedSame }
        let resultIndex: Int
        if let index {
            if !name.isEmpty { devices[index].name = name }
            if !deviceID.isEmpty { devices[index].deviceID = deviceID }
            resultIndex = index
        } else {
            let device = FileTransferPairedDevice(
                deviceID: deviceID.isEmpty ? FileTransferCertificate.deviceID(forPin: pin) : deviceID,
                name: name.isEmpty ? "Paxclip device" : name,
                certificatePin: pin,
                pairedUnixMs: now,
                preferred: devices.isEmpty
            )
            devices.append(device)
            resultIndex = devices.count - 1
        }
        if !address.isEmpty && FileTransferLocalNetworkPolicy.isAllowedLiteral(address) {
            devices[resultIndex].address = address
            devices[resultIndex].port = port
        }
        devices[resultIndex].lastSeenUnixMs = now
        try saveLocked()
        return devices[resultIndex]
    }

    @discardableResult
    public func remove(deviceID: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = devices.count
        devices.removeAll { $0.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame }
        guard devices.count != before else { return false }
        if !devices.contains(where: \.preferred), let firstIndex = devices.indices.first {
            devices[firstIndex].preferred = true
        }
        try saveLocked()
        return true
    }

    public func setPreferred(deviceID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        for index in devices.indices {
            devices[index].preferred = devices[index].deviceID.caseInsensitiveCompare(deviceID) == .orderedSame
        }
        try saveLocked()
    }

    public func preferredDevice() -> FileTransferPairedDevice? {
        lock.lock()
        defer { lock.unlock() }
        return devices.first { $0.preferred } ?? devices.first
    }

    public func noteAddress(deviceID: String, address: String, port: Int, now: Int64 = FileTransferProtocol.nowUnixMs()) throws {
        guard !deviceID.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let index = devices.firstIndex(where: { $0.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame }) else { return }
        if !address.isEmpty && FileTransferLocalNetworkPolicy.isAllowedLiteral(address) {
            devices[index].address = address
            devices[index].port = port
        }
        devices[index].lastSeenUnixMs = now
        try saveLocked()
    }

    private func saveLocked() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let document = Document(version: 1, devices: devices)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: [.atomic])
    }
}
