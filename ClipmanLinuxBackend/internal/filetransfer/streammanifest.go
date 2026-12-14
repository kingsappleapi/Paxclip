package filetransfer

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
)

// StreamEntry is one row of a direct-send entry table. It carries no digest: file content digests
// arrive in ENTRY_COMPLETE, after the bytes (ADR-004). Index is the position in the whole table and
// is the only identifier used inside chunk frames.
type StreamEntry struct {
	EntryID      string
	RelativePath string
	Type         string
	Size         int64
	ModifiedUnix int64
	Index        int
}

// IsDirectory reports whether the row creates a folder.
func (e StreamEntry) IsDirectory() bool {
	return e.Type == EntryDirectory
}

// MarshalJSON emits exactly the documented keys: folders have no size and no modification time,
// while a zero-byte file still has to say "size": 0.
func (e StreamEntry) MarshalJSON() ([]byte, error) {
	if e.IsDirectory() {
		return json.Marshal(struct {
			EntryID      string `json:"entry_id"`
			RelativePath string `json:"relative_path"`
			Type         string `json:"type"`
		}{e.EntryID, e.RelativePath, e.Type})
	}
	return json.Marshal(struct {
		EntryID      string `json:"entry_id"`
		RelativePath string `json:"relative_path"`
		Type         string `json:"type"`
		Size         int64  `json:"size"`
		ModifiedUnix int64  `json:"modified_unix"`
	}{e.EntryID, e.RelativePath, e.Type, e.Size, e.ModifiedUnix})
}

