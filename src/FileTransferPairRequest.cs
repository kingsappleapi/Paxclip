using System;

namespace Clipman
{
    /// <summary>
    /// One device asking to be paired, as shown to the person who has to approve it. The name and
    /// address are what the requesting device says about itself; the certificate pin is the value it
    /// cannot choose, and the short fingerprint lets a careful user compare both screens.
    /// </summary>
    internal sealed class FileTransferPairRequest
    {
        public string DeviceId { get; set; }
        public string DeviceName { get; set; }
        public string Address { get; set; }
        public int Port { get; set; }
        public string CertificatePin { get; set; }

        public FileTransferPairRequest()
        {
            DeviceId = string.Empty;
            DeviceName = string.Empty;
            Address = string.Empty;
            CertificatePin = string.Empty;
        }

        public string Fingerprint
        {
            get { return ShortFingerprint(CertificatePin); }
        }

        /// <summary>First 64 bits of the certificate hash, grouped so it can be read aloud.</summary>
        public static string ShortFingerprint(string certificatePin)
        {
            var value = (certificatePin ?? string.Empty).ToUpperInvariant();
            if (value.Length < 16) return string.Empty;
            return value.Substring(0, 4) + "-" + value.Substring(4, 4) + "-" +
                   value.Substring(8, 4) + "-" + value.Substring(12, 4);
        }
    }
}
