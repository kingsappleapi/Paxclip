package filetransfer

import "math"

// file-transfer/2 constants. Every value here is part of the frozen contract
// (docs/file-transfer/06-direct-send-adr.md §3.8 and 08-contract-freeze.md); the Windows and macOS
// clients carry the same numbers, so a change on one side is a contract change, not a tweak.
const (
	// ProtocolIDV2 is the direct-send protocol string. v1 keeps its own identifier so an old peer
	// is never mistaken for one that understands OFFER.
	ProtocolIDV2 = "file-transfer/2"

	// ModeOffer is the HELLO mode of a direct send. A v2 connection is one offer, start to finish.
	ModeOffer = "offer"
	// ModeTransfer is what the answering side names itself in HELLO_ACK.
	ModeTransfer = "transfer"

	CapabilityOffer          = "offer"
	CapabilityDirectSave     = "direct-save"
	CapabilityStreamManifest = "stream-manifest"

	// MaximumEntriesV2 is the entry ceiling of one direct send (ADR-003, ADR §3.8).
	MaximumEntriesV2 = 200000

	// ManifestWindowMaximumEntries and ManifestWindowMaximumBytes bound one MANIFEST_PART.
	ManifestWindowMaximumEntries = 512
	ManifestWindowMaximumBytes   = MaximumControlBytes

	// OfferTTLMilliseconds is how long an unanswered quote stays valid (ADR-009).
	OfferTTLMilliseconds int64 = 60000
	// OfferWaitMilliseconds is how long a sender waits for the other person to answer.
	OfferWaitMilliseconds int64 = 120000
	// OfferPendingLimit is how many offers may wait on the user at once.
	OfferPendingLimit = 2
	// OfferRateLimitCount offers per device inside OfferRateLimitWindowMilliseconds.
	OfferRateLimitCount                    = 3
	OfferRateLimitWindowMilliseconds       = 60000
	OfferRequestTimeoutMilliseconds  int64 = 60000

	// DiskHeadroomBytes is kept free on the destination volume; DiskRecheckBytes is how often the
	// transfer re-checks free space (ADR-005).
	DiskHeadroomBytes int64 = 256 * 1024 * 1024
	DiskRecheckBytes  int64 = 64 * 1024 * 1024

	// PartSuffixV2 is the same suffix v1 uses, so an interrupted direct send resumes with the bytes
	// that are already on disk (ADR-013).
	PartSuffixV2 = ".clipvault-part"
)

// Capabilities is what this side advertises in HELLO_ACK. A sender that does not see "offer" must
// report direct_send_unsupported instead of guessing.
func Capabilities() []string {
	return []string{CapabilityOffer, CapabilityDirectSave, CapabilityStreamManifest}
}

// HasCapability reports whether the list contains the named capability, comparing exactly: a
// capability string is a wire token, not a display name.
func HasCapability(capabilities []string, capability string) bool {
	for _, value := range capabilities {
		if value == capability {
			return true
		}
	}
	return false
}

// V2Limits returns the limits of a direct send: no artificial byte or file-count ceiling, because a
// direct transfer is bounded by the destination volume (ADR-005). Only the entry ceiling survives.
func V2Limits() Limits {
	return Limits{
		MaximumFiles:         MaximumEntriesV2,
		MaximumEntries:       MaximumEntriesV2,
		MaximumFileBytes:     math.MaxInt64,
		MaximumTransferBytes: math.MaxInt64,
		MaximumPathDepth:     DefaultLimits().MaximumPathDepth,
		MaximumPathLength:    DefaultLimits().MaximumPathLength,
		MaximumSegmentBytes:  DefaultLimits().MaximumSegmentBytes,
		ChunkSize:            DefaultChunkSize,
	}
}