// UnmarshalJSON is strict about the type token: an unknown type is a broken file list, not a folder.
func (e *StreamEntry) UnmarshalJSON(data []byte) error {
	var raw struct {
		EntryID      string `json:"entry_id"`
		RelativePath string `json:"relative_path"`
		Type         string `json:"type"`
		Size         *int64 `json:"size"`
		ModifiedUnix int64  `json:"modified_unix"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	entryType := raw.Type
	if entryType == "" {
		entryType = EntryFile
	}
	if entryType != EntryFile && entryType != EntryDirectory {
		return errors.New("unknown_entry_type")
	}
	e.EntryID = raw.EntryID
	e.RelativePath = raw.RelativePath
	e.Type = entryType
	e.ModifiedUnix = 0
	e.Size = 0
	if entryType == EntryFile {
		if raw.Size == nil {
			// Matches the desktop client: a file without a size is refused later as
			// entry_size_invalid instead of silently becoming empty.
			e.Size = -1
		} else {
			e.Size = *raw.Size
		}
		e.ModifiedUnix = raw.ModifiedUnix
	}
	return nil
}

// ManifestWindow is MANIFEST_PART (type 23): at most 512 entries and 1 MiB of JSON.
type ManifestWindow struct {
	Window  int           `json:"window"`
	Entries []StreamEntry `json:"entries"`
}

// ManifestEnd is MANIFEST_END (type 25): exact counters plus the digest of the whole table.
type ManifestEnd struct {
	TotalFiles       int    `json:"total_files"`
	TotalDirectories int    `json:"total_directories"`
	TotalBytes       int64  `json:"total_bytes"`
	Windows          int    `json:"windows"`
	ManifestDigest   string `json:"manifest_digest"`
}

// WindowAckEntry names the chunks of one entry the receiving side already holds.
type WindowAckEntry struct {
	Entry  int   `json:"entry"`
	Chunks []int `json:"chunks"`
}

// ManifestWindowAck is the receiver's answer to one window (type 24). The sender frees the window
// on it, so exactly one ack per window is part of the contract (ADR §7.1).
type ManifestWindowAck struct {
	Window        int              `json:"window"`
	BytesReceived int64            `json:"bytes_received"`
	Received      []WindowAckEntry `json:"received"`
}

// ChunksFor returns the chunks this side already has for one entry, or nil.
func (a *ManifestWindowAck) ChunksFor(entryIndex int) []int {
	if a == nil {
		return nil
	}
	for index := range a.Received {
		if a.Received[index].Entry == entryIndex {
			return a.Received[index].Chunks
		}
	}
	return nil
}

// OfferResult is OFFER_RESULT (type 22).
type OfferResult struct {
	Accepted    bool   `json:"accepted"`
	LandingName string `json:"landing_name,omitempty"`
	Reason      string `json:"reason,omitempty"`
	Message     string `json:"message,omitempty"`
}

// StreamIndex is the receiving side's entry table. Windows are appended one at a time and every
// refusal is a stable reason; the digest covers the flattened table, so how the sender split the
// windows cannot change it (manifest-digest/2, ADR §3.5).
type StreamIndex struct {
	limits   Limits
	entries  []StreamEntry
	seen     map[string]bool
	windows  int
	files    int
	bytes    int64
	digested string
	dirty    bool
}

// NewStreamIndex creates an empty table for one incoming transfer.
func NewStreamIndex(limits Limits) *StreamIndex {
	if limits.MaximumEntries <= 0 {
		limits = V2Limits()
	}
	return &StreamIndex{limits: limits, seen: map[string]bool{}}
}

// Count is how many rows the table holds.
func (i *StreamIndex) Count() int { return len(i.entries) }

// Windows is how many MANIFEST_PART frames arrived.
func (i *StreamIndex) Windows() int { return i.windows }

// FileCount is how many rows are files.
func (i *StreamIndex) FileCount() int { return i.files }

// DirectoryCount is how many rows are folders.
func (i *StreamIndex) DirectoryCount() int { return len(i.entries) - i.files }

// TotalBytes is the sum of the declared file sizes.
func (i *StreamIndex) TotalBytes() int64 { return i.bytes }

// Entries returns the table in order.
func (i *StreamIndex) Entries() []StreamEntry { return i.entries }

// Get returns one row, or ok=false when the index is out of range.
func (i *StreamIndex) Get(index int) (StreamEntry, bool) {
	if index < 0 || index >= len(i.entries) {
		return StreamEntry{}, false
	}
	return i.entries[index], true
}

// AppendWindow validates and appends one window, returning the index of its first row.
func (i *StreamIndex) AppendWindow(window *ManifestWindow) (first int, reason, message string) {
	first = len(i.entries)
	if window == nil {
		return first, "window_missing", "The sending device sent an empty file list."
	}
	if window.Window != i.windows {
		return first, "window_out_of_order", "The file list arrived out of order."
	}
	for _, entry := range window.Entries {
		if r := ValidateRelativePath(entry.RelativePath, i.limits); r != "" {
			return first, r, "The sending device proposed a name Paxclip will not create."
		}
		key := strings.ToLower(entry.RelativePath)
		if i.seen[key] {
			return first, "duplicate_path", "The file list repeated the same name."
		}
		if slash := strings.LastIndex(entry.RelativePath, "/"); slash > 0 {
			parent := strings.ToLower(entry.RelativePath[:slash])
			if !i.seen[parent] {
				return first, "parent_directory_missing", "The file list skipped a required folder."
			}
		}
		if entry.IsDirectory() {
			if entry.Size != 0 {
				return first, "directory_has_size", "The file list described a folder as a file."
			}
		} else if entry.Size < 0 {
			return first, "entry_size_invalid", "The file list did not say how large a file is."
		}
		entry.Index = len(i.entries)
		i.entries = append(i.entries, entry)
		i.seen[key] = true
		if !entry.IsDirectory() {
			i.files++
			i.bytes += entry.Size
		}
	}
	i.windows++
	i.dirty = true
	if len(i.entries) > i.limits.MaximumEntries {
		return first, "too_many_entries", "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder."
	}
	return first, "", ""
}

// ComputeDigest streams manifest-digest/2 over the flattened table.
func (i *StreamIndex) ComputeDigest() string {
	if !i.dirty && i.digested != "" {
		return i.digested
	}
	i.digested = ManifestDigestV2(i.entries)
	i.dirty = false
	return i.digested
}

// BuildEnd assembles the MANIFEST_END body that matches this table.
func (i *StreamIndex) BuildEnd() ManifestEnd {
	return ManifestEnd{
		TotalFiles:       i.FileCount(),
		TotalDirectories: i.DirectoryCount(),
		TotalBytes:       i.TotalBytes(),
		Windows:          i.windows,
		ManifestDigest:   i.ComputeDigest(),
	}
}

// Finish compares MANIFEST_END with what actually arrived. Counters are checked before the digest
// so a truncated stream is reported as truncated instead of as tampering.
func (i *StreamIndex) Finish(end *ManifestEnd) (reason, message string) {
	if end == nil {
		return "manifest_end_missing", "The file list never ended."
	}
	if end.TotalFiles != i.FileCount() || end.TotalDirectories != i.DirectoryCount() ||
		end.TotalBytes != i.TotalBytes() || end.Windows != i.windows {
		return "counters_mismatch", "The file list did not match its own item counts."
	}
	if end.ManifestDigest != i.ComputeDigest() {
		return "manifest_digest_mismatch", "The file list was altered in transit."
	}
	if len(i.entries) == 0 {
		return "empty_manifest", "There was nothing to copy."
	}
	return "", ""
}

// ManifestDigestV2 is manifest-digest/2 (ADR §3.5):
//
//	line_i = i US relative_path US type US size US (is_dir ? "" : modified_unix)
//	digest = hex(SHA-256(join("\n", line_i)))
//
// The index is global and never resets per window.
func ManifestDigestV2(entries []StreamEntry) string {
	hasher := sha256.New()
	for index := range entries {
		if index > 0 {
			hasher.Write([]byte("\n"))
		}
		hasher.Write([]byte(ManifestDigestLine(entries[index], index)))
	}
	return hex.EncodeToString(hasher.Sum(nil))
}

// ManifestDigestLine is one line of manifest-digest/2 without its trailing newline.
func ManifestDigestLine(entry StreamEntry, index int) string {
	var builder strings.Builder
	builder.WriteString(strconv.Itoa(index))
	builder.WriteByte(0x1f)
	builder.WriteString(entry.RelativePath)
	builder.WriteByte(0x1f)
	builder.WriteString(entry.Type)
	builder.WriteByte(0x1f)
	size := entry.Size
	if entry.IsDirectory() {
		size = 0
	}
	builder.WriteString(strconv.FormatInt(size, 10))
	builder.WriteByte(0x1f)
	if !entry.IsDirectory() {
		builder.WriteString(strconv.FormatInt(entry.ModifiedUnix, 10))
	}
	return builder.String()
}

// validateWindowAck rejects an acknowledgement that cannot be trusted. The sender only needs the
// chunk list; the rest is progress information.
func validateWindowAck(ack *ManifestWindowAck, window *ManifestWindow) error {
	if ack == nil {
		return errors.New("window_ack_invalid")
	}
	if window != nil && ack.Window != window.Window {
		return fmt.Errorf("window_ack_invalid: ack for window %d answered window %d", ack.Window, window.Window)
	}
	return nil
}
