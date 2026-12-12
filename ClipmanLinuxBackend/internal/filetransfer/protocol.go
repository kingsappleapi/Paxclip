// Package filetransfer holds the LAN file clipboard protocol kernel: manifest scanning rules,
// path safety, chunk math and the task state machine. It mirrors src/FileTransferProtocol.cs and
// the shared vectors in tools/file-transfer-vectors, so both ends of a transfer agree exactly.
package filetransfer

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"time"
)

// ProtocolID is the only protocol string this version accepts.
const ProtocolID = "file-transfer/1"

const (
	DefaultChunkSize = 4 * 1024 * 1024
	MinimumChunkSize = 64 * 1024
	MaximumChunkSize = 4 * 1024 * 1024

	MaximumControlBytes = 1024 * 1024
	MaximumFrameBytes   = MaximumChunkSize + 64*1024

	OperationCopy = "copy"

	PayloadFiles = "files"
	PayloadText  = "text"

	LayoutSingleRoot = "single_root"
	LayoutFlat       = "flat"

	EntryFile      = "file"
	EntryDirectory = "directory"

	ServiceType = "_clipman-file._tcp"
)

// Limits are configurable per device; these are the defaults the protocol document lists.
type Limits struct {
	MaximumFiles         int
	MaximumEntries       int
	MaximumFileBytes     int64
	MaximumTransferBytes int64
	MaximumPathDepth     int
	MaximumPathLength    int
	MaximumSegmentBytes  int
	ChunkSize            int
}

func DefaultLimits() Limits {
	return Limits{
		MaximumFiles:         10000,
		MaximumEntries:       20000,
		MaximumFileBytes:     20 * 1024 * 1024 * 1024,
		MaximumTransferBytes: 50 * 1024 * 1024 * 1024,
		MaximumPathDepth:     64,
		MaximumPathLength:    4096,
		MaximumSegmentBytes:  255,
		ChunkSize:            DefaultChunkSize,
	}
}

// NowUnixMs returns the same clock basis as the desktop clients.
func NowUnixMs() int64 {
	return time.Now().UnixNano() / int64(time.Millisecond)
}

// HexSHA256 is the wire form of every checksum in this protocol.
func HexSHA256(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// IsSHA256Hex reports whether value is a lowercase 64-character hex digest.
func IsSHA256Hex(value string) bool {
	if len(value) != 64 {
		return false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') {
			continue
		}
		return false
	}
	return true
}

// FormatBytes is used by summaries and the desktop menus.
func FormatBytes(bytes int64) string {
	if bytes < 1024 {
		return fmt.Sprintf("%d B", bytes)
	}
	units := []string{"KB", "MB", "GB", "TB"}
	value := float64(bytes)
	unit := -1
	for value >= 1024 && unit < len(units)-1 {
		value /= 1024
		unit++
	}
	if value >= 100 {
		return fmt.Sprintf("%.0f %s", value, units[unit])
	}
	return fmt.Sprintf("%.1f %s", value, units[unit])
}