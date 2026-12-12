package filetransfer

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"path"
	"strings"
	"unicode/utf8"
)

// Path reasons are stable strings shared with the other clients.
const (
	ReasonBlank            = "blank_name"
	ReasonSeparator        = "wrong_separator"
	ReasonAbsolute         = "absolute_path"
	ReasonTraversal        = "path_traversal"
	ReasonEmptySegment     = "empty_segment"
	ReasonTooDeep          = "too_deep"
	ReasonTooLong          = "too_long"
	ReasonSegmentTooLong   = "segment_too_long"
	ReasonReserved         = "reserved_name"
	ReasonDots             = "dot_name"
	ReasonTrailingDot      = "trailing_dot_or_space"
	ReasonIllegalCharacter = "illegal_character"
	ReasonStream           = "alternate_data_stream"
)

var reservedNames = map[string]bool{
	"CON": true, "PRN": true, "AUX": true, "NUL": true,
	"COM1": true, "COM2": true, "COM3": true, "COM4": true, "COM5": true,
	"COM6": true, "COM7": true, "COM8": true, "COM9": true,
	"LPT1": true, "LPT2": true, "LPT3": true, "LPT4": true, "LPT5": true,
	"LPT6": true, "LPT7": true, "LPT8": true, "LPT9": true,
	"CONIN$": true, "CONOUT$": true,
}

// ValidateRelativePath accepts only forward-slash relative paths that every supported platform can
// create safely. An empty reason means the path is usable.
func ValidateRelativePath(value string, limits Limits) string {
	if value == "" {
		return ReasonBlank
	}
	if limits.MaximumPathLength <= 0 {
		limits = DefaultLimits()
	}
	if utf8.RuneCountInString(value) > limits.MaximumPathLength {
		return ReasonTooLong
	}
	if strings.ContainsRune(value, '\\') {
		return ReasonSeparator
	}
	if strings.HasPrefix(value, "/") {
		return ReasonAbsolute
	}
	if strings.ContainsRune(value, ':') {
		return ReasonStream
	}
	segments := strings.Split(value, "/")
	if len(segments) > limits.MaximumPathDepth {
		return ReasonTooDeep
	}
	for _, segment := range segments {
		if reason := validateSegment(segment, limits); reason != "" {
			return reason
		}
	}
	return ""
}

