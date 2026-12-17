using System;
using System.Collections.Generic;

namespace Clipman
{
    /// <summary>
    /// Pending offers and the per-device rate limit (ADR-009). At most two offers may be waiting on
    /// the user; a third gets "busy" and is never shown. One device may not ring the bell more than
    /// three times in 60 seconds.
    /// </summary>
    internal sealed class FileTransferOfferQueue
    {
        private readonly object sync = new object();
        private readonly Dictionary<string, List<long>> offers = new Dictionary<string, List<long>>(StringComparer.OrdinalIgnoreCase);
        private int pending;

        public int Pending
        {
            get { lock (sync) { return pending; } }
        }

        /// <summary>
        /// Reserves a slot before the offer dialog opens. Returns false with a stable reason when the
        /// offer must be refused without showing anything.
        /// </summary>
        public bool TryBegin(string deviceId, long nowUnixMs, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            var key = deviceId ?? string.Empty;
            lock (sync)
            {
                List<long> history = null;
                if (key.Length > 0 && offers.TryGetValue(key, out history))
                {
                    history.RemoveAll(delegate(long at) { return nowUnixMs - at > FileTransferProtocol.OfferRateLimitWindowMilliseconds; });
                    if (history.Count >= FileTransferProtocol.OfferRateLimitCount)
                    {
                        reason = "too_many_offers";
                        message = Localization.T("This device offered files too many times in a row. Wait a minute and try again.");
                        return false;
                    }
                }
                if (pending >= FileTransferProtocol.OfferPendingLimit)
                {
                    reason = "busy";
                    message = Localization.T("Two offers are already waiting on this device. Answer them first.");
                    return false;
                }
                if (key.Length > 0)
                {
                    if (history == null)
                    {
                        history = new List<long>();
                        offers[key] = history;
                    }
                    history.Add(nowUnixMs);
                }
                pending++;
                return true;
            }
        }

        /// <summary>Releases the slot. Always call it, including on refusal and on timeout.</summary>
        public void End()
        {
            lock (sync)
            {
                if (pending > 0) pending--;
            }
        }

        public void Clear()
        {
            lock (sync)
            {
                offers.Clear();
                pending = 0;
            }
        }
    }

    /// <summary>
    /// "This session only" authorisation for an unpaired device (ADR-007). It lives in memory, is
    /// dropped when the connection ends, and never reaches paired-devices.json.
    /// </summary>
    internal sealed class FileTransferSessionGrant
    {
        private readonly object sync = new object();
        private readonly Dictionary<string, long> grants = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);

        public void Grant(string pin, long nowUnixMs, long durationMilliseconds)
        {
            if (string.IsNullOrEmpty(pin)) return;
            lock (sync) { grants[pin] = nowUnixMs + Math.Max(0, durationMilliseconds); }
        }

        public bool IsGranted(string pin, long nowUnixMs)
        {
            if (string.IsNullOrEmpty(pin)) return false;
            lock (sync)
            {
                long until;
                if (!grants.TryGetValue(pin, out until)) return false;
                if (nowUnixMs > until)
                {
                    grants.Remove(pin);
                    return false;
                }
                return true;
            }
        }

        public void Revoke(string pin)
        {
            if (string.IsNullOrEmpty(pin)) return;
            lock (sync) { grants.Remove(pin); }
        }

        public int Count
        {
            get { lock (sync) { return grants.Count; } }
        }

        public void Clear()
        {
            lock (sync) { grants.Clear(); }
        }
    }
}
