package filetransfer

import (
	"crypto/sha256"
	"encoding/hex"
	"hash"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// directEntry is one file being written straight into the folder the user picked.
type directEntry struct {
	Entry     StreamEntry
	FinalPath string
	PartPath  string
	Received  int64
	Completed bool
	Resumed   bool
	file      *os.File
	rolling   hash.Hash
}

// DirectWriter writes received bytes under the final folder without ever exposing a half-written
// file: data lives in "<name>.clipvault-part" and is renamed only after the digest matched
// (ADR-004, ADR §3.6). It is used from a single goroutine per connection.
type DirectWriter struct {
	DestinationRoot string
	rootName        string
	singleRoot      bool
	chunkSize       int
	entries         map[int]*directEntry
	created         []string
	totalWritten    int64
	lastDiskCheck   int64
}

// NewDirectWriter prepares a writer for one accepted offer.
func NewDirectWriter(chosenDirectory, rootName string, singleRoot bool, chunkSize int) (*DirectWriter, error) {
	if strings.TrimSpace(chosenDirectory) == "" {
		return nil, os.ErrInvalid
	}
	absolute, err := filepath.Abs(chosenDirectory)
	if err != nil {
		return nil, err
	}
	if chunkSize <= 0 {
		chunkSize = DefaultChunkSize
	}
	return &DirectWriter{
		DestinationRoot: filepath.Clean(absolute),
		rootName:        rootName,
		singleRoot:      singleRoot,
		chunkSize:       chunkSize,
		entries:         map[int]*directEntry{},
	}, nil
}

// LandingPath is the folder the selection lands in.
func (w *DirectWriter) LandingPath() string {
	if !w.singleRoot || w.rootName == "" {
		return w.DestinationRoot
	}
	return filepath.Join(w.DestinationRoot, w.rootName)
}

// ReserveRoot picks the landing path, appending " (2)", " (3)" rather than merging into an existing
// folder (ADR-006). The dialog shows whatever this returns.
func ReserveRoot(chosenDirectory, rootName string) (string, error) {
	root, err := filepath.Abs(chosenDirectory)
	if err != nil {
		return "", err
	}
	landing := filepath.Join(root, rootName)
	if !pathExists(landing) {
		return landing, nil
	}
	extension := filepath.Ext(rootName)
	stem := strings.TrimSuffix(rootName, extension)
	if stem == "" {
		stem = rootName
	}
	for attempt := 2; attempt < 10000; attempt++ {
		candidate := filepath.Join(root, stem+" ("+itoa(attempt)+")"+extension)
		if !pathExists(candidate) {
			return candidate, nil
		}
	}
	return "", os.ErrExist
}

func pathExists(path string) bool {
	_, err := os.Lstat(path)
	return err == nil
}

// StripRoot drops the root folder prefix of a single-root transfer.
func (w *DirectWriter) StripRoot(relative string) string {
	if relative == "" {
		return ""
	}
	prefix := w.rootName + "/"
	if strings.HasPrefix(relative, prefix) {
		return relative[len(prefix):]
	}
	if relative == w.rootName {
		return ""
	}
	return relative
}

// Prepare creates the folders declared so far and reserves the part path of one file.
func (w *DirectWriter) Prepare(entry StreamEntry) (reason, message string) {
	relative := entry.RelativePath
	if w.singleRoot {
		relative = w.StripRoot(relative)
	}
	if relative == "" {
		// The single root folder itself: it must exist before any child is written into it.
		if err := os.MkdirAll(w.LandingPath(), 0700); err != nil {
			return "destination_unwritable", "Paxclip could not create the destination folder: " + err.Error()
		}
		return "", ""
	}
	full, err := safeJoinInside(w.LandingPath(), relative)
	if err != nil {
		return "destination_path_invalid", "The sending device proposed a path Paxclip will not create."
	}
	if err := guardNoSymlinkBelow(w.DestinationRoot, full); err != nil {
		return "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	if entry.IsDirectory() {
		if !pathExists(full) {
			if err := os.MkdirAll(full, 0700); err != nil {
				return "destination_unwritable", "Paxclip could not create the destination folder: " + err.Error()
			}
			w.created = append(w.created, full)
		}
		return "", ""
	}
	parent := filepath.Dir(full)
	if !pathExists(parent) {
		if err := os.MkdirAll(parent, 0700); err != nil {
			return "destination_unwritable", "Paxclip could not create the destination folder: " + err.Error()
		}
		w.created = append(w.created, parent)
	}
	partPath := full + PartSuffixV2
	if err := guardNoSymlinkBelow(w.DestinationRoot, partPath); err != nil {
		return "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	w.entries[entry.Index] = &directEntry{
		Entry:     entry,
		FinalPath: full,
		PartPath:  partPath,
	}
	return "", ""
}

// Open opens the part file and rebuilds this side's rolling digest from whatever is already on disk
// (prefix re-hash, ADR-004). A truncated tail is cut back to the last chunk boundary.
func (w *DirectWriter) Open(entry StreamEntry) (resumeOffset int64, reason, message string) {
	direct, ok := w.entries[entry.Index]
	if !ok {
		return 0, "entry_not_prepared", "The receiving side lost track of a file."
	}
	if err := guardNoSymlinkBelow(w.DestinationRoot, direct.FinalPath); err != nil {
		return 0, "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	if err := guardNoSymlinkBelow(w.DestinationRoot, direct.PartPath); err != nil {
		return 0, "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	file, err := os.OpenFile(direct.PartPath, os.O_RDWR|os.O_CREATE|openNoFollowFlag, 0600)
	if err != nil {
		return 0, "destination_unwritable", "Paxclip could not open a file for writing: " + err.Error()
	}
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		file.Close()
		return 0, "destination_path_invalid", "The destination path is not a regular file."
	}
	existing := info.Size()
	aligned := existing - existing%int64(w.chunkSize)
	if aligned != existing {
		if err := file.Truncate(aligned); err != nil {
			file.Close()
			return 0, "destination_unwritable", "Paxclip could not open a file for writing: " + err.Error()
		}
	}
	direct.file = file
	direct.rolling = sha256.New()
	if aligned > 0 {
		direct.Resumed = true
		buffer := make([]byte, 1<<20)
		remaining := aligned
		for remaining > 0 {
			read, err := file.Read(buffer[:minInt(len(buffer), int(remaining))])
			if read > 0 {
				direct.rolling.Write(buffer[:read])
				remaining -= int64(read)
			}
			if err != nil {
				if err == io.EOF {
					file.Close()
					direct.file = nil
					return 0, "destination_unwritable", "A partially received file shrank while resuming."
				}
				file.Close()
				direct.file = nil
				return 0, "destination_unwritable", "Paxclip could not read back a partial file: " + err.Error()
			}
		}
	}
	direct.Received = aligned
	w.totalWritten += aligned
	return aligned, "", ""
}

// WriteChunk writes one chunk at its declared offset. Chunks below the resume point are skipped
// silently, because the acknowledgement that produced them may have been trimmed.
func (w *DirectWriter) WriteChunk(entry StreamEntry, chunkIndex int, data []byte) (reason, message string) {
	direct, ok := w.entries[entry.Index]
	if !ok || direct.file == nil {
		// Only entries declared in a window may receive chunks (ADR §7.2).
		return "chunk_before_declaration", "A file arrived before it was declared."
	}
	expectedOffset := int64(chunkIndex) * int64(w.chunkSize)
	if expectedOffset < direct.Received {
		return "", ""
	}
	if expectedOffset != direct.Received {
		return "chunk_out_of_order", "Chunks arrived out of order."
	}
	if int64(len(data)) != w.chunkLength(direct.Entry, chunkIndex) {
		return "chunk_length_mismatch", "A chunk arrived with the wrong size."
	}
	if _, err := direct.file.WriteAt(data, expectedOffset); err != nil {
		return "destination_unwritable", "Paxclip could not write a received file: " + err.Error()
	}
	direct.rolling.Write(data)
	direct.Received += int64(len(data))
	w.totalWritten += int64(len(data))
	return "", ""
}

// Complete finishes one file: the rolling digest and the declared size are compared before the part
// file is renamed, so a half-written file can never appear under its final name.
func (w *DirectWriter) Complete(entry StreamEntry, expectedSHA256 string, expectedSize, expectedModifiedUnix int64) (reason, message string) {
	direct, ok := w.entries[entry.Index]
	if !ok || direct.file == nil {
		return "entry_not_prepared", "The receiving side lost track of a file."
	}
	actual := hex.EncodeToString(direct.rolling.Sum(nil))
	info, err := direct.file.Stat()
	direct.file.Close()
	direct.file = nil
	direct.rolling = nil
	if err != nil {
		return "destination_unwritable", "Paxclip could not finish a received file: " + err.Error()
	}
	if expectedSize >= 0 && info.Size() != expectedSize {
		return "source_changed", "The file changed size while it was being sent."
	}
	if actual != expectedSHA256 {
		_ = os.Remove(direct.PartPath)
		return "file_digest_mismatch", "A received file did not match the checksum the sender reported."
	}
	if expectedModifiedUnix < 0 {
		return "source_changed", "The file changed while it was being sent."
	}
	if pathExists(direct.FinalPath) {
		direct.FinalPath = UniqueFilePath(direct.FinalPath)
	}
	if err := guardNoSymlinkBelow(w.DestinationRoot, direct.PartPath); err != nil {
		return "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	if err := guardNoSymlinkBelow(w.DestinationRoot, direct.FinalPath); err != nil {
		return "destination_path_invalid", "The destination folder contains a symbolic link Paxclip will not follow."
	}
	if err := os.Rename(direct.PartPath, direct.FinalPath); err != nil {
		return "destination_unwritable", "Paxclip could not finish a received file: " + err.Error()
	}
	direct.Completed = true
	return "", ""
}

// IsCompleted reports whether one entry already landed under its final name.
func (w *DirectWriter) IsCompleted(entryIndex int) bool {
	direct, ok := w.entries[entryIndex]
	return ok && direct.Completed
}

// ReceivedBytes is how many bytes of one entry are on disk.
func (w *DirectWriter) ReceivedBytes(entryIndex int) int64 {
	direct, ok := w.entries[entryIndex]
	if !ok {
		return 0
	}
	return direct.Received
}

// PartsOnDisk lists the part files this session left behind, so the caller can record them for a
// resume or a later cleanup (ADR-006 / ADR-010).
func (w *DirectWriter) PartsOnDisk() []string {
	parts := make([]string, 0, len(w.entries))
	for _, direct := range w.entries {
		if direct.Completed || direct.PartPath == "" {
			continue
		}
		if pathExists(direct.PartPath) {
			parts = append(parts, direct.PartPath)
		}
	}
	return parts
}

// CheckSpace is the free-space guard: called on accept (estimate), every 64 MiB during the transfer
// and once more when MANIFEST_END brings the exact total (ADR-005). An unknown volume passes.
func (w *DirectWriter) CheckSpace(neededBytes int64, force bool) (reason, message string) {
	if neededBytes <= 0 {
		return "", ""
	}
	if !force && w.totalWritten-w.lastDiskCheck < DiskRecheckBytes {
		return "", ""
	}
	w.lastDiskCheck = w.totalWritten
	available, ok := AvailableBytes(w.DestinationRoot)
	if !ok {
		return "", ""
	}
	if available < neededBytes+DiskHeadroomBytes {
		return "no_disk_space", "The destination does not have enough free space. The partial file is kept so it can resume."
	}
	return "", ""
}

// Close releases every open part file, keeping the bytes on disk.
func (w *DirectWriter) Close() {
	for _, direct := range w.entries {
		if direct.file != nil {
			_ = direct.file.Close()
			direct.file = nil
		}
	}
}

// ChunkCount is how many chunks one file of this transfer needs; a zero-byte file still has one.
func (w *DirectWriter) ChunkCount(entry StreamEntry) int {
	if entry.IsDirectory() {
		return 0
	}
	if entry.Size <= 0 {
		return 1
	}
	return int((entry.Size + int64(w.chunkSize) - 1) / int64(w.chunkSize))
}

func (w *DirectWriter) chunkLength(entry StreamEntry, chunkIndex int) int64 {
	if entry.IsDirectory() {
		return 0
	}
	remaining := entry.Size - int64(chunkIndex)*int64(w.chunkSize)
	if remaining <= 0 {
		return 0
	}
	if remaining > int64(w.chunkSize) {
		return int64(w.chunkSize)
	}
	return remaining
}

// UniqueFilePath appends " (2)", " (3)" ... to a file name that is already taken, so a flat layout
// never overwrites what was already in the folder.
func UniqueFilePath(fullPath string) string {
	directory := filepath.Dir(fullPath)
	name := filepath.Base(fullPath)
	extension := filepath.Ext(name)
	stem := strings.TrimSuffix(name, extension)
	for attempt := 2; attempt < 10000; attempt++ {
		candidate := filepath.Join(directory, stem+" ("+itoa(attempt)+")"+extension)
		if !pathExists(candidate) {
			return candidate
		}
	}
	return fullPath
}

// guardNoSymlinkBelow inspects every existing path component from root down to full with Lstat
// and rejects symbolic links so pre-existing links cannot redirect writes outside root.
func guardNoSymlinkBelow(root, full string) error {
	cleanRoot := filepath.Clean(root)
	cleanFull := filepath.Clean(full)
	rel, err := filepath.Rel(cleanRoot, cleanFull)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return os.ErrInvalid
	}
	if rel == "." {
		return nil
	}
	current := cleanRoot
	for _, segment := range strings.Split(rel, string(filepath.Separator)) {
		if segment == "" || segment == "." {
			continue
		}
		current = filepath.Join(current, segment)
		info, err := os.Lstat(current)
		if err != nil {
			if os.IsNotExist(err) {
				break
			}
			return err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return os.ErrInvalid
		}
	}
	return nil
}

// safeJoinInside joins a validated relative path below root and proves the result stays inside it.
func safeJoinInside(root, relative string) (string, error) {
	if reason := ValidateRelativePath(relative, V2Limits()); reason != "" {
		return "", os.ErrInvalid
	}
	cleanRoot := filepath.Clean(root)
	full := filepath.Join(cleanRoot, filepath.FromSlash(relative))
	if full != cleanRoot && !strings.HasPrefix(full, cleanRoot+string(filepath.Separator)) {
		return "", os.ErrInvalid
	}
	return full, nil
}

func minInt(left, right int) int {
	if left < right {
		return left
	}
	return right
}
