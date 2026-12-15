using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Clipman.Tests
{
    /// <summary>
    /// The mDNS layer runs over the network, which this test host cannot guarantee. The wire format
    /// is therefore tested directly: if the codec is right, discovery failures are network or
    /// firewall problems rather than packet bugs.
    /// </summary>
    internal static class FileTransferDnsTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("mDNS codec round trips PTR, SRV, TXT and A records", RoundTripsRecords);
            run("mDNS queries carry the unicast-response bit", QueryUsesUnicastBit);
            run("mDNS parsing follows compression pointers", ParsesCompressedNames);
            run("mDNS parsing rejects malformed packets", RejectsMalformedPackets);
            run("two instances discover each other on one machine", TwoInstancesDiscoverEachOther);
            run("the announcement publishes the pin and v3 support", AnnouncementCarriesIdentity);
            run("a peer that announces v3 is discovered with its pin", DiscoversMetadataFirstPeer);
            run("split-packet mDNS PTR then SRV+TXT+A discovers peer", DiscoversSplitPtrThenSrvTxtAPackets);
            run("follow-up A-only packet resolves previously seen SRV+TXT instance", FollowUpARecordResolvesPreviousSrvTxt);
            run("same DeviceId across renamed mDNS instances deduplicates to one peer", DeduplicatesPeersByDeviceId);
        }

        /// <summary>
        /// Android finds this device through NsdManager, so the TXT record must carry everything a
        /// phone needs: the identity pin to confirm it found the paired device, and an explicit v3
        /// marker, because "v" must stay "file-transfer/1" for older builds (docs/file-transfer/01-protocol.md).
        /// </summary>
        private static void AnnouncementCarriesIdentity()
        {
            const string pin = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
            using (var discovery = new FileTransferDiscovery(null))
            {
                var packet = discovery.BuildAnnouncementForTest(46000,
                    "did:clipman:cert:" + new string('a', 32), "DESKTOP", pin);
                var message = FileTransferDns.Decode(packet, packet.Length);
                var txt = message.Answers.FirstOrDefault(record => record.Type == FileTransferDnsRecord.TypeTxt);
                FileTransferTests.Assert(txt != null, "The announcement must contain a TXT record.");
                var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (var text in txt.Texts)
                {
                    var split = text.IndexOf('=');
                    if (split > 0) values[text.Substring(0, split)] = text.Substring(split + 1);
                }
                FileTransferTests.Assert(values.ContainsKey("v") && values["v"] == "file-transfer/1",
                    "An older build only accepts file-transfer/1 in the v key, so v must stay /1.");
                FileTransferTests.Assert(values.ContainsKey("v3") && values["v3"] == "1",
                    "The v3 key must mark the metadata-first support.");
                FileTransferTests.Assert(values.ContainsKey("pin") && values["pin"] == pin,
                    "The identity pin must travel so a phone can recognise the paired device.");
                FileTransferTests.Assert(values["cap"].Contains("metadata-first"),
                    "The v3 capabilities must be advertised for peers that filter on capability.");
                FileTransferTests.Assert(values["cap"].Contains("offer"),
                    "The existing direct-send capability must stay in the same key.");
            }
        }

        /// <summary>
        /// A phone (or another desktop) that announces v3 is discovered with its pin, so the pull path
        /// can pin TLS before the first byte. A peer whose pin disagrees with the trust store is a
        /// separate decision and is made by the caller, never here.
        /// </summary>
        private static void DiscoversMetadataFirstPeer()
        {
            var peerPin = new string('b', 64);
            var instance = "PHONE._clipman-file._tcp.local";
            var host = "phone-paxclip.local";
            var message = new FileTransferDnsMessage();
            message.IsResponse = true;
            message.Authoritative = true;
            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = FileTransferDiscovery.ServiceName,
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
                Port = 47000,
                Target = host
            });
            var txt = new FileTransferDnsRecord { Name = instance, Type = FileTransferDnsRecord.TypeTxt, Class = 1, Ttl = 120 };
            txt.Texts.Add("v=file-transfer/1");
            txt.Texts.Add("v3=1");
            txt.Texts.Add("id=did:clipman:cert:" + new string('b', 32));
            txt.Texts.Add("name=PHONE");
            txt.Texts.Add("cap=metadata-first,on-demand-pull,multi-file-clip,rolling-digest");
            txt.Texts.Add("pin=" + peerPin);
            message.Answers.Add(txt);
            message.Additionals.Add(new FileTransferDnsRecord
            {
                Name = host,
                Type = FileTransferDnsRecord.TypeA,
                Class = 1,
                Ttl = 120,
                Address = "192.168.0.42"
            });

            using (var discovery = new FileTransferDiscovery(null))
            {
                discovery.ObservePacketForTest(FileTransferDns.Encode(message));
                var peers = discovery.PeersSnapshotForTest();
                FileTransferTests.Assert(peers.Count == 1, "The v3 announcement must be accepted, got " + peers.Count + ".");
                var peer = peers[0];
                FileTransferTests.Assert(peer.Name == "PHONE", "The announced name must be kept.");
                FileTransferTests.Assert(peer.Port == 47000, "The announced port must be kept.");
                FileTransferTests.Assert(peer.Address == "192.168.0.42", "The announced address must be kept.");
                FileTransferTests.Assert(peer.SupportsMetadataFirst,
                    "The v3 marker must make this peer usable for an announced clip.");
                FileTransferTests.Assert(peer.CertificatePin == peerPin, "The peer pin must be recorded for TLS pinning.");
                FileTransferTests.Assert(!peer.SupportsOffer,
                    "A phone that does not offer direct send must not gain that capability from v3.");
            }
        }

        private static void DiscoversSplitPtrThenSrvTxtAPackets()
        {
            var peerPin = new string('c', 64);
            var instance = "Phone._clipman-file._tcp.local";
            var host = "phone-paxclip.local";

            var ptrPacket = new FileTransferDnsMessage
            {
                IsResponse = true,
                Authoritative = true
            };
            ptrPacket.Answers.Add(new FileTransferDnsRecord
            {
                Name = FileTransferDiscovery.ServiceName,
                Type = FileTransferDnsRecord.TypePtr,
                Class = 1,
                Ttl = 120,
                Target = instance
            });

            var detailsPacket = new FileTransferDnsMessage
            {
                IsResponse = true,
                Authoritative = true
            };
            detailsPacket.Answers.Add(new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeSrv,
                Class = 1,
                Ttl = 120,
                Port = 47001,
                Target = host
            });
            var txt = new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1,
                Ttl = 120
            };
            txt.Texts.Add("v=file-transfer/1");
            txt.Texts.Add("id=did:clipman:cert:" + new string('c', 32));
            txt.Texts.Add("name=Phone");
            txt.Texts.Add("v3=1");
            txt.Texts.Add("pin=" + peerPin);
            txt.Texts.Add("cap=metadata-first");
            detailsPacket.Answers.Add(txt);
            detailsPacket.Additionals.Add(new FileTransferDnsRecord
            {
                Name = host,
                Type = FileTransferDnsRecord.TypeA,
                Class = 1,
                Ttl = 120,
                Address = "192.168.0.51"
            });

            using (var discovery = new FileTransferDiscovery(null))
            {
                discovery.ObservePacketForTest(FileTransferDns.Encode(ptrPacket));
                FileTransferTests.Assert(discovery.PeersSnapshotForTest().Count == 0,
                    "PTR-only packet must not produce a peer before SRV and TXT arrive.");

                discovery.ObservePacketForTest(FileTransferDns.Encode(detailsPacket));
                var peers = discovery.PeersSnapshotForTest();
                FileTransferTests.Assert(peers.Count == 1,
                    "Follow-up SRV+TXT+A packet must complete discovery, got " + peers.Count + ".");
                var peer = peers[0];
                FileTransferTests.Assert(peer.Name == "Phone", "The peer name must match.");
                FileTransferTests.Assert(peer.Address == "192.168.0.51", "The A record address must match.");
                FileTransferTests.Assert(peer.Port == 47001, "The SRV port must match.");
                FileTransferTests.Assert(peer.SupportsMetadataFirst, "SupportsMetadataFirst must be true.");
                FileTransferTests.Assert(peer.CertificatePin == peerPin, "The exact CertificatePin must match.");
            }
        }

        private static void FollowUpARecordResolvesPreviousSrvTxt()
        {
            var peerPin = new string('d', 64);
            var instance = "Phone._clipman-file._tcp.local";
            var host = "phone-paxclip.local";

            var srvTxtPacket = new FileTransferDnsMessage
            {
                IsResponse = true,
                Authoritative = true
            };
            srvTxtPacket.Answers.Add(new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeSrv,
                Class = 1,
                Ttl = 120,
                Port = 47002,
                Target = host
            });
            var txt = new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1,
                Ttl = 120
            };
            txt.Texts.Add("v=file-transfer/1");
            txt.Texts.Add("id=did:clipman:cert:" + new string('d', 32));
            txt.Texts.Add("name=Phone");
            txt.Texts.Add("v3=1");
            txt.Texts.Add("pin=" + peerPin);
            txt.Texts.Add("cap=metadata-first");
            srvTxtPacket.Answers.Add(txt);

            var aPacket = new FileTransferDnsMessage
            {
                IsResponse = true,
                Authoritative = true
            };
            aPacket.Answers.Add(new FileTransferDnsRecord
            {
                Name = host,
                Type = FileTransferDnsRecord.TypeA,
                Class = 1,
                Ttl = 120,
                Address = "192.168.0.99"
            });

            using (var discovery = new FileTransferDiscovery(null))
            {
                discovery.ObservePacketForTest(FileTransferDns.Encode(srvTxtPacket));
                var initialPeers = discovery.PeersSnapshotForTest();
                FileTransferTests.Assert(initialPeers.Count == 1,
                    "SRV+TXT packet must register the instance, got " + initialPeers.Count + ".");
                FileTransferTests.Assert(initialPeers[0].Address == "192.168.0.77",
                    "Before the A record arrives, the sender IP fallback is used.");

                discovery.ObservePacketForTest(FileTransferDns.Encode(aPacket));
                var updatedPeers = discovery.PeersSnapshotForTest();
                FileTransferTests.Assert(updatedPeers.Count == 1,
                    "A-only follow-up must keep the single peer, got " + updatedPeers.Count + ".");
                var peer = updatedPeers[0];
                FileTransferTests.Assert(peer.Address == "192.168.0.99",
                    "The follow-up A record must update the peer address to 192.168.0.99, got " + peer.Address + ".");
                FileTransferTests.Assert(peer.Port == 47002, "The SRV port must remain 47002.");
                FileTransferTests.Assert(peer.SupportsMetadataFirst, "SupportsMetadataFirst must remain true.");
                FileTransferTests.Assert(peer.CertificatePin == peerPin, "The exact CertificatePin must remain.");
            }
        }

        private static void DeduplicatesPeersByDeviceId()
        {
            var deviceId = "did:clipman:cert:" + new string('e', 32);
            var peerPin = new string('e', 64);

            using (var discovery = new FileTransferDiscovery(null))
            {
                discovery.ObservePacketForTest(BuildPeerPacket(
                    "RMX3700._clipman-file._tcp.local", "rmx3700.local", deviceId, peerPin));
                discovery.ObservePacketForTest(BuildPeerPacket(
                    "RMX3700 (2)._clipman-file._tcp.local", "rmx3700-2.local", deviceId, peerPin));

                var peers = discovery.PeersSnapshotForTest();
                FileTransferTests.Assert(peers.Count == 1,
                    "Duplicate DeviceId across renamed mDNS instances must collapse to 1 peer, got " + peers.Count + ".");
                FileTransferTests.Assert(peers[0].DeviceId == deviceId, "The deduplicated peer DeviceId must match.");
                FileTransferTests.Assert(peers[0].Instance == "RMX3700 (2)._clipman-file._tcp.local",
                    "The latest resolved instance name must replace the stale instance key.");
                FileTransferTests.Assert(peers[0].Address == "192.168.8.102" && peers[0].Port == 41585,
                    "The deduplicated peer endpoint must remain 192.168.8.102:41585.");
            }
        }

        private static byte[] BuildPeerPacket(string instance, string host, string deviceId, string peerPin)
        {
            var message = new FileTransferDnsMessage
            {
                IsResponse = true,
                Authoritative = true
            };
            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = FileTransferDiscovery.ServiceName,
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
                Port = 41585,
                Target = host
            });
            var txt = new FileTransferDnsRecord
            {
                Name = instance,
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1,
                Ttl = 120
            };
            txt.Texts.Add("v=file-transfer/1");
            txt.Texts.Add("v3=1");
            txt.Texts.Add("id=" + deviceId);
            txt.Texts.Add("name=RMX3700");
            txt.Texts.Add("pin=" + peerPin);
            txt.Texts.Add("cap=metadata-first");
            message.Answers.Add(txt);
            message.Additionals.Add(new FileTransferDnsRecord
            {
                Name = host,
                Type = FileTransferDnsRecord.TypeA,
                Class = 1,
                Ttl = 120,
                Address = "192.168.8.102"
            });
            return FileTransferDns.Encode(message);
        }

        /// <summary>
        /// The regression that made discovery show "No Paxclip devices": the socket was bound to an
        /// ephemeral port, so it never received the multicast a responder answers on.
        /// </summary>
        private static void TwoInstancesDiscoverEachOther()
        {
            FileTransferDiscovery first = new FileTransferDiscovery(null);
            FileTransferDiscovery second = new FileTransferDiscovery(null);
            try
            {
                first.Start(50111, "did:clipman:cert:test-a", "ALPHA");
                second.Start(50112, "did:clipman:cert:test-b", "BRAVO");
                if (!string.IsNullOrEmpty(first.LastError) || !string.IsNullOrEmpty(second.LastError))
                {
                    // Multicast is unavailable here (sandbox, busy mDNS port). The wire format is
                    // still covered by the tests above.
                    return;
                }

                var deadline = DateTime.UtcNow.AddSeconds(6);
                while (DateTime.UtcNow < deadline)
                {
                    if (first.Peers().Exists(p => p.DeviceId == "did:clipman:cert:test-b") &&
                        second.Peers().Exists(p => p.DeviceId == "did:clipman:cert:test-a"))
                    {
                        return;
                    }
                    System.Threading.Thread.Sleep(200);
                }

                var seen = string.Join(", ", first.Peers().ConvertAll(p => p.Name + "@" + p.Port).ToArray());
                Clipman.Tests.FileTransferTests.Assert(false, "The two instances did not discover each other. Seen: " + seen);
            }
            finally
            {
                first.Stop();
                second.Stop();
                first.Dispose();
                second.Dispose();
            }
        }

        private static void RoundTripsRecords()
        {
            var message = new FileTransferDnsMessage();
            message.Id = 0x1234;
            message.IsResponse = true;
            message.Authoritative = true;
            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = "_clipman-file._tcp.local",
                Type = FileTransferDnsRecord.TypePtr,
                Class = 1,
                Ttl = 120,
                Target = "DESKTOP-1._clipman-file._tcp.local"
            });
            message.Answers.Add(new FileTransferDnsRecord
            {
                Name = "DESKTOP-1._clipman-file._tcp.local",
                Type = FileTransferDnsRecord.TypeSrv,
                Class = 1,
                Ttl = 120,
                Port = 51789,
                Target = "desktop-1-Paxclip.local"
            });
            var txt = new FileTransferDnsRecord
            {
                Name = "DESKTOP-1._clipman-file._tcp.local",
                Type = FileTransferDnsRecord.TypeTxt,
                Class = 1,
                Ttl = 120
            };
            txt.Texts.Add("v=file-transfer/1");
            txt.Texts.Add("id=did:clipman:cert:abc");
            txt.Texts.Add("name=DESKTOP-1");
            message.Answers.Add(txt);
            message.Additionals.Add(new FileTransferDnsRecord
            {
                Name = "desktop-1-Paxclip.local",
                Type = FileTransferDnsRecord.TypeA,
                Class = 1,
                Ttl = 120,
                Address = "192.168.1.42"
            });

            var bytes = FileTransferDns.Encode(message);
            var parsed = FileTransferDns.Decode(bytes, bytes.Length);
            FileTransferTests.Assert(parsed.Id == 0x1234 && parsed.IsResponse && parsed.Authoritative,
                "Header flags must round trip.");
            FileTransferTests.Assert(parsed.Answers.Count == 3 && parsed.Additionals.Count == 1,
                "Record counts must round trip.");
            FileTransferTests.Assert(parsed.Answers[0].Target == "DESKTOP-1._clipman-file._tcp.local",
                "The PTR target must round trip.");
            FileTransferTests.Assert(parsed.Answers[1].Port == 51789 &&
                parsed.Answers[1].Target == "desktop-1-Paxclip.local",
                "The SRV port and target must round trip.");
            FileTransferTests.Assert(parsed.Answers[2].Texts.Contains("id=did:clipman:cert:abc"),
                "TXT strings must round trip.");
            FileTransferTests.Assert(parsed.Additionals[0].Address == "192.168.1.42",
                "The A record address must round trip.");
        }

        private static void QueryUsesUnicastBit()
        {
            var message = new FileTransferDnsMessage();
            message.Id = 7;
            message.Questions.Add(new FileTransferDnsRecord
            {
                Name = "_clipman-file._tcp.local",
                Type = FileTransferDnsRecord.TypePtr,
                Class = 1 | 0x8000
            });
            var bytes = FileTransferDns.Encode(message);
            var parsed = FileTransferDns.Decode(bytes, bytes.Length);
            FileTransferTests.Assert(parsed.Questions.Count == 1, "A query has one question.");
            FileTransferTests.Assert((parsed.Questions[0].Class & 0x8000) != 0,
                "Without the unicast bit a reply would go to multicast and might never arrive.");
            FileTransferTests.Assert(parsed.Questions[0].Name == "_clipman-file._tcp.local" &&
                parsed.Questions[0].Type == FileTransferDnsRecord.TypePtr,
                "The question must name the Paxclip service.");
        }

        private static void ParsesCompressedNames()
        {
            // Header with one question and one answer; the answer name points back at offset 12.
            var packet = new List<byte>();
            packet.AddRange(new byte[] { 0, 1, 0x84, 0, 0, 1, 0, 1, 0, 0, 0, 0 });
            var service = new byte[] { 13 }.Concat(System.Text.Encoding.ASCII.GetBytes("_clipman-file"))
                .Concat(new byte[] { 4 }).Concat(System.Text.Encoding.ASCII.GetBytes("_tcp"))
                .Concat(new byte[] { 5 }).Concat(System.Text.Encoding.ASCII.GetBytes("local"))
                .Concat(new byte[] { 0 }).ToArray();
            packet.AddRange(service);
            packet.AddRange(new byte[] { 0, 12, 0, 1 });
            // Answer: name = pointer to 12, PTR, IN, 120 s, target = "X" + service
            packet.AddRange(new byte[] { 0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 120 });
            var target = new byte[] { 1 }.Concat(System.Text.Encoding.ASCII.GetBytes("X")).Concat(service).ToArray();
            packet.AddRange(new byte[] { (byte)(target.Length >> 8), (byte)(target.Length & 0xFF) });
            packet.AddRange(target);

            var bytes = packet.ToArray();
            var parsed = FileTransferDns.Decode(bytes, bytes.Length);
            FileTransferTests.Assert(parsed.Questions[0].Name == "_clipman-file._tcp.local",
                "The question name must decode.");
            FileTransferTests.Assert(parsed.Answers.Count == 1, "The answer must decode.");
            FileTransferTests.Assert(parsed.Answers[0].Name == "_clipman-file._tcp.local",
                "A compression pointer must resolve to the earlier name.");
            FileTransferTests.Assert(parsed.Answers[0].Target == "X._clipman-file._tcp.local",
                "The target name must decode through its labels.");
        }

        private static void RejectsMalformedPackets()
        {
            ExpectInvalid(new byte[0], "an empty packet");
            ExpectInvalid(new byte[] { 0, 1, 0, 2 }, "a packet shorter than its header");
            var header = new byte[12];
            header[5] = 1; // one question
            ExpectInvalid(header, "a question that is missing");
            var badLabel = new byte[12];
            badLabel[5] = 1;
            var truncated = badLabel.Concat(new byte[] { 63, 1, 2, 3 }).ToArray();
            ExpectInvalid(truncated, "a label that overruns the packet");
            var looping = new byte[18];
            looping[5] = 1;
            looping[12] = 0xC0;
            looping[13] = 12; // pointer to itself
            ExpectInvalid(looping, "a compression pointer loop");
        }

        private static void ExpectInvalid(byte[] packet, string what)
        {
            try
            {
                FileTransferDns.Decode(packet, packet.Length);
            }
            catch (InvalidDataException)
            {
                return;
            }
            throw new InvalidOperationException("The DNS decoder accepted " + what + ".");
        }
    }
}