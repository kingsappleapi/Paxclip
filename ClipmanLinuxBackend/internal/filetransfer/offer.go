package filetransfer

import "strings"

// Offer is the OFFER frame (type 21). It is a quote, not a manifest: it carries a stat snapshot and
// an estimate, and nothing on disk is touched until the other person answers (ADR-002).
type Offer struct {
	TransferID      string   `json:"transfer_id"`
	Operation       string   `json:"operation"`
	Payload         string   `json:"payload"`
	Layout          string   `json:"layout"`
	RootName        string   `json:"root_name"`
	TopLevel        []string `json:"top_level"`
	EntriesEstimate *int64   `json:"entries_estimate"`
	BytesEstimate   *int64   `json:"bytes_estimate"`
	ChunkSize       int      `json:"chunk_size"`
	CreatedUnixMs   int64    `json:"created_unix_ms"`
	ExpiresUnixMs   int64    `json:"expires_unix_ms"`
}

// IsSingleRoot reports whether the selection is one folder copied as a folder.
func (o *Offer) IsSingleRoot() bool {
	return o != nil && o.Layout == LayoutSingleRoot
}

// IsExpired reports whether the quote is past its own expiry. Both sides use this rule (ADR-009).
func (o *Offer) IsExpired(nowUnixMs int64) bool {
	return o != nil && o.ExpiresUnixMs > 0 && nowUnixMs > o.ExpiresUnixMs
}

// Validate applies the refusal order of ADR §3.3 exactly: payload, layout, root name, top-level
// names, chunk size, entry estimate, expiry, free space. AvailableBytes may be nil when the
// destination is not known yet or the volume refused to answer.
func (o *Offer) Validate(limits Limits, nowUnixMs int64, availableBytes *int64) (reason, message string) {
	if o == nil {
		return "offer_invalid", "The offer could not be read."
	}
	if limits.MaximumEntries <= 0 {
		limits = V2Limits()
	}

	payload := o.Payload
	if payload == "" {
		payload = PayloadFiles
	}
	if payload != PayloadFiles {
		return "payload_not_supported", "Direct send only carries files. Copy text and it goes through the ordinary clipboard sync."
	}

	if o.Layout != LayoutFlat && o.Layout != LayoutSingleRoot {
		return "layout_not_supported", "The sending device used a folder layout this version does not understand."
	}

	if name := ValidateOfferRootName(o.RootName, limits); name != "" {
		return name, "The sending device offered a top-level name Paxclip will not create."
	}
	if len(o.TopLevel) == 0 {
		return "empty_selection", "The sending device did not name anything to send."
	}
	for _, top := range o.TopLevel {
		if name := ValidateOfferRootName(top, limits); name != "" {
			return name, "The sending device offered a top-level name Paxclip will not create."
		}
	}

	if o.ChunkSize < MinimumChunkSize || o.ChunkSize > MaximumChunkSize {
		return "chunk_size_out_of_range", "The sending device proposed an unsupported chunk size."
	}

	if o.EntriesEstimate != nil && *o.EntriesEstimate > MaximumEntriesV2 {
		return "too_many_entries", "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder."
	}

	if o.IsExpired(nowUnixMs) {
		// Direct send says offer_expired; v1 says expired and keeps saying it (ADR §4).
		return "offer_expired", "This offer expired before it was answered."
	}

	if availableBytes != nil && o.BytesEstimate != nil && *o.BytesEstimate > 0 {
		if *availableBytes < *o.BytesEstimate+DiskHeadroomBytes {
			return "no_disk_space", "The destination does not have enough free space for this selection."
		}
	}
	return "", ""
}

// ValidateOfferRootName checks a top-level name as one segment. Traversal is reported before the
// separator rule: "../etc" is an escape attempt, not a naming mistake (ADR §3.3).
func ValidateOfferRootName(name string, limits Limits) string {
	if name == "" {
		return ReasonBlank
	}
	if strings.ContainsAny(name, `/\`) {
		for _, segment := range strings.FieldsFunc(name, func(r rune) bool { return r == '/' || r == '\\' }) {
			if segment == ".." {
				return ReasonTraversal
			}
		}
	}
	return ValidateRootName(name, limits)
}
