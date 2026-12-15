using System;
using System.IO;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace Clipman
{
    /// <summary>
    /// Certificate chain validation against a configured private authority. The history client and
    /// the file-relay client must accept exactly the same servers, so the rule lives in one place.
    /// </summary>
    internal static class ServerTransportPinning
    {
        public static X509Certificate2 ParsePrivateAuthority(string pem, string expectedHost, string serverUrl)
        {
            if (string.IsNullOrWhiteSpace(pem)) return null;
            ServerCertificateAuthority authority;
            string error;
            if (!ServerSettingsSanitizer.TryParseCertificateAuthority(pem, serverUrl, out authority, out error) ||
                authority == null)
            {
                throw new InvalidDataException("Paxclip could not use the configured private certificate authority: " + error);
            }
            if (!string.IsNullOrWhiteSpace(expectedHost) &&
                !string.Equals(expectedHost.Trim(), authority.Host, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidDataException("The private certificate authority is configured for a different server host.");
            }
            return new X509Certificate2(authority.RawData);
        }

        public static bool Validate(X509Certificate2 privateAuthority, X509Certificate certificate,
            X509Chain suppliedChain, SslPolicyErrors errors)
        {
            if (certificate == null || privateAuthority == null) return false;
            if ((errors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0 ||
                (errors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0)
            {
                return false;
            }

            using (var leaf = new X509Certificate2(certificate))
            using (var chain = new X509Chain())
            {
                chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                chain.ChainPolicy.VerificationFlags = X509VerificationFlags.AllowUnknownCertificateAuthority;
                chain.ChainPolicy.ApplicationPolicy.Add(new Oid("1.3.6.1.5.5.7.3.1"));
                chain.ChainPolicy.ExtraStore.Add(privateAuthority);
                if (suppliedChain != null)
                {
                    foreach (X509ChainElement element in suppliedChain.ChainElements)
                    {
                        if (!string.Equals(element.Certificate.Thumbprint, leaf.Thumbprint, StringComparison.OrdinalIgnoreCase))
                        {
                            chain.ChainPolicy.ExtraStore.Add(element.Certificate);
                        }
                    }
                }

                chain.Build(leaf);
                foreach (X509ChainStatus status in chain.ChainStatus)
                {
                    if (status.Status != X509ChainStatusFlags.NoError &&
                        status.Status != X509ChainStatusFlags.UntrustedRoot)
                    {
                        return false;
                    }
                }
                if (chain.ChainElements.Count == 0) return false;
                var root = chain.ChainElements[chain.ChainElements.Count - 1].Certificate;
                return ByteArraysEqual(root.RawData, privateAuthority.RawData);
            }
        }

        public static bool ByteArraysEqual(byte[] first, byte[] second)
        {
            if (first == null || second == null || first.Length != second.Length) return false;
            var difference = 0;
            for (var index = 0; index < first.Length; index++)
            {
                difference |= first[index] ^ second[index];
            }
            return difference == 0;
        }
    }
}