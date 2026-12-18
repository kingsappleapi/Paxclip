import ClipmanCore
import Darwin
import Foundation

/// A Paxclip device advertising the file clipboard on the local network.
public struct FileTransferDiscoveredPeer: Sendable, Equatable {
    public var instance: String
    public var deviceID: String
    public var name: String
    public var address: String
    public var port: Int
    public var proto: String
    /// Capability tokens from the TXT record (`cap=...`). Empty for peers that only speak v1.
    public var caps: [String]
    /// Certificate pin published in `pin=...`; empty when the peer did not publish one.
    public var certificatePin: String
    /// True when the peer advertises `v3=1` or `v=file-transfer/3`.
    public var supportsV3: Bool
    public var lastSeenUnixMs: Int64

    public init() {
        instance = ""
        deviceID = ""
        name = ""
        address = ""
        port = 0
        proto = ""
        caps = []
        certificatePin = ""
        supportsV3 = false
        lastSeenUnixMs = 0
    }

    /// True when the peer advertises the `file-transfer/2` offer capability.
    public var supportsDirectSend: Bool { caps.contains(FileTransferProtocol.capabilityOffer) }

    /// True when the peer advertises the metadata-first v3 capability.
    public var supportsMetadataFirst: Bool { caps.contains(FileTransferProtocol.capabilityMetadataFirst) }
}

/// Finds other Paxclip devices on the LAN without a new dependency. It advertises the service name
/// from the protocol (`_clipman-file._tcp.local`) and answers the same queries the other platforms
/// send, using the QU bit so a reply comes straight back to the querier's port. Multicast delivery
/// depends on the local firewall; when discovery fails, pairing by address still works.
///
/// Every datagram is emitted once per IPv4 interface bound to that interface's address, because a
/// wildcard multicast send leaves through whichever route the kernel ranks first — often a VPN or
/// virtual adapter the other machine cannot see.
public final class FileTransferDiscovery: @unchecked Sendable {
    public static let serviceName = FileTransferProtocol.serviceType + "." + FileTransferProtocol.serviceDomain
    public static let serviceInstanceSuffix = "." + serviceName
    public static let groupAddress = FileTransferProtocol.mdnsGroupAddress
    public static let announceInterval: TimeInterval = 30
    public static let queryInterval: TimeInterval = 5
    public static let pruneInterval: TimeInterval = 120

    /// Fired whenever the visible peer list changes. Called on the discovery queue; observers must
    /// hop to their own thread.
    public var onChanged: (() -> Void)?
    /// Diagnostic log sink; the service forwards this to the app-wide runtime log.
    public var onLog: (@Sendable (String) -> Void)?
    public private(set) var lastError = ""
    public private(set) var isRunning = false

