using System;
using System.IO;
using System.Security.Cryptography;

namespace Clipman
{
    /// <summary>Streaming SHA-256 helpers shared by scanning, sending and verification.</summary>
    internal static class FileTransferHashing
    {
        public const int BufferBytes = 64 * 1024;

        public static string HashFileHex(string path, out long bytesRead)
        {
            bytesRead = 0;
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
                BufferBytes, FileOptions.SequentialScan))
            using (var sha = SHA256.Create())
            {
                var buffer = new byte[BufferBytes];
                int read;
                while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
                {
                    sha.TransformBlock(buffer, 0, read, null, 0);
                    bytesRead += read;
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return FileTransferProtocol.Hex(sha.Hash);
            }
        }

        public static string HashFileHex(string path)
        {
            long ignored;
            return HashFileHex(path, out ignored);
        }

        public static byte[] HashBytes(byte[] data, int offset, int count)
        {
            using (var sha = SHA256.Create())
            {
                return sha.ComputeHash(data, offset, count);
            }
        }

        public static byte[] HashText(string text)
        {
            if (text == null) return new byte[0];
            using (var sha = SHA256.Create())
            {
                return sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(text));
            }
        }

        public static bool ConstantTimeEquals(byte[] left, byte[] right)
        {
            if (left == null || right == null || left.Length != right.Length) return false;
            var difference = 0;
            for (var index = 0; index < left.Length; index++)
            {
                difference |= left[index] ^ right[index];
            }
            return difference == 0;
        }

        /// <summary>Hashes a slice of a file without loading the whole file.</summary>
        public static byte[] HashFileRegion(string path, long offset, int count)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read,
                BufferBytes, FileOptions.SequentialScan))
            {
                if (offset > 0) stream.Seek(offset, SeekOrigin.Begin);
                using (var sha = SHA256.Create())
                {
                    var buffer = new byte[BufferBytes];
                    var remaining = count;
                    while (remaining > 0)
                    {
                        var read = stream.Read(buffer, 0, Math.Min(buffer.Length, remaining));
                        if (read <= 0) throw new EndOfStreamException("A file ended before its expected length.");
                        sha.TransformBlock(buffer, 0, read, null, 0);
                        remaining -= read;
                    }
                    sha.TransformFinalBlock(new byte[0], 0, 0);
                    return sha.Hash;
                }
            }
        }
    }
}