// ValidateRootName applies the same segment rules to the display name of a selection.
func ValidateRootName(value string, limits Limits) string {
	if value == "" {
		return ReasonBlank
	}
	if strings.ContainsAny(value, `/\`) {
		return ReasonSeparator
	}
	if limits.MaximumPathLength <= 0 {
		limits = DefaultLimits()
	}
	return validateSegment(value, limits)
}

func validateSegment(segment string, limits Limits) string {
	if segment == "" {
		return ReasonEmptySegment
	}
	if segment == "." || segment == ".." {
		return ReasonTraversal
	}
	if len(segment) > limits.MaximumSegmentBytes {
		return ReasonSegmentTooLong
	}
	last := segment[len(segment)-1]
	if last == '.' || last == ' ' {
		return ReasonTrailingDot
	}
	for i := 0; i < len(segment); i++ {
		c := segment[i]
		if c < 0x20 || c == 0x7f {
			return ReasonIllegalCharacter
		}
		switch c {
		case '<', '>', '"', '|', '?', '*', '\\', '/':
			return ReasonIllegalCharacter
		}
	}
	stem := segment
	if dot := strings.Index(stem, "."); dot >= 0 {
		stem = stem[:dot]
	}
	stem = strings.TrimRight(stem, " ")
	if reservedNames[strings.ToUpper(stem)] {
		return ReasonReserved
	}
	if strings.Trim(segment, ".") == "" {
		return ReasonDots
	}
	return ""
}

// SafeJoin joins a validated relative path below root and proves the result stays inside it.
func SafeJoin(root, relative string, limits Limits) (string, error) {
	if strings.TrimSpace(root) == "" {
		return "", errors.New("missing_root")
	}
	if reason := ValidateRelativePath(relative, limits); reason != "" {
		return "", fmt.Errorf("%s", reason)
	}
	cleanRoot := path.Clean(strings.ReplaceAll(root, "\\", "/"))
	full := path.Clean(cleanRoot + "/" + relative)
	if full != cleanRoot && !strings.HasPrefix(full, cleanRoot+"/") {
		return "", errors.New(ReasonTraversal)
	}
	return full, nil
}

// Digest is the canonical hash over the entry table. Both ends compare it, so an edited manifest is
// refused even before any file data moves.
func (m *Manifest) Digest() string {
	var builder strings.Builder
	for index, entry := range m.Entries {
		if index > 0 {
			builder.WriteString("\n")
		}
		builder.WriteString(fmt.Sprintf("%d", index))
		builder.WriteString("\x1f")
		builder.WriteString(entry.RelativePath)
		builder.WriteString("\x1f")
		builder.WriteString(entry.Type)
		builder.WriteString("\x1f")
		if entry.IsDirectory() {
			builder.WriteString("0")
		} else {
			builder.WriteString(fmt.Sprintf("%d", entry.Size))
		}
		builder.WriteString("\x1f")
		if !entry.IsDirectory() {
			builder.WriteString(entry.SHA256)
		}
	}
	sum := sha256.Sum256([]byte(builder.String()))
	return hex.EncodeToString(sum[:])
}

// ChunkCount is the number of protocol chunks a file needs.
func (m *Manifest) ChunkCount(entry *Entry) int {
	if entry == nil || entry.IsDirectory() {
		return 0
	}
	if entry.Size <= 0 {
		return 1
	}
	chunk := m.ChunkSize
	if chunk <= 0 {
		chunk = DefaultChunkSize
	}
	return int((entry.Size + int64(chunk) - 1) / int64(chunk))
}

// ChunkLength bounds the last chunk of a file.
func (m *Manifest) ChunkLength(entry *Entry, chunkIndex int) int64 {
	if entry == nil || entry.IsDirectory() {
		return 0
	}
	chunk := m.ChunkSize
	if chunk <= 0 {
		chunk = DefaultChunkSize
	}
	start := int64(chunkIndex) * int64(chunk)
	remaining := entry.Size - start
	if remaining <= 0 {
		return 0
	}
	if remaining > int64(chunk) {
		return int64(chunk)
	}
	return remaining
}

// MarshalJSON emits exactly the documented wire keys.
func (m *Manifest) MarshalJSON() ([]byte, error) {
	type wireEntry struct {
		EntryID      string `json:"entry_id"`
		RelativePath string `json:"relative_path"`
		Type         string `json:"type"`
		Size         *int64 `json:"size,omitempty"`
		SHA256       string `json:"sha256,omitempty"`
		ModifiedTime int64  `json:"modified_time,omitempty"`
	}
	type wireManifest struct {
		Protocol         string      `json:"protocol"`
		TransferID       string      `json:"transfer_id"`
		Payload          string      `json:"payload,omitempty"`
		SourceDeviceID   string      `json:"source_device_id"`
		SourceDeviceName string      `json:"source_device_name"`
		Operation        string      `json:"operation"`
		RootName         string      `json:"root_name"`
		Layout           string      `json:"layout"`
		TotalFiles       int         `json:"total_files"`
		TotalDirectories int         `json:"total_directories"`
		TotalBytes       int64       `json:"total_bytes"`
		ChunkSize        int         `json:"chunk_size"`
		CreatedUnixMs    int64       `json:"created_unix_ms"`
		ExpiresUnixMs    int64       `json:"expires_unix_ms"`
		ManifestDigest   string      `json:"manifest_digest"`
		Entries          []wireEntry `json:"entries"`
	}
	out := wireManifest{
		Protocol:         m.Protocol,
		TransferID:       m.TransferID,
		Payload:          m.Payload,
		SourceDeviceID:   m.SourceDeviceID,
		SourceDeviceName: m.SourceDeviceName,
		Operation:        m.Operation,
		RootName:         m.RootName,
		Layout:           m.Layout,
		TotalFiles:       m.TotalFiles,
		TotalDirectories: m.TotalDirectories,
		TotalBytes:       m.TotalBytes,
		ChunkSize:        m.ChunkSize,
		CreatedUnixMs:    m.CreatedUnixMs,
		ExpiresUnixMs:    m.ExpiresUnixMs,
		ManifestDigest:   m.Digest(),
	}
	out.Entries = make([]wireEntry, 0, len(m.Entries))
	for _, entry := range m.Entries {
		item := wireEntry{
			EntryID:      entry.EntryID,
			RelativePath: entry.RelativePath,
			Type:         entry.Type,
		}
		if !entry.IsDirectory() {
			// A zero-byte file still needs an explicit size; a pointer keeps "0" on the wire.
			size := entry.Size
			item.Size = &size
			item.SHA256 = entry.SHA256
			item.ModifiedTime = entry.ModifiedTime
		}
		out.Entries = append(out.Entries, item)
	}
	return json.Marshal(out)
}

// UnmarshalJSON verifies the protocol id and the manifest digest.
func (m *Manifest) UnmarshalJSON(data []byte) error {
	type wireEntry struct {
		EntryID      string `json:"entry_id"`
		RelativePath string `json:"relative_path"`
		Type         string `json:"type"`
		Size         *int64 `json:"size"`
		SHA256       string `json:"sha256"`
		ModifiedTime int64  `json:"modified_time"`
	}
	type wireManifest struct {
		Protocol         string      `json:"protocol"`
		TransferID       string      `json:"transfer_id"`
		Payload          string      `json:"payload"`
		SourceDeviceID   string      `json:"source_device_id"`
		SourceDeviceName string      `json:"source_device_name"`
		Operation        string      `json:"operation"`
		RootName         string      `json:"root_name"`
		Layout           string      `json:"layout"`
		TotalFiles       int         `json:"total_files"`
		TotalDirs        int         `json:"total_directories"`
		TotalBytes       int64       `json:"total_bytes"`
		ChunkSize        int         `json:"chunk_size"`
		CreatedUnixMs    int64       `json:"created_unix_ms"`
		ExpiresUnixMs    int64       `json:"expires_unix_ms"`
		ManifestDigest   string      `json:"manifest_digest"`
		Entries          []wireEntry `json:"entries"`
	}
	var raw wireManifest
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	if raw.Protocol != ProtocolID {
		return ErrUnsupportedProtocol
	}
	m.Protocol = raw.Protocol
	m.TransferID = raw.TransferID
	m.Payload = raw.Payload
	if m.Payload == "" {
		m.Payload = PayloadFiles
	}
	m.SourceDeviceID = raw.SourceDeviceID
	m.SourceDeviceName = raw.SourceDeviceName
	m.Operation = raw.Operation
	m.RootName = raw.RootName
	m.Layout = raw.Layout
	m.TotalFiles = raw.TotalFiles
	m.TotalDirectories = raw.TotalDirs
	m.TotalBytes = raw.TotalBytes
	m.ChunkSize = raw.ChunkSize
	m.CreatedUnixMs = raw.CreatedUnixMs
	m.ExpiresUnixMs = raw.ExpiresUnixMs
	m.Entries = make([]Entry, 0, len(raw.Entries))
	for index, item := range raw.Entries {
		entry := Entry{
			Index:        index,
			EntryID:      item.EntryID,
			RelativePath: item.RelativePath,
			Type:         item.Type,
			ModifiedTime: item.ModifiedTime,
		}
		if !entry.IsDirectory() {
			if item.Size == nil {
				return ErrEntryMissingSize
			}
			entry.Size = *item.Size
			entry.SHA256 = item.SHA256
		}
		m.Entries = append(m.Entries, entry)
	}
	if raw.ManifestDigest != "" && raw.ManifestDigest != m.Digest() {
		return ErrDigestMismatch
	}
	return nil
}

// ResolveDestination maps one entry to a path inside destination. A single_root manifest drops the
// root folder so a copied folder lands directly in the task folder, exactly like the desktop client.
func (m *Manifest) ResolveDestination(destination string, entry *Entry) (string, string) {
	relative := entry.RelativePath
	if m.Layout == LayoutSingleRoot {
		relative = m.RelativeInsideRoot(relative)
		if relative == "" {
			return destination, ""
		}
	}
	path, err := SafeJoin(destination, relative, DefaultLimits())
	if err != nil {
		return "", "destination_path_invalid"
	}
	return path, ""
}

// IsTextPayload reports whether this transfer is the clipboard text channel rather than files.
func (m *Manifest) IsTextPayload() bool {
	return m.Payload == PayloadText
}