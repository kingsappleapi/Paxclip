package filetransfer

import (
	"errors"
	"strings"
)

// Manifest errors are stable enough to log and to show a translated message for.
var (
	ErrUnsupportedProtocol = errors.New("unsupported_protocol")
	ErrDigestMismatch      = errors.New("manifest_digest_mismatch")
	ErrEntryMissingSize    = errors.New("entry_missing_size")
)

// Entry is one file or folder in a transfer. Index is the position in the manifest and is the only
// identifier used inside chunk frames.
type Entry struct {
	Index        int    `json:"-"`
	EntryID      string `json:"entry_id"`
	RelativePath string `json:"relative_path"`
	Type         string `json:"type"`
	Size         int64  `json:"size"`
	SHA256       string `json:"sha256,omitempty"`
	ModifiedTime int64  `json:"modified_time,omitempty"`
}

// IsDirectory reports whether the entry creates a folder rather than a file.
func (e Entry) IsDirectory() bool {
	return e.Type == EntryDirectory
}

// Manifest is the file list both devices agree on.
type Manifest struct {
	Protocol         string  `json:"protocol"`
	TransferID       string  `json:"transfer_id"`
	Payload          string  `json:"payload,omitempty"`
	SourceDeviceID   string  `json:"source_device_id"`
	SourceDeviceName string  `json:"source_device_name"`
	Operation        string  `json:"operation"`
	RootName         string  `json:"root_name"`
	Layout           string  `json:"layout"`
	TotalFiles       int     `json:"total_files"`
	TotalDirectories int     `json:"total_directories"`
	TotalBytes       int64   `json:"total_bytes"`
	ChunkSize        int     `json:"chunk_size"`
	CreatedUnixMs    int64   `json:"created_unix_ms"`
	ExpiresUnixMs    int64   `json:"expires_unix_ms"`
	Entries          []Entry `json:"entries"`
}

// NewManifest builds an empty copy manifest for one transfer id.
func NewManifest(transferID, deviceID, deviceName, rootName, layout string) *Manifest {
	return &Manifest{
		Protocol:         ProtocolID,
		TransferID:       transferID,
		Payload:          PayloadFiles,
		SourceDeviceID:   deviceID,
		SourceDeviceName: deviceName,
		Operation:        OperationCopy,
		RootName:         rootName,
		Layout:           layout,
		ChunkSize:        DefaultChunkSize,
		CreatedUnixMs:    NowUnixMs(),
	}
}

// Validate checks the manifest against its own counters and the configured limits. The returned
// reason is stable; the message is meant for a person.
func (m *Manifest) Validate(limits Limits, allowExpired bool) (reason string, message string) {
	if limits.MaximumEntries <= 0 {
		limits = DefaultLimits()
	}
	if m.Operation != OperationCopy {
		return "operation_not_supported", "Only copying is supported between devices. Cut stays on this computer."
	}
	if m.Payload != "" && m.Payload != PayloadFiles && m.Payload != PayloadText {
		return "payload_not_supported", "The sending device used a clipboard payload this version does not understand."
	}
	if m.Layout != LayoutFlat && m.Layout != LayoutSingleRoot {
		return "layout_not_supported", "The sending device used a folder layout this version does not understand."
	}
	if m.ChunkSize < MinimumChunkSize || m.ChunkSize > MaximumChunkSize {
		return "chunk_size_out_of_range", "The sending device proposed an unsupported chunk size."
	}
	if m.TotalFiles < 0 || m.TotalDirectories < 0 || m.TotalBytes < 0 {
		return "counters_invalid", "The file list was incomplete."
	}
	if len(m.Entries) == 0 {
		return "empty_manifest", "There was nothing to copy."
	}
	if len(m.Entries) > limits.MaximumEntries {
		return "too_many_entries", "This selection has more items than Clipman can transfer at once."
	}
	if m.TotalFiles > limits.MaximumFiles {
		return "too_many_files", "This selection has more files than Clipman can transfer at once."
	}
	if m.TotalBytes > limits.MaximumTransferBytes {
		return "transfer_too_large", "This selection is larger than the configured transfer limit."
	}
	if !allowExpired && m.ExpiresUnixMs > 0 && NowUnixMs() > m.ExpiresUnixMs {
		return "expired", "This transfer expired before it finished."
	}
	if r := ValidateRootName(m.RootName, limits); r != "" {
		return r, "The sending device used an unusable top-level name."
	}

	seen := make(map[string]bool, len(m.Entries))
	files, directories := 0, 0
	var bytes int64
	for index := range m.Entries {
		entry := &m.Entries[index]
		if r := ValidateRelativePath(entry.RelativePath, limits); r != "" {
			return r, "The sending device proposed a file name Clipman will not create."
		}
		key := strings.ToLower(entry.RelativePath)
		if seen[key] {
			return "duplicate_path", "The file list repeated the same name."
		}
		seen[key] = true
		if entry.IsDirectory() {
			directories++
			if entry.Size != 0 {
				return "directory_has_size", "The file list described a folder as a file."
			}
			continue
		}
		files++
		if entry.Size < 0 || entry.Size > limits.MaximumFileBytes {
			return "file_too_large", "A file in this selection is larger than the configured limit."
		}
		if !IsSHA256Hex(entry.SHA256) {
			return "entry_hash_invalid", "The file list did not include a usable checksum."
		}
		bytes += entry.Size
	}
	if files != m.TotalFiles || directories != m.TotalDirectories {
		return "counters_mismatch", "The file list did not match its own item counts."
	}
	if bytes != m.TotalBytes {
		return "byte_count_mismatch", "The file list did not match its own size."
	}

	for index := range m.Entries {
		entry := &m.Entries[index]
		slash := strings.LastIndex(entry.RelativePath, "/")
		if slash < 0 {
			continue
		}
		parent := entry.RelativePath[:slash]
		if !seen[strings.ToLower(parent)] {
			return "parent_directory_missing", "The file list skipped a required folder."
		}
	}
	return "", ""
}

// RelativeInsideRoot drops the root folder prefix used by the single-root layout.
func (m *Manifest) RelativeInsideRoot(relative string) string {
	prefix := m.RootName + "/"
	if strings.HasPrefix(relative, prefix) {
		return relative[len(prefix):]
	}
	if relative == m.RootName {
		return ""
	}
	return relative
}

// DestinationFor is the folder received files land in: the task folder, plus the root name when a
// single folder was copied.
func (m *Manifest) DestinationFor(taskRoot string) string {
	if m.Layout == LayoutSingleRoot {
		return taskRoot + "/" + m.RootName
	}
	return taskRoot
}

// DescribeSummary is the one-line label used by the transfer history.
func (m *Manifest) DescribeSummary() string {
	var builder strings.Builder
	builder.WriteString(m.RootName)
	if m.TotalFiles == 1 {
		builder.WriteString(" (1 file")
	} else {
		builder.WriteString(" (")
		builder.WriteString(itoa(m.TotalFiles))
		builder.WriteString(" files")
	}
	if m.TotalDirectories > 0 {
		builder.WriteString(", ")
		builder.WriteString(itoa(m.TotalDirectories))
		builder.WriteString(" folders")
	}
	builder.WriteString(", ")
	builder.WriteString(FormatBytes(m.TotalBytes))
	builder.WriteString(")")
	return builder.String()
}

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	negative := value < 0
	if negative {
		value = -value
	}
	var digits [20]byte
	position := len(digits)
	for value > 0 {
		position--
		digits[position] = byte('0' + value%10)
		value /= 10
	}
	if negative {
		position--
		digits[position] = '-'
	}
	return string(digits[position:])
}