    /// Reads the running flag under the lock so the receive loop and `stop()` agree.
    static func isRunningValue(for instance: FileTransferDiscovery) -> Bool {
        instance.lock.lock()
        defer { instance.lock.unlock() }
        return instance.isRunning
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.paxclip.filetransfer.discovery", qos: .utility)
    private var peerTable: [String: FileTransferDiscoveredPeer] = [:]
    private var serviceRecords: [String: (host: String, port: Int)] = [:]
    private var textRecords: [String: [String: String]] = [:]
    private var addressRecords: [String: String] = [:]

    private var socketFD: Int32 = -1
    private var servicePort = 0
    private var deviceID = ""
    private var certificatePin = ""
    /// Advertised TXT capability tokens; the app sets `[offer]` plus the v3 capabilities.
    public var capabilities: [String] = []
    private var nameProvider: (@Sendable () -> String)?
    private var nextAnnounceAt = Date.distantPast
    private var nextQueryAt = Date.distantPast
    private var nextPruneAt = Date.distantPast

    deinit {
        stop()
    }

    /// Binds the discovery socket and starts announcing and listening. Binding prefers the
    /// project-specific port, then the standard mDNS port, then an ephemeral port (unicast only);
    /// another mDNS responder on the machine keeps 5353 to itself.
    public func start(
        port: Int,
        deviceID: String,
        certificatePin: String = "",
        nameProvider: @escaping @Sendable () -> String
    ) {
        queue.async { [weak self] in
            guard let self, !Self.isRunningValue(for: self) else { return }
            guard port > 0 else {
                self.lastError = "Paxclip could not advertise itself without a listening port."
                return
            }
            self.servicePort = port
            self.deviceID = deviceID
            self.certificatePin = certificatePin
            self.nameProvider = nameProvider
            do {
                try self.openSocket()
            } catch {
                self.lastError = "Paxclip could not start local network discovery."
                self.log("Paxclip could not start local network discovery: \(error.localizedDescription)")
                return
            }
            self.lock.lock()
            self.isRunning = true
            self.lock.unlock()
            self.nextAnnounceAt = Date()
            self.nextQueryAt = Date()
            self.nextPruneAt = Date().addingTimeInterval(Self.pruneInterval)
            self.loop()
        }
    }

    /// Stops announcing and listening. Deliberately does not hop onto the discovery queue:
    /// the receive loop runs on that serial queue, so a `sync` here would wait forever for a
    /// loop that cannot observe the stop flag. Instead the flag is flipped under the lock and
    /// `shutdown` wakes any blocked `recvfrom`, letting the loop finish and release itself.
    public func stop() {
        lock.lock()
        guard isRunning || socketFD >= 0 else {
            lock.unlock()
            return
        }
        isRunning = false
        let descriptor = socketFD
        lock.unlock()
        // Wake the receive loop; it owns the descriptor and closes it once it has exited, so
        // this thread never closes a descriptor the loop may still be using.
        if descriptor >= 0 {
            shutdown(descriptor, SHUT_RDWR)
        }
    }

    /// Sends one query immediately instead of waiting for the five-second tick. Used by the
    /// pairing dialog's Refresh button.
    public func probe() {
        queue.async { [weak self] in
            guard let self, Self.isRunningValue(for: self) else { return }
            self.sendEverywhere(Self.queryPacket(id: 0))
        }
    }

    /// A snapshot ordered by name, with stale entries pruned.
    public func peers() -> [FileTransferDiscoveredPeer] {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(now: Date())
        return peerTable.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func find(deviceID: String) -> FileTransferDiscoveredPeer? {
        guard !deviceID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return peerTable.first(where: { $0.value.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame })?.value
    }

    // MARK: - Socket

    private func openSocket() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            throw FileTransferProtocolError("discovery_socket_unavailable")
        }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        // Two Paxclip instances on one machine must both receive the same multicast stream, which
        // on Darwin requires SO_REUSEPORT rather than only SO_REUSEADDR.
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var boundToMulticastPort = false
        for candidate in [FileTransferProtocol.discoveryFallbackPort, FileTransferProtocol.mdnsPort] {
            if bind(fd: fd, port: UInt16(candidate)) {
                boundToMulticastPort = true
                break
            }
        }
        if !boundToMulticastPort {
            guard bind(fd: fd, port: 0) else {
                close(fd)
                throw FileTransferProtocolError("discovery_bind_failed")
            }
        }

        var ttl: Int32 = 255
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))
        var loop: Int32 = 1
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, socklen_t(MemoryLayout<Int32>.size))

        var joinedAny = false
        for interface in Self.ipv4Interfaces() {
            if joinGroup(fd: fd, address: interface.address) {
                joinedAny = true
            }
        }
        if !joinedAny {
            // Last resort: join on the wildcard address. Replies to direct queries still work.
            _ = joinGroup(fd: fd, address: "0.0.0.0")
        }

        lock.lock()
        socketFD = fd
        lock.unlock()
        if !boundToMulticastPort {
            log("Paxclip could not listen on the discovery port; falling back to unicast discovery only.")
        }
    }

    private func bind(fd: Int32, port: UInt16) -> Bool {
        var address = Self.sockaddrIn(address: "0.0.0.0", port: port)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    private func joinGroup(fd: Int32, address: String) -> Bool {
        var member = ip_mreq()
        member.imr_multiaddr.s_addr = inet_addr(Self.groupAddress)
        member.imr_interface.s_addr = inet_addr(address)
        let result = withUnsafePointer(to: &member) { pointer in
            setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, pointer, socklen_t(MemoryLayout<ip_mreq>.size))
        }
        return result == 0
    }

    // MARK: - Loop

    private func loop() {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: FileTransferDns.maximumPacketBytes)
        defer { buffer.deallocate() }
        // Capture the descriptor once: `stop()` may close it from another thread while this
        // loop is between waits, and a closed descriptor makes recvfrom return immediately.
        lock.lock()
        let descriptor = socketFD
        lock.unlock()
        guard descriptor >= 0 else { return }
        while Self.isRunningValue(for: self) {
            let now = Date()
            if now >= nextAnnounceAt {
                nextAnnounceAt = now.addingTimeInterval(Self.announceInterval)
                sendEverywhere(announcePacket(id: 0))
            }
            if now >= nextQueryAt {
                nextQueryAt = now.addingTimeInterval(Self.queryInterval)
                sendEverywhere(Self.queryPacket(id: 0))
            }
            if now >= nextPruneAt {
                nextPruneAt = now.addingTimeInterval(Self.pruneInterval)
                pruneAndNotify()
            }

            var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    recvfrom(descriptor, buffer, FileTransferDns.maximumPacketBytes, 0, sockaddrPointer, &fromLength)
                }
            }
            if count > 0, let messageData = Self.data(buffer, count) {
                handlePacket(messageData, from: Self.addressString(from), fromPort: Int(from.sin_port.bigEndian))
            }
        }
        lock.lock()
        if socketFD == descriptor {
            socketFD = -1
        }
        lock.unlock()
        close(descriptor)
    }

    private func handlePacket(_ data: Data, from: String, fromPort: Int) {
        guard FileTransferLocalNetworkPolicy.isAllowedLiteral(from) else { return }
        let message: FileTransferDnsMessage
        do {
            message = try FileTransferDns.decode(data)
        } catch {
            return
        }

        if !message.isResponse {
            for question in message.questions where question.name.caseInsensitiveCompare(Self.serviceName) == .orderedSame {
                let reply = announcePacket(id: message.id)
                send(reply, to: from, port: UInt16(max(1, fromPort)))
                return
            }
            return
        }

        var instances: [String] = []
        var changed = false
        lock.lock()
        for record in message.answers + message.authorities + message.additionals {
            if record.type == FileTransferDnsRecord.typePtr,
               record.name.caseInsensitiveCompare(Self.serviceName) == .orderedSame,
               record.target.hasSuffix(Self.serviceInstanceSuffix) {
                instances.append(record.target)
                continue
            }
            if record.type == FileTransferDnsRecord.typeSrv {
                serviceRecords[record.name] = (record.target, record.port)
                continue
            }
            if record.type == FileTransferDnsRecord.typeTxt {
                var values: [String: String] = [:]
                for text in record.texts {
                    guard let split = text.firstIndex(of: "="), split > text.startIndex else { continue }
                    values[String(text[text.startIndex..<split])] = String(text[text.index(after: split)...])
                }
                textRecords[record.name] = values
                continue
            }
            if record.type == FileTransferDnsRecord.typeA, !record.address.isEmpty {
                addressRecords[record.name] = record.address
            }
        }
        for instance in instances {
            if mergeLocked(instance, from: from) { changed = true }
        }
        pruneLocked(now: Date())
        unlockNotify(lock: lock, changed: changed)
    }

    /// Adds or refreshes one advertised instance. Returns whether anything observable changed.
    private func mergeLocked(_ instance: String, from: String) -> Bool {
        guard instance.localizedCaseInsensitiveContains(FileTransferProtocol.serviceType) else { return false }
        guard let texts = textRecords[instance], let id = texts["id"], !id.isEmpty else { return false }
        guard id.caseInsensitiveCompare(deviceID) != .orderedSame else { return false }
        // Both protocol generations share the `_clipman-file._tcp` service: a v2-only peer still
        // appears in the device list, while a peer advertising anything else is not ours (§5.4).
        if let version = texts["v"],
           version != FileTransferProtocol.protocolID,
           version != FileTransferProtocol.protocolIDV2,
           version != FileTransferProtocol.protocolIDV3 {
            return false
        }

        var peer = peerTable[instance] ?? FileTransferDiscoveredPeer()
        let previous = peer
        peer.instance = instance
        peer.deviceID = id
        peer.proto = texts["v"] ?? ""
        if let capList = texts["cap"], !capList.isEmpty {
            peer.caps = capList.split(separator: ",").map(String.init).filter { !$0.isEmpty }
        } else {
            peer.caps = []
        }
        peer.certificatePin = texts[FileTransferProtocol.txtPinKey] ?? ""
        peer.supportsV3 = texts[FileTransferProtocol.txtV3Key] == "1" ||
            (texts["v"] == FileTransferProtocol.protocolIDV3) ||
            peer.caps.contains(FileTransferProtocol.capabilityMetadataFirst)
        peer.name = texts["name"].flatMap { $0.isEmpty ? nil : $0 } ?? Self.name(fromInstance: instance)
        if let service = serviceRecords[instance] {
            peer.port = service.port
            if let host = addressRecords[service.host],
               !host.isEmpty,
               FileTransferLocalNetworkPolicy.isAllowedLiteral(host) {
                peer.address = host
            }
        }
        if peer.address.isEmpty,
           !from.isEmpty,
           from != "127.0.0.1",
           from != "::1",
           FileTransferLocalNetworkPolicy.isAllowedLiteral(from) {
            peer.address = from
        }
        guard !peer.address.isEmpty,
              FileTransferLocalNetworkPolicy.isAllowedLiteral(peer.address),
              peer.port > 0 else { return false }
        peer.lastSeenUnixMs = FileTransferProtocol.nowUnixMs()
        peerTable[instance] = peer
        return previous != peer
    }

    private func pruneAndNotify() {
        lock.lock()
        let changed = pruneLocked(now: Date())
        unlockNotify(lock: lock, changed: changed)
    }

    /// Removes entries not seen for two minutes. Returns whether the list changed.
    @discardableResult
    private func pruneLocked(now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-Self.pruneInterval)
        let stale = peerTable.filter { Date(timeIntervalSince1970: TimeInterval($0.value.lastSeenUnixMs) / 1000) < cutoff }
        for key in stale.keys { peerTable.removeValue(forKey: key) }
        if serviceRecords.count > 64 { serviceRecords.removeAll() }
        if textRecords.count > 64 { textRecords.removeAll() }
        if addressRecords.count > 128 { addressRecords.removeAll() }
        return !stale.isEmpty
    }

    private func unlockNotify(lock: NSLock, changed: Bool) {
        lock.unlock()
        if changed {
            onChanged?()
        }
    }

    // MARK: - Sending

    private func sendEverywhere(_ packet: Data) {
        let interfaces = Self.ipv4Interfaces()
        guard !interfaces.isEmpty else {
            send(packet, to: Self.groupAddress, port: UInt16(FileTransferProtocol.mdnsPort))
            send(packet, to: Self.groupAddress, port: UInt16(FileTransferProtocol.discoveryFallbackPort))
            return
        }
        for interface in interfaces {
            guard let sender = InterfaceSender(address: interface) else { continue }
            sender.send(packet, to: Self.groupAddress, port: UInt16(FileTransferProtocol.mdnsPort))
            sender.send(packet, to: Self.groupAddress, port: UInt16(FileTransferProtocol.discoveryFallbackPort))
            if let broadcast = Self.broadcastAddress(for: interface.address) {
                sender.send(packet, to: broadcast, port: UInt16(FileTransferProtocol.discoveryFallbackPort))
            }
        }
    }

    private func send(_ packet: Data, to host: String, port: UInt16) {
        guard socketFD >= 0, !host.isEmpty, port > 0 else { return }
        var address = Self.sockaddrIn(address: host, port: port)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                sendto(socketFD, [UInt8](packet), packet.count, 0, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    // MARK: - Packets

    /// The DNS-SD query with the unicast-response bit, matching the other platforms byte for byte.
    public static func queryPacket(id: Int = 0) -> Data {
        var message = FileTransferDnsMessage()
        message.id = id
        message.recursionDesired = false
        var question = FileTransferDnsRecord()
        question.name = serviceName
        question.type = FileTransferDnsRecord.typePtr
        question.recordClass = 1 | 0x8000
        message.questions.append(question)
        return (try? FileTransferDns.encode(message)) ?? Data()
    }

    public static func announcePacket(
        id: Int,
        instance: String,
        host: String,
        port: Int,
        deviceID: String,
        name: String,
        address: String,
        capabilities: [String] = [],
        certificatePin: String = ""
    ) -> Data {
        var message = FileTransferDnsMessage()
        message.id = id
        // An announcement is always a response, whether it answers a query (id != 0) or is a
        // spontaneous multicast update (id == 0).
        message.isResponse = true
        message.authoritative = true

        var ptr = FileTransferDnsRecord()
        ptr.name = serviceName
        ptr.type = FileTransferDnsRecord.typePtr
        ptr.recordClass = 1
        ptr.ttl = 120
        ptr.target = instance
        message.answers.append(ptr)

        var srv = FileTransferDnsRecord()
        srv.name = instance
        srv.type = FileTransferDnsRecord.typeSrv
        srv.recordClass = 1
        srv.ttl = 120
        srv.priority = 0
        srv.weight = 0
        srv.port = port
        srv.target = host
        message.answers.append(srv)

        var txt = FileTransferDnsRecord()
        txt.name = instance
        txt.type = FileTransferDnsRecord.typeTxt
        txt.recordClass = 1
        txt.ttl = 120
        // Keep the three v1 keys first so older implementations keep decoding the record.
        var texts = ["v=" + FileTransferProtocol.protocolID, "id=" + deviceID, "name=" + name]
        let tokens = capabilities.filter { !$0.isEmpty }
        if !tokens.isEmpty {
            texts.append("cap=" + tokens.joined(separator: ","))
        }
        texts.append("v3=1")
        if certificatePin.count == 64 {
            texts.append("pin=" + certificatePin.lowercased())
        }
        txt.texts = texts
        message.answers.append(txt)

        if !address.isEmpty {
            var a = FileTransferDnsRecord()
            a.name = host
            a.type = FileTransferDnsRecord.typeA
            a.recordClass = 1
            a.ttl = 120
            a.address = address
            message.additionals.append(a)
        }
        return (try? FileTransferDns.encode(message)) ?? Data()
    }

    /// The advertisement this device sends: instance `<safe name>._clipman-file._tcp.local`,
    /// SRV target `<safe name>-clipman.local`, TXT carrying protocol, id and display name.
    public func announcePacket(id: Int) -> Data {
        let rawName = nameProvider?() ?? ""
        let safe = Self.safeInstanceName(rawName)
        let instance = safe + Self.serviceInstanceSuffix
        let host = (safe + "-clipman.local").lowercased()
        return Self.announcePacket(
            id: id,
            instance: instance,
            host: host,
            port: servicePort,
            deviceID: deviceID,
            name: safe,
            address: Self.localAddress() ?? "",
            capabilities: capabilities,
            certificatePin: certificatePin
        )
    }

    /// Device names become DNS labels: `.` `\` `/` are replaced and the label is capped at 48
    /// characters so the full instance name stays well inside DNS limits.
    public static func safeInstanceName(_ value: String) -> String {
        var safe = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty { safe = "Paxclip" }
        for character in [".", "\\", "/"] {
            safe = safe.replacingOccurrences(of: character, with: "-")
        }
        if safe.count > 48 {
            safe = String(safe.prefix(48))
        }
        return safe
    }

    static func name(fromInstance instance: String) -> String {
        var value = instance
        if value.hasSuffix(Self.serviceInstanceSuffix) {
            value = String(value.dropLast(Self.serviceInstanceSuffix.count))
        }
        if value.hasSuffix(".") { value = String(value.dropLast()) }
        return value
    }

    // MARK: - Addresses

    private static func sockaddrIn(address: String, port: UInt16) -> sockaddr_in {
        var result = sockaddr_in()
        result.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        result.sin_family = sa_family_t(AF_INET)
        result.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &result.sin_addr)
        return result
    }

    private static func addressString(_ address: sockaddr_in) -> String {
        guard address.sin_family == sa_family_t(AF_INET) else { return "" }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var addr = address.sin_addr
        let result = withUnsafePointer(to: &addr) { pointer in
            inet_ntop(AF_INET, pointer, &buffer, socklen_t(buffer.count))
        }
        guard result != nil else { return "" }
        return Self.string(from: buffer)
    }

    /// Reads a NUL-terminated C string without the deprecated `String(cString:)` initializer.
    static func string(from buffer: [CChar]) -> String {
        let prefix = buffer.prefix(while: { $0 != 0 })
        return String(bytes: prefix.map { UInt8(bitPattern: $0) }, encoding: .utf8) ?? ""
    }

    /// Reads a fixed-width C string field such as `ifaddrs.ifa_name`.
    static func string(from pointer: UnsafePointer<CChar>, maximumLength: Int) -> String {
        let length = strnlen(pointer, maximumLength)
        guard length > 0 else { return "" }
        let bytes = UnsafeRawBufferPointer(start: pointer, count: length)
        return String(bytes: Array(bytes), encoding: .utf8) ?? ""
    }

    private static func data(_ pointer: UnsafeMutablePointer<UInt8>, _ count: Int) -> Data? {
        guard count > 0 else { return nil }
        return Data(bytes: pointer, count: count)
    }

    struct InterfaceAddress: Sendable, Equatable {
        let name: String
        let address: String
    }

    /// Every up, non-loopback IPv4 address, preferring real network adapters over virtual ones.
    static func ipv4Interfaces() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result: [InterfaceAddress] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ip = Self.string(from: hostname)
            guard FileTransferLocalNetworkPolicy.isAllowedNonLoopbackIPv4(ip) else { continue }
            var nameTuple = interface.ifa_name
            let name = withUnsafePointer(to: &nameTuple) { tuplePointer in
                tuplePointer.withMemoryRebound(to: CChar.self, capacity: 64) { charPointer in
                    Self.string(from: charPointer, maximumLength: 64)
                }
            }
            result.append(InterfaceAddress(name: name, address: ip))
        }
        return result
    }

    /// The address a peer should use to reach this machine: the primary route's source address,
    /// falling back to the first usable interface address.
    public static func localAddress() -> String? {
        var address: String?
        for target in ["10.255.255.255", "192.168.0.1", "172.16.0.1"] {
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var destination = sockaddrIn(address: target, port: 9)
            let connected = withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if connected == 0 {
                var local = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let got = withUnsafeMutablePointer(to: &local) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                        getsockname(fd, sockaddrPointer, &length)
                    }
                }
                if got == 0 {
                    let candidate = addressString(local)
                    if !candidate.isEmpty, FileTransferLocalNetworkPolicy.isAllowedNonLoopbackIPv4(candidate) {
                        address = candidate
                        break
                    }
                }
            }
        }
        return address ?? ipv4Interfaces().first?.address
    }

    static func broadcastAddress(for address: String) -> String? {
        let parts = address.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        // The subnet mask is not exposed by getifaddrs on every interface; a class C directed
        // broadcast derived from the address covers the common home and office networks.
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4 else { return nil }
        return "\(octets[0]).\(octets[1]).\(octets[2]).255"
    }

    private func log(_ message: String) {
        onLog?(message)
    }
}

/// A short-lived UDP socket bound to one interface, used so multicast and subnet broadcasts leave
/// through that interface instead of the kernel's default route.
private final class InterfaceSender {
    private let fd: Int32

    init?(address interface: FileTransferDiscovery.InterfaceAddress) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var broadcast: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))
        var bindAddress = sockaddr_in()
        bindAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddress.sin_family = sa_family_t(AF_INET)
        bindAddress.sin_port = 0
        inet_pton(AF_INET, interface.address, &bindAddress.sin_addr)
        let bound = withUnsafePointer(to: &bindAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            return nil
        }
        var ttl: Int32 = 255
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))
        var loop: Int32 = 1
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, socklen_t(MemoryLayout<Int32>.size))
        var multicastInterface = in_addr()
        inet_pton(AF_INET, interface.address, &multicastInterface)
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &multicastInterface, socklen_t(MemoryLayout<in_addr>.size))
        self.fd = fd
    }

    deinit { close(fd) }

    func send(_ packet: Data, to host: String, port: UInt16) {
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &target.sin_addr)
        _ = withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                sendto(fd, [UInt8](packet), packet.count, 0, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
