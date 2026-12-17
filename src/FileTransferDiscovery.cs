using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace Clipman
{
    internal sealed class FileTransferDiscoveredPeer
    {
        public string Instance;
        public string DeviceId;
        public string Name;
        public string Address;
        public int Port;
        public DateTime SeenUtc;
        /// <summary>
        /// True when the peer advertised the direct-send capability in its TXT record. Discovery alone
        /// decides whether the Send to device action is offered; it never implies trust.
        /// </summary>
        public bool SupportsOffer;
        /// <summary>
        /// The certificate pin the peer published, or empty. It is only ever compared with the pin
        /// already stored while pairing: discovery never creates trust, it can only contradict it.
        /// </summary>
        public string CertificatePin;
        /// <summary>True when the peer advertised that it speaks the metadata-first protocol.</summary>
        public bool SupportsMetadataFirst;

        public FileTransferDiscoveredPeer()
        {
            Instance = string.Empty;
            DeviceId = string.Empty;
            Name = string.Empty;
            Address = string.Empty;
            CertificatePin = string.Empty;
            SeenUtc = DateTime.UtcNow;
        }

        public FileTransferDiscoveredPeer Clone()
        {
            return new FileTransferDiscoveredPeer
            {
                Instance = Instance,
                DeviceId = DeviceId,
                Name = Name,
                Address = Address,
                Port = Port,
                SeenUtc = SeenUtc,
                SupportsOffer = SupportsOffer,
                CertificatePin = CertificatePin,
                SupportsMetadataFirst = SupportsMetadataFirst
            };
        }
    }

    /// <summary>
    /// Finds other Paxclip devices on the local network without a new dependency. It advertises the
    /// same service name the design document specifies (_clipman-file._tcp) and discovers peers by
    /// sending a DNS-SD query with the unicast-response bit, which avoids fighting other mDNS
    /// responders for port 5353. Multicast delivery depends on the local firewall, so pairing by
    /// address always remains available.
    /// </summary>
    internal sealed class FileTransferDiscovery : IDisposable
    {
        public const string ServiceType = FileTransferProtocol.ServiceType;
        public const string ServiceName = ServiceType + "." + FileTransferProtocol.ServiceDomain;
        private const string ServiceInstanceSuffix = "." + ServiceType + "." + FileTransferProtocol.ServiceDomain;

        private readonly object sync = new object();
        private readonly Dictionary<string, FileTransferDiscoveredPeer> peers =
            new Dictionary<string, FileTransferDiscoveredPeer>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, KeyValuePair<string, int>> serviceRecords =
            new Dictionary<string, KeyValuePair<string, int>>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, string> addressRecords = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, Dictionary<string, string>> textRecords =
            new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> knownInstances =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly Action<string, Exception> log;

        private Socket socket;
        private Thread thread;
        private volatile bool running;
        private int servicePort;
        private string deviceId;
        private string deviceName;
        private string certificatePin = string.Empty;
        private DateTime nextAnnounceUtc;
        private DateTime nextQueryUtc;
        private List<DiscoveryInterface> interfaces = new List<DiscoveryInterface>();
        private DateTime nextInterfaceRefreshUtc;

        public event EventHandler Changed;
        public string LastError { get; private set; }

        public FileTransferDiscovery(Action<string, Exception> log)
        {
            this.log = log;
            LastError = string.Empty;
        }

        /// <summary>
        /// Starts advertising and discovering. <paramref name="localCertificatePin"/> is published in the
        /// TXT record so a peer can confirm the device it found is the one it paired with; it is a
        /// public value (SHA-256 of the certificate) and never a secret.
        /// </summary>
        public void Start(int port, string localDeviceId, string localDeviceName, string localCertificatePin = null)
        {
            lock (sync)
            {
                if (running) return;
                if (port <= 0) return;
                servicePort = port;
                deviceId = localDeviceId ?? string.Empty;
                deviceName = localDeviceName ?? string.Empty;
                certificatePin = (localCertificatePin ?? string.Empty).Trim();
                try
                {
                    socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                    socket.ExclusiveAddressUse = false;
                    socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);

                    // A responder only answers on the multicast port, so a socket bound to a random
                    // port never receives the other device's query or announcement. Bind 5353
                    // first; other mDNS responders use SO_REUSEADDR too, and fall back to an
                    // ephemeral port (unicast only) when the system refuses to share it.
                    var boundToMulticastPort = false;
                    // Prefer Paxclip's own port. Sharing 5353 with the Windows resolver and other mDNS
                    // apps is unreliable: the datagrams are delivered to only one of the sockets that
                    // share the port, so announcements are missed at random. 5353 stays as a
                    // compatibility fallback, and every announcement is sent to both ports.
                    foreach (var candidate in new[] { FileTransferProtocol.DiscoveryFallbackPort, FileTransferProtocol.MdnsPort })
                    {
                        try
                        {
                            socket.Bind(new IPEndPoint(IPAddress.Any, candidate));
                            boundToMulticastPort = true;
                            break;
                        }
                        catch (SocketException)
                        {
                        }
                    }
                    if (!boundToMulticastPort)
                    {
                        socket.Bind(new IPEndPoint(IPAddress.Any, 0));
                    }
                    try
                    {
                        socket.EnableBroadcast = true;
                    }
                    catch (SocketException)
                    {
                    }

                    var group = IPAddress.Parse(FileTransferProtocol.MdnsGroupAddress);
                    try
                    {
                        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership,
                            new MulticastOption(group));
                    }
                    catch (Exception joinError)
                    {
                        if (log != null) log("Paxclip could not join the local discovery group.", joinError);
                    }

                    // A machine with virtual adapters (WSL, Hyper-V, VPN) has a multicast route on
                    // every interface, and the one Windows picks by default is not necessarily the
                    // LAN. Join the group on each IPv4 interface so announcements sent from any of
                    // them are still received here.
                    RefreshInterfaces();
                    foreach (var iface in interfaces)
                    {
                        try
                        {
                            socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership,
                                new MulticastOption(group, iface.Index));
                        }
                        catch (Exception)
                        {
                        }
                    }

                    socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
                    socket.MulticastLoopback = true;
                    if (!boundToMulticastPort && log != null)
                    {
                        log("Paxclip could not listen on the discovery port; falling back to unicast discovery only.", null);
                    }
                    running = true;
                    nextAnnounceUtc = DateTime.UtcNow;
                    nextQueryUtc = DateTime.UtcNow;
                    thread = new Thread(Loop) { IsBackground = true, Name = "Paxclip file transfer discovery" };
                    thread.Start();
                    LastError = string.Empty;
                }
                catch (Exception ex)
                {
                    if (!(ex is SocketException || ex is IOException || ex is ArgumentException)) throw;
                    LastError = Localization.T("Paxclip could not start local network discovery: ") + ex.Message;
                    if (log != null) log("Paxclip could not start file-transfer discovery.", ex);
                    StopLocked();
                }
            }
        }

        public void Stop()
        {
            lock (sync)
            {
                StopLocked();
            }
        }

        private void StopLocked()
        {
            running = false;
            var local = socket;
            socket = null;
            if (local != null)
            {
                try { local.Close(); } catch { }
            }
            thread = null;
        }

        public bool Running
        {
            get { return running; }
        }

        public List<FileTransferDiscoveredPeer> Peers()
        {
            lock (sync)
            {
                PruneLocked();
                return peers.Values.Select(peer => peer.Clone()).ToList();
            }
        }

        public FileTransferDiscoveredPeer FindByDeviceId(string id)
        {
            if (string.IsNullOrEmpty(id)) return null;
            lock (sync)
            {
                PruneLocked();
                foreach (var peer in peers.Values)
                {
                    if (string.Equals(peer.DeviceId, id, StringComparison.OrdinalIgnoreCase)) return peer.Clone();
                }
            }
            return null;
        }

        private void Loop()
        {
            var buffer = new byte[FileTransferDns.MaximumPacketBytes];
            while (running)
            {
                try
                {
                    var local = socket;
                    if (local == null) return;
                    var now = DateTime.UtcNow;
                    if (now >= nextAnnounceUtc)
                    {
                        nextAnnounceUtc = now.AddSeconds(30);
                        Send(AnnouncePacket());
                    }
                    if (now >= nextQueryUtc)
                    {
                        nextQueryUtc = now.AddSeconds(5);
                        SendQuery(QueryPacket());
                    }
                    if (!local.Poll(250000, SelectMode.SelectRead)) continue;
                    EndPoint remote = new IPEndPoint(IPAddress.Any, 0);
                    var count = local.ReceiveFrom(buffer, ref remote);
                    var from = remote as IPEndPoint;
                    HandlePacket(buffer, count, from);
                }
                catch (Exception ex)
                {
                    if (!running) return;
                    if (!(ex is SocketException || ex is ObjectDisposedException || ex is InvalidDataException ||
                          ex is IOException))
                    {
                        throw;
                    }
                    if (log != null) log("Paxclip's file-transfer discovery hit a network error.", ex);
                }
            }
        }

        private void Send(byte[] packet)
        {
            if (packet == null) return;
            var local = socket;
            if (local == null) return;

            // Sending multicast from one wildcard socket goes out of the interface Windows ranks
            // first, which on a laptop with a WSL or Hyper-V adapter can be a virtual network that
            // the other machine cannot see. That is what makes discovery work in a single direction.
            // Emit the same packet from every IPv4 interface, as multicast and as subnet broadcast.
            lock (sync)
            {
                if (!running) return;
                if (DateTime.UtcNow >= nextInterfaceRefreshUtc)
                {
                    nextInterfaceRefreshUtc = DateTime.UtcNow.AddSeconds(60);
                    RefreshInterfaces();
                }
            }

            var group = IPAddress.Parse(FileTransferProtocol.MdnsGroupAddress);
            var ports = new[] { FileTransferProtocol.MdnsPort, FileTransferProtocol.DiscoveryFallbackPort };
            var snapshot = interfaces;
            var sent = false;
            foreach (var iface in snapshot)
            {
                for (var index = 0; index < ports.Length; index++)
                {
                    sent |= SendFrom(packet, iface, new IPEndPoint(group, ports[index]));
                    if (iface.Broadcast != null)
                    {
                        sent |= SendFrom(packet, iface, new IPEndPoint(iface.Broadcast, ports[index]));
                    }
                }
                sent |= SendFrom(packet, iface, new IPEndPoint(IPAddress.Broadcast, FileTransferProtocol.MdnsPort));
                sent |= SendFrom(packet, iface, new IPEndPoint(IPAddress.Broadcast, FileTransferProtocol.DiscoveryFallbackPort));
            }
            if (sent) return;

            try
            {
                local.SendTo(packet, new IPEndPoint(group, FileTransferProtocol.MdnsPort));
                local.SendTo(packet, new IPEndPoint(group, FileTransferProtocol.DiscoveryFallbackPort));
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ObjectDisposedException)) throw;
            }
        }

        private void SendQuery(byte[] packet)
        {
            if (packet == null) return;
            var local = socket;
            if (local == null) return;

            // Queries set the unicast-response bit, so they must go out from the open listening
            // socket rather than an ephemeral sender that closes immediately afterwards.
            lock (sync)
            {
                if (!running) return;
                if (DateTime.UtcNow >= nextInterfaceRefreshUtc)
                {
                    nextInterfaceRefreshUtc = DateTime.UtcNow.AddSeconds(60);
                    RefreshInterfaces();
                }
            }

            var group = IPAddress.Parse(FileTransferProtocol.MdnsGroupAddress);
            var ports = new[] { FileTransferProtocol.MdnsPort, FileTransferProtocol.DiscoveryFallbackPort };
            var snapshot = interfaces;
            var sent = false;
            foreach (var iface in snapshot)
            {
                try
                {
                    local.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface,
                        BitConverter.GetBytes(iface.Index));
                }
                catch (SocketException)
                {
                }
                catch (ObjectDisposedException)
                {
                    return;
                }

                for (var index = 0; index < ports.Length; index++)
                {
                    sent |= TrySendTo(local, packet, new IPEndPoint(group, ports[index]));
                    if (iface.Broadcast != null)
                    {
                        sent |= TrySendTo(local, packet, new IPEndPoint(iface.Broadcast, ports[index]));
                    }
                }
            }
            if (sent) return;

            TrySendTo(local, packet, new IPEndPoint(group, FileTransferProtocol.MdnsPort));
            TrySendTo(local, packet, new IPEndPoint(group, FileTransferProtocol.DiscoveryFallbackPort));
        }

        private static bool TrySendTo(Socket local, byte[] packet, IPEndPoint target)
        {
            if (local == null || packet == null || target == null) return false;
            try
            {
                local.SendTo(packet, target);
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ObjectDisposedException || ex is ArgumentException)) throw;
                return false;
            }
        }

        private static bool SendFrom(byte[] packet, DiscoveryInterface iface, IPEndPoint target)
        {
            Socket sender = null;
            try
            {
                sender = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                sender.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                sender.Bind(new IPEndPoint(iface.Address, 0));
                try
                {
                    sender.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface,
                        BitConverter.GetBytes(iface.Index));
                }
                catch (SocketException)
                {
                }
                try
                {
                    sender.EnableBroadcast = true;
                }
                catch (SocketException)
                {
                }
                sender.SendTo(packet, target);
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ObjectDisposedException || ex is ArgumentException)) throw;
                return false;
            }
            finally
            {
                if (sender != null)
                {
                    try { sender.Close(); } catch { }
                }
            }
        }

        private sealed class DiscoveryInterface
        {
            public IPAddress Address;
            public IPAddress Broadcast;
            public int Index;
        }

        private void RefreshInterfaces()
        {
            var found = new List<DiscoveryInterface>();
            try
            {
                foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (nic.OperationalStatus != OperationalStatus.Up) continue;
                    if (nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                    IPInterfaceProperties properties;
                    try
                    {
                        properties = nic.GetIPProperties();
                    }
                    catch (NetworkInformationException)
                    {
                        continue;
                    }

                    var index = 0;
                    try
                    {
                        var v4 = properties.GetIPv4Properties();
                        if (v4 != null) index = v4.Index;
                    }
                    catch (NetworkInformationException)
                    {
                    }

                    foreach (var unicast in properties.UnicastAddresses)
                    {
                        var address = unicast.Address;
                        if (address.AddressFamily != AddressFamily.InterNetwork) continue;
                        if (IPAddress.IsLoopback(address)) continue;
                        var bytes = address.GetAddressBytes();
                        if (bytes[0] == 169 && bytes[1] == 254) continue;

                        IPAddress broadcast = null;
                        var mask = unicast.IPv4Mask;
                        if (mask != null)
                        {
                            var maskBytes = mask.GetAddressBytes();
                            if (maskBytes.Length == 4)
                            {
                                var computed = new byte[4];
                                for (var i = 0; i < 4; i++) computed[i] = (byte)(bytes[i] | (maskBytes[i] ^ 255));
                                broadcast = new IPAddress(computed);
                            }
                        }

                        found.Add(new DiscoveryInterface { Address = address, Broadcast = broadcast, Index = index });
                    }
                }
            }
            catch (Exception)
            {
                // Enumerating adapters can fail while a VPN or a container network appears. Discovery
                // still works over the wildcard socket, so this must never stop the service.
            }
            interfaces = found;
        }

        private void HandlePacket(byte[] data, int length, IPEndPoint from)
        {
            if (from == null || !LocalNetworkPolicy.IsAllowedAddress(from.Address)) return;
            FileTransferDnsMessage message;
            try
            {
                message = FileTransferDns.Decode(data, length);
            }
            catch (InvalidDataException)
            {
                return;
            }

            if (!message.IsResponse)
            {
                foreach (var question in message.Questions)
                {
                    if (string.Equals(question.Name, ServiceName, StringComparison.OrdinalIgnoreCase))
                    {
                        // Answer the sender's own port, not the multicast port: a device that could
                        // not bind 5353 asks from an ephemeral port and would never see the reply.
                        SendReply(AnnouncePacket(message.Id), from);
                        return;
                    }
                }
                return;
            }

            var instances = new List<string>();
            var touchedInstances = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var instancesMissingDetails = new List<string>();
            var all = new List<FileTransferDnsRecord>();
            all.AddRange(message.Answers);
            all.AddRange(message.Authorities);
            all.AddRange(message.Additionals);

            lock (sync)
            {
                foreach (var record in all)
                {
                    if (record.Type == FileTransferDnsRecord.TypePtr &&
                        string.Equals(record.Name, ServiceName, StringComparison.OrdinalIgnoreCase) &&
                        record.Target.EndsWith(ServiceInstanceSuffix, StringComparison.OrdinalIgnoreCase))
                    {
                        instances.Add(record.Target);
                        knownInstances.Add(record.Target);
                        continue;
                    }
                    if (record.Type == FileTransferDnsRecord.TypeSrv)
                    {
                        serviceRecords[record.Name] = new KeyValuePair<string, int>(record.Target, record.Port);
                        if (knownInstances.Contains(record.Name) ||
                            record.Name.EndsWith(ServiceInstanceSuffix, StringComparison.OrdinalIgnoreCase))
                        {
                            touchedInstances.Add(record.Name);
                        }
                        continue;
                    }
                    if (record.Type == FileTransferDnsRecord.TypeTxt)
                    {
                        var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        foreach (var text in record.Texts)
                        {
                            var split = text.IndexOf('=');
                            if (split <= 0) continue;
                            values[text.Substring(0, split)] = text.Substring(split + 1);
                        }
                        textRecords[record.Name] = values;
                        if (knownInstances.Contains(record.Name) ||
                            record.Name.EndsWith(ServiceInstanceSuffix, StringComparison.OrdinalIgnoreCase))
                        {
                            touchedInstances.Add(record.Name);
                        }
                        continue;
                    }
                    if (record.Type == FileTransferDnsRecord.TypeA && record.Address.Length > 0)
                    {
                        IPAddress parsedRecordAddress;
                        if (!LocalNetworkPolicy.TryParseAllowedAddress(record.Address, out parsedRecordAddress)) continue;
                        addressRecords[record.Name] = parsedRecordAddress.ToString();
                        foreach (var kvp in serviceRecords)
                        {
                            if (string.Equals(kvp.Value.Key, record.Name, StringComparison.OrdinalIgnoreCase))
                            {
                                touchedInstances.Add(kvp.Key);
                            }
                        }
                    }
                }

                var merged = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var instance in instances)
                {
                    if (merged.Add(instance)) MergeLocked(instance, from == null ? null : from.Address);
                }
                foreach (var instance in touchedInstances)
                {
                    if (merged.Add(instance)) MergeLocked(instance, from == null ? null : from.Address);
                }

                if (socket != null && instances.Count > 0)
                {
                    var seenPtr = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    foreach (var instance in instances)
                    {
                        if (!seenPtr.Add(instance)) continue;
                        if (!serviceRecords.ContainsKey(instance) || !textRecords.ContainsKey(instance))
                        {
                            instancesMissingDetails.Add(instance);
                        }
                    }
                }

                PruneLocked();
            }

            var local = socket;
            if (local != null && instancesMissingDetails.Count > 0)
            {
                var groupEndpoint = new IPEndPoint(IPAddress.Parse(FileTransferProtocol.MdnsGroupAddress),
                    FileTransferProtocol.MdnsPort);
                foreach (var instance in instancesMissingDetails)
                {
                    var followUp = InstanceQueryPacket(instance);
                    if (from != null) TrySendTo(local, followUp, from);
                    TrySendTo(local, followUp, groupEndpoint);
                }
            }

            var handler = Changed;
            if (handler != null)
            {
                try { handler(this, EventArgs.Empty); } catch { }
            }
        }

        private static bool HasCapability(string value)
        {
            return HasCapability(value, FileTransferProtocol.CapabilityOffer);
        }

        private static bool HasCapability(string value, string capability)
        {
            if (string.IsNullOrEmpty(value)) return false;
            var parts = value.Split(',');
            for (var index = 0; index < parts.Length; index++)
            {
                if (string.Equals(parts[index].Trim(), capability, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        /// <summary>The announcement this device multicasts; exposed so a test can decode it.</summary>
        internal byte[] BuildAnnouncementForTest(int port, string localDeviceId, string localDeviceName,
            string localCertificatePin)
        {
            lock (sync)
            {
                servicePort = port;
                deviceId = localDeviceId ?? string.Empty;
                deviceName = localDeviceName ?? string.Empty;
                certificatePin = (localCertificatePin ?? string.Empty).Trim();
                return AnnouncePacket();
            }
        }

        /// <summary>Feeds one received packet through the same parser the socket uses.</summary>
        internal void ObservePacketForTest(byte[] packet)
        {
            HandlePacket(packet, packet.Length, new IPEndPoint(new IPAddress(new byte[] { 192, 168, 0, 77 }), 5353));
        }

        internal List<FileTransferDiscoveredPeer> PeersSnapshotForTest()
        {
            lock (sync)
            {
                return peers.Values.Select(peer => peer.Clone()).ToList();
            }
        }

        private void MergeLocked(string instance, IPAddress from)
        {
            string id;
            var texts = textRecords.ContainsKey(instance) ? textRecords[instance] : null;
            if (texts == null || !texts.TryGetValue("id", out id) || string.IsNullOrEmpty(id)) return;
            if (string.Equals(id, deviceId, StringComparison.OrdinalIgnoreCase)) return;
            string version;
            if (texts.TryGetValue("v", out version) &&
                !string.Equals(version, FileTransferProtocol.ProtocolId, StringComparison.Ordinal) &&
                !string.Equals(version, FileTransferProtocol.ProtocolIdV2, StringComparison.Ordinal) &&
                !string.Equals(version, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal))
            {
                // v1 peers stay visible for clipboard sync, v2 peers add direct send; anything else
                // belongs to a build this one does not speak.
                return;
            }

            var peer = peers.ContainsKey(instance) ? peers[instance] : new FileTransferDiscoveredPeer();
            peer.Instance = instance;
            peer.DeviceId = id;
            string capabilities;
            peer.SupportsOffer = texts.TryGetValue("cap", out capabilities) && HasCapability(capabilities);
            peer.SupportsMetadataFirst = HasCapability(capabilities, FileTransferProtocol.CapabilityMetadataFirst) ||
                (texts.ContainsKey("v3") && string.Equals(texts["v3"], "1", StringComparison.Ordinal));
            string pin;
            peer.CertificatePin = texts.TryGetValue("pin", out pin) && pin.Length == 64 ? pin.ToLowerInvariant() : string.Empty;
            string name;
            peer.Name = texts.TryGetValue("name", out name) && name.Length > 0
                ? name
                : instance.Substring(0, Math.Max(0, instance.Length - ServiceInstanceSuffix.Length));

            KeyValuePair<string, int> service;
            if (serviceRecords.TryGetValue(instance, out service))
            {
                peer.Port = service.Value;
                string address;
                IPAddress allowedServiceAddress;
                if (addressRecords.TryGetValue(service.Key, out address) &&
                    LocalNetworkPolicy.TryParseAllowedAddress(address, out allowedServiceAddress))
                {
                    peer.Address = allowedServiceAddress.ToString();
                }
            }
            if (peer.Address.Length == 0 && from != null && !IPAddress.IsLoopback(from) &&
                LocalNetworkPolicy.IsAllowedAddress(from))
            {
                peer.Address = from.ToString();
            }
            IPAddress finalAddress;
            if (!LocalNetworkPolicy.TryParseAllowedAddress(peer.Address, out finalAddress) || peer.Port <= 0) return;
            peer.SeenUtc = DateTime.UtcNow;
            foreach (var staleKey in peers
                .Where(pair => string.Equals(pair.Value.DeviceId, id, StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(pair.Key, instance, StringComparison.OrdinalIgnoreCase))
                .Select(pair => pair.Key)
                .ToList())
            {
                peers.Remove(staleKey);
            }
            peers[instance] = peer;
        }

        private void PruneLocked()
        {
            var cutoff = DateTime.UtcNow.AddSeconds(-120);
            foreach (var key in peers.Where(pair => pair.Value.SeenUtc < cutoff).Select(pair => pair.Key).ToList())
            {
                peers.Remove(key);
            }
            if (serviceRecords.Count > 64) serviceRecords.Clear();
            if (textRecords.Count > 64) textRecords.Clear();
            if (addressRecords.Count > 128) addressRecords.Clear();
            if (knownInstances.Count > 128) knownInstances.Clear();
        }

        private byte[] QueryPacket()
        {
            var message = new FileTransferDnsMessage();
            message.Id = Environment.TickCount & 0xFFFF;
            message.RecursionDesired = false;
            var question = new FileTransferDnsRecord
            {
                Name = ServiceName,
                Type = FileTransferDnsRecord.TypePtr,
                Class = 1 | 0x8000 // unicast response requested
            };
            message.Questions.Add(question);
            return FileTransferDns.Encode(message);
        }

        private static byte[] InstanceQueryPacket(string instance)
        {
            var message = new FileTransferDnsMessage();
            message.Id = Environment.TickCount & 0xFFFF;
            message.RecursionDesired = false;
            message.Questions.Add(new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeSrv,
                Class = 1 | 0x8000 // unicast response requested
            });
            message.Questions.Add(new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1 | 0x8000 // unicast response requested
            });
            return FileTransferDns.Encode(message);
        }

        private byte[] AnnouncePacket()
        {
            return AnnouncePacket(0);
        }

        private byte[] AnnouncePacket(int id)
        {
            var message = new FileTransferDnsMessage();
            message.Id = id & 0xFFFF;
            // An announcement is always a response, whether it answers a query (id != 0) or is a
            // spontaneous multicast update (id == 0). Marking it as a query made every receiver
            // treat it as a question with no questions and drop it, so devices never saw each other.
            message.IsResponse = true;
            message.Authoritative = true;

            var safeName = string.IsNullOrWhiteSpace(deviceName) ? "Paxclip" : deviceName.Trim();
            foreach (var character in new[] { '.', '\\', '/' })
            {
                safeName = safeName.Replace(character, '-');
            }
            var instance = safeName + ServiceInstanceSuffix;
            var host = (safeName + "-Paxclip.local").ToLowerInvariant();

            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = ServiceName,
                Type = FileTransferDnsRecord.TypePtr,
                Class = 1,
                Ttl = 120,
                Target = instance
            });
            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeSrv,
                Class = 1,
                Ttl = 120,
                Priority = 0,
                Weight = 0,
                Port = servicePort,
                Target = host
            });
            var txt = new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1,
                Ttl = 120
            };
            txt.Texts.Add("v=" + FileTransferProtocol.ProtocolId);
            txt.Texts.Add("id=" + deviceId);
            txt.Texts.Add("name=" + safeName);
            var capabilities = new List<string>(FileTransferProtocol.Capabilities());
            capabilities.AddRange(FileTransferProtocol.CapabilitiesV3());
            txt.Texts.Add("cap=" + string.Join(",", capabilities.ToArray()));
            // v3=1 is a separate key rather than v=file-transfer/3 on purpose: older builds reject an
            // unknown "v" and would stop seeing this device at all (backward compatibility).
            txt.Texts.Add("v3=1");
            if (certificatePin.Length == 64) txt.Texts.Add("pin=" + certificatePin);
            message.Answers.Add(txt);

            var address = LocalAddress();
            if (address != null)
            {
                message.Additionals.Add(new FileTransferDnsRecord
                {
                    Name = host,
                    Type = FileTransferDnsRecord.TypeA,
                    Class = 1,
                    Ttl = 120,
                    Address = address
                });
            }
            return FileTransferDns.Encode(message);
        }

        private void SendTo(byte[] packet, IPAddress target)
        {
            var local = socket;
            if (local == null || target == null) return;
            try
            {
                local.SendTo(packet, new IPEndPoint(target, 5353));
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ObjectDisposedException)) throw;
            }
        }

        /// <summary>Replies to the address and port the question actually came from.</summary>
        private void SendReply(byte[] packet, IPEndPoint target)
        {
            var local = socket;
            if (local == null) return;
            if (target == null)
            {
                Send(packet);
                return;
            }
            try
            {
                local.SendTo(packet, target);
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ObjectDisposedException)) throw;
            }
        }

        private static string LocalAddress()
        {
            try
            {
                foreach (var address in Dns.GetHostAddresses(Dns.GetHostName()))
                {
                    if (address.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (IPAddress.IsLoopback(address)) continue;
                    var bytes = address.GetAddressBytes();
                    if (bytes.Length == 4 && bytes[0] == 169 && bytes[1] == 254) continue; // link-local
                    return address.ToString();
                }
            }
            catch (Exception ex)
            {
                if (!(ex is SocketException || ex is ArgumentException)) throw;
            }
            return null;
        }

        public void Dispose()
        {
            Stop();
        }
    }
}