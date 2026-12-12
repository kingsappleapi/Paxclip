using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferDnsRecord
    {
        public const int TypeA = 1;
        public const int TypePtr = 12;
        public const int TypeTxt = 16;
        public const int TypeSrv = 33;

        public string Name;
        public int Type;
        public int Class;
        public long Ttl;
        public string Target;
        public int Port;
        public int Priority;
        public int Weight;
        public string Text;
        public List<string> Texts = new List<string>();
        public string Address;

        public FileTransferDnsRecord()
        {
            Name = string.Empty;
            Target = string.Empty;
            Text = string.Empty;
            Address = string.Empty;
        }
    }

    internal sealed class FileTransferDnsMessage
    {
        public int Id;
        public bool IsResponse;
        public int Opcode;
        public bool Authoritative;
        public bool Truncated;
        public bool RecursionDesired;
        public bool RecursionAvailable;
        public int ResponseCode;
        public List<FileTransferDnsRecord> Questions = new List<FileTransferDnsRecord>();
        public List<FileTransferDnsRecord> Answers = new List<FileTransferDnsRecord>();
        public List<FileTransferDnsRecord> Authorities = new List<FileTransferDnsRecord>();
        public List<FileTransferDnsRecord> Additionals = new List<FileTransferDnsRecord>();
    }

    /// <summary>
    /// The DNS wire subset mDNS needs: names with compression pointers, PTR, SRV, TXT and A records.
    /// Written here rather than taken from a library so no new dependency is added and every platform
    /// can produce byte-identical packets for the shared test vectors.
    /// </summary>
    internal static class FileTransferDns
    {
        public const int MaximumPacketBytes = 9000;
        public const int MaximumNameLength = 255;
        private const int MaximumPointerJumps = 16;

        public static byte[] Encode(FileTransferDnsMessage message)
        {
            if (message == null) throw new ArgumentNullException("message");
            var stream = new MemoryStream(512);
            WriteUInt16(stream, message.Id & 0xFFFF);
            var flags = 0;
            if (message.IsResponse) flags |= 0x8000;
            flags |= (message.Opcode & 0x0F) << 11;
            if (message.Authoritative) flags |= 0x0400;
            if (message.Truncated) flags |= 0x0200;
            if (message.RecursionDesired) flags |= 0x0100;
            if (message.RecursionAvailable) flags |= 0x0080;
            flags |= message.ResponseCode & 0x0F;
            WriteUInt16(stream, flags);
            WriteUInt16(stream, message.Questions.Count);
            WriteUInt16(stream, message.Answers.Count);
            WriteUInt16(stream, message.Authorities.Count);
            WriteUInt16(stream, message.Additionals.Count);

            foreach (var question in message.Questions)
            {
                WriteName(stream, question.Name);
                WriteUInt16(stream, question.Type);
                WriteUInt16(stream, question.Class);
            }
            foreach (var record in message.Answers) WriteRecord(stream, record);
            foreach (var record in message.Authorities) WriteRecord(stream, record);
            foreach (var record in message.Additionals) WriteRecord(stream, record);

            if (stream.Length > MaximumPacketBytes)
            {
                throw new InvalidDataException("The DNS packet exceeded the maximum size Paxclip will send.");
            }
            return stream.ToArray();
        }

        public static FileTransferDnsMessage Decode(byte[] data, int length)
        {
            if (data == null) throw new ArgumentNullException("data");
            if (length < 12) throw new InvalidDataException("A DNS packet was shorter than its header.");
            if (length > MaximumPacketBytes) throw new InvalidDataException("A DNS packet was too large.");
            var message = new FileTransferDnsMessage();
            var position = 0;
            message.Id = ReadUInt16(data, ref position);
            var flags = ReadUInt16(data, ref position);
            message.IsResponse = (flags & 0x8000) != 0;
            message.Opcode = (flags >> 11) & 0x0F;
            message.Authoritative = (flags & 0x0400) != 0;
            message.Truncated = (flags & 0x0200) != 0;
            message.RecursionDesired = (flags & 0x0100) != 0;
            message.RecursionAvailable = (flags & 0x0080) != 0;
            message.ResponseCode = flags & 0x0F;
            var questionCount = ReadUInt16(data, ref position);
            var answerCount = ReadUInt16(data, ref position);
            var authorityCount = ReadUInt16(data, ref position);
            var additionalCount = ReadUInt16(data, ref position);
            if (questionCount > 64 || answerCount > 256 || authorityCount > 64 || additionalCount > 256)
            {
                throw new InvalidDataException("A DNS packet declared an unreasonable record count.");
            }

            for (var index = 0; index < questionCount; index++)
            {
                var question = new FileTransferDnsRecord();
                question.Name = ReadName(data, length, ref position);
                question.Type = ReadUInt16(data, ref position);
                question.Class = ReadUInt16(data, ref position);
                message.Questions.Add(question);
            }
            for (var index = 0; index < answerCount; index++) message.Answers.Add(ReadRecord(data, length, ref position));
            for (var index = 0; index < authorityCount; index++) message.Authorities.Add(ReadRecord(data, length, ref position));
            for (var index = 0; index < additionalCount; index++) message.Additionals.Add(ReadRecord(data, length, ref position));
            return message;
        }

        private static void WriteRecord(MemoryStream stream, FileTransferDnsRecord record)
        {
            WriteName(stream, record.Name);
            WriteUInt16(stream, record.Type);
            WriteUInt16(stream, record.Class == 0 ? 1 : record.Class);
            var ttl = record.Ttl < 0 ? 0 : (record.Ttl > int.MaxValue ? int.MaxValue : record.Ttl);
            WriteUInt32(stream, (uint)ttl);
            var start = (int)stream.Position;
            WriteUInt16(stream, 0);
            switch (record.Type)
            {
                case FileTransferDnsRecord.TypePtr:
                    WriteName(stream, record.Target);
                    break;
                case FileTransferDnsRecord.TypeSrv:
                    WriteUInt16(stream, record.Priority);
                    WriteUInt16(stream, record.Weight);
                    WriteUInt16(stream, record.Port);
                    WriteName(stream, record.Target);
                    break;
                case FileTransferDnsRecord.TypeTxt:
                {
                    var texts = record.Texts.Count > 0 ? record.Texts : new List<string> { record.Text ?? string.Empty };
                    foreach (var text in texts)
                    {
                        var bytes = Encoding.UTF8.GetBytes(text ?? string.Empty);
                        if (bytes.Length > 255) throw new InvalidDataException("A TXT string exceeded 255 bytes.");
                        stream.WriteByte((byte)bytes.Length);
                        stream.Write(bytes, 0, bytes.Length);
                    }
                    break;
                }
                case FileTransferDnsRecord.TypeA:
                {
                    var parts = (record.Address ?? string.Empty).Split('.');
                    if (parts.Length != 4) throw new InvalidDataException("An A record needs an IPv4 address.");
                    foreach (var part in parts)
                    {
                        int value;
                        if (!int.TryParse(part, out value) || value < 0 || value > 255)
                        {
                            throw new InvalidDataException("An A record needs a valid IPv4 address.");
                        }
                        stream.WriteByte((byte)value);
                    }
                    break;
                }
                default:
                    throw new InvalidDataException("Unsupported DNS record type: " + record.Type);
            }
            var length = (int)stream.Position - start - 2;
            var buffer = stream.GetBuffer();
            buffer[start] = (byte)((length >> 8) & 0xFF);
            buffer[start + 1] = (byte)(length & 0xFF);
        }

        private static FileTransferDnsRecord ReadRecord(byte[] data, int limit, ref int position)
        {
            var record = new FileTransferDnsRecord();
            record.Name = ReadName(data, limit, ref position);
            record.Type = ReadUInt16(data, ref position);
            record.Class = ReadUInt16(data, ref position);
            record.Ttl = ReadUInt32(data, ref position);
            var length = ReadUInt16(data, ref position);
            if (position + length > limit) throw new InvalidDataException("A DNS record overran the packet.");
            var end = position + length;
            switch (record.Type)
            {
                case FileTransferDnsRecord.TypePtr:
                    record.Target = ReadName(data, end, ref position);
                    break;
                case FileTransferDnsRecord.TypeSrv:
                    record.Priority = ReadUInt16(data, ref position);
                    record.Weight = ReadUInt16(data, ref position);
                    record.Port = ReadUInt16(data, ref position);
                    record.Target = ReadName(data, end, ref position);
                    break;
                case FileTransferDnsRecord.TypeTxt:
                    while (position < end)
                    {
                        var count = data[position++];
                        if (count == 0)
                        {
                            record.Texts.Add(string.Empty);
                            continue;
                        }
                        if (position + count > end) throw new InvalidDataException("A TXT string overran its record.");
                        record.Texts.Add(Encoding.UTF8.GetString(data, position, count));
                        position += count;
                    }
                    record.Text = record.Texts.Count > 0 ? record.Texts[0] : string.Empty;
                    break;
                case FileTransferDnsRecord.TypeA:
                    if (length != 4) throw new InvalidDataException("An A record must be four bytes.");
                    record.Address = data[position] + "." + data[position + 1] + "." + data[position + 2] + "." + data[position + 3];
                    break;
                default:
                    // Unknown types are ignored rather than treated as an error, as mDNS requires.
                    break;
            }
            position = end;
            return record;
        }

        private static void WriteName(MemoryStream stream, string name)
        {
            var value = (name ?? string.Empty).Trim('.');
            if (value.Length == 0)
            {
                stream.WriteByte(0);
                return;
            }
            var bytes = Encoding.UTF8.GetBytes(value);
            if (bytes.Length > MaximumNameLength - 2)
            {
                throw new InvalidDataException("A DNS name was longer than 255 bytes.");
            }
            var offset = 0;
            while (offset < bytes.Length)
            {
                var dot = -1;
                for (var index = offset; index < bytes.Length; index++)
                {
                    if (bytes[index] == '.')
                    {
                        dot = index;
                        break;
                    }
                }
                var end = dot < 0 ? bytes.Length : dot;
                var length = end - offset;
                if (length <= 0)
                {
                    throw new InvalidDataException("A DNS name contained an empty label.");
                }
                if (length > 63) throw new InvalidDataException("A DNS label was longer than 63 bytes.");
                stream.WriteByte((byte)length);
                stream.Write(bytes, offset, length);
                offset = dot < 0 ? bytes.Length : dot + 1;
            }
            stream.WriteByte(0);
        }

        private static string ReadName(byte[] data, int limit, ref int position)
        {
            var builder = new StringBuilder();
            var cursor = position;
            var jumps = 0;
            var jumped = false;
            while (true)
            {
                if (cursor >= limit) throw new InvalidDataException("A DNS name overran the packet.");
                var count = data[cursor];
                if (count == 0)
                {
                    cursor++;
                    if (!jumped) position = cursor;
                    break;
                }
                if ((count & 0xC0) == 0xC0)
                {
                    if (cursor + 1 >= limit) throw new InvalidDataException("A DNS pointer was truncated.");
                    var pointer = ((count & 0x3F) << 8) | data[cursor + 1];
                    if (!jumped) position = cursor + 2;
                    jumped = true;
                    jumps++;
                    if (jumps > MaximumPointerJumps || pointer >= limit)
                    {
                        throw new InvalidDataException("A DNS name used an unusable compression pointer.");
                    }
                    cursor = pointer;
                    continue;
                }
                if ((count & 0xC0) != 0) throw new InvalidDataException("A DNS label used an unsupported length form.");
                cursor++;
                if (cursor + count > limit) throw new InvalidDataException("A DNS label overran the packet.");
                if (builder.Length > 0) builder.Append('.');
                builder.Append(Encoding.UTF8.GetString(data, cursor, count));
                cursor += count;
                if (builder.Length > MaximumNameLength) throw new InvalidDataException("A DNS name was too long.");
            }
            return builder.ToString();
        }

        private static void WriteUInt16(MemoryStream stream, int value)
        {
            stream.WriteByte((byte)((value >> 8) & 0xFF));
            stream.WriteByte((byte)(value & 0xFF));
        }

        private static void WriteUInt32(MemoryStream stream, uint value)
        {
            stream.WriteByte((byte)((value >> 24) & 0xFF));
            stream.WriteByte((byte)((value >> 16) & 0xFF));
            stream.WriteByte((byte)((value >> 8) & 0xFF));
            stream.WriteByte((byte)(value & 0xFF));
        }

        private static int ReadUInt16(byte[] data, ref int position)
        {
            if (position + 2 > data.Length) throw new InvalidDataException("A DNS packet ended unexpectedly.");
            var value = (data[position] << 8) | data[position + 1];
            position += 2;
            return value;
        }

        private static long ReadUInt32(byte[] data, ref int position)
        {
            if (position + 4 > data.Length) throw new InvalidDataException("A DNS packet ended unexpectedly.");
            var value = ((long)data[position] << 24) | ((long)data[position + 1] << 16) |
                        ((long)data[position + 2] << 8) | data[position + 3];
            position += 4;
            return value;
        }
    }
}