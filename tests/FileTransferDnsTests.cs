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