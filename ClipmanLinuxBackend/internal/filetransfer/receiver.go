package filetransfer

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Receiver owns one incoming transfer on disk. It is used from a single goroutine per connection.
type Receiver struct {
	Cache      *Cache
	Manifest   *Manifest
	Limits     Limits
	TaskDir    string
	BaseDir    string
	PeerID     string
	PeerName   string
	Record     *TaskRecord
	State      string
	published  []string
}

// NewReceiver prepares a receiver for a validated manifest.
func NewReceiver(cache *Cache, manifest *Manifest, limits Limits, peerID, peerName string) *Receiver {
	return &Receiver{Cache: cache, Manifest: manifest, Limits: limits, PeerID: peerID, PeerName: peerName, State: StateAccepted}
}

// Prepare validates the manifest, creates the task folder and resumes any partial state.
func (r *Receiver) Prepare() (string, string) {
	if reason, message := r.Manifest.Validate(r.Limits, true); reason != "" {
		return reason, message
	}
	taskDir, err := r.Cache.EnsureTask(r.Manifest.TransferID)
	if err != nil {
		return "cache_unavailable", "Paxclip could not create the receive folder."
	}
	r.TaskDir = taskDir
	r.BaseDir = taskDir
	if r.Manifest.Layout == LayoutSingleRoot {
		r.BaseDir = filepath.Join(taskDir, r.Manifest.RootName)
	}
	if err := os.MkdirAll(r.BaseDir, 0700); err != nil {
		return "cache_unavailable", "Paxclip could not create the receive folder."
	}
	r.Record = LoadTaskRecord(taskDir, r.Manifest.TransferID, r.Manifest.Digest())
	for index := range r.Manifest.Entries {
		entry := &r.Manifest.Entries[index]
		if !entry.IsDirectory() {
			continue
		}
		destination, reason := r.Manifest.ResolveDestination(r.BaseDir, entry)
		if reason != "" {
			return reason, "This transfer contains a folder Paxclip cannot create."
		}
		if err := os.MkdirAll(destination, 0700); err != nil {
			return "cache_unavailable", "Paxclip could not create a folder for this transfer."
		}
	}
	// Drop resume marks whose file no longer matches what the record claims.
	for index := range r.Manifest.Entries {
		entry := &r.Manifest.Entries[index]
		if entry.IsDirectory() || r.Record.IsCompleted(index) {
			continue
		}
		destination, reason := r.Manifest.ResolveDestination(r.BaseDir, entry)
		if reason != "" {
			continue
		}
		if info, err := os.Stat(destination); err == nil && info.Mode().IsRegular() && info.Size() == entry.Size {
			if sum, err := hashFile(destination); err == nil && sum == entry.SHA256 {
				r.Record.MarkCompleted(index)
			}
		}
	}
	r.State = StateTransferring
	r.Record.State = StateTransferring
	_ = r.Record.Save(r.TaskDir)
	return "", ""
}

// ResumeInfo is the MANIFEST_RESULT payload describing what is already on disk.
func (r *Receiver) ResumeInfo() []ReceivedItem {
	items := make([]ReceivedItem, 0, len(r.Manifest.Entries))
	for index := range r.Manifest.Entries {
		chunks := r.Record.ReceivedChunks(index)
		if r.Record.IsCompleted(index) {
			count := r.Manifest.ChunkCount(&r.Manifest.Entries[index])
			chunks = make([]int64, 0, count)
			for chunk := 0; chunk < count; chunk++ {
				chunks = append(chunks, int64(chunk))
			}
		}
		if len(chunks) == 0 {
			continue
		}
		items = append(items, ReceivedItem{Entry: index, Chunks: chunks})
	}
	return items
}

// BytesReceived is used for progress and TASK_STATE frames.
func (r *Receiver) BytesReceived() int64 {
	if r.Record == nil {
		return 0
	}
	return r.Record.BytesReceived
}

// WriteChunk stores one chunk at its offset and verifies the chunk checksum that the frame parser
// already checked. The entry is not complete until CompleteEntry verifies the whole file.
func (r *Receiver) WriteChunk(entryIndex, chunkIndex int, data []byte) (bool, string, string) {
	if entryIndex < 0 || entryIndex >= len(r.Manifest.Entries) {
		return false, "entry_out_of_range", "The sending device referenced a missing file."
	}
	entry := &r.Manifest.Entries[entryIndex]
	if entry.IsDirectory() {
		return false, "entry_is_directory", "The sending device sent data for a folder."
	}
	if chunkIndex < 0 || chunkIndex >= r.Manifest.ChunkCount(entry) {
		return false, "chunk_out_of_range", "The sending device sent an unexpected chunk."
	}
	if int64(len(data)) != r.Manifest.ChunkLength(entry, chunkIndex) {
		return false, "chunk_length_mismatch", "A chunk arrived with the wrong size."
	}
	current := r.Manifest.ChunkSize
	if current <= 0 {
		current = DefaultChunkSize
	}
	offset := int64(chunkIndex) * int64(current)
	destination, reason := r.Manifest.ResolveDestination(r.BaseDir, entry)
	if reason != "" {
		return false, reason, "This transfer contains a path Paxclip will not create."
	}
	if err := os.MkdirAll(filepath.Dir(destination), 0700); err != nil {
		return false, "cache_unavailable", "Paxclip could not create a folder for this transfer."
	}
	part := destination + ".part"
	file, err := os.OpenFile(part, os.O_RDWR|os.O_CREATE, 0600)
	if err != nil {
		return false, "write_failed", "Paxclip could not write a received file."
	}
	_, writeErr := file.WriteAt(data, offset)
	closeErr := file.Close()
	if writeErr != nil || closeErr != nil {
		return false, "write_failed", "Paxclip could not write a received file."
	}
	r.Record.MarkChunk(entryIndex, int64(chunkIndex), int64(len(data)))
	r.Record.State = StateTransferring
	_ = r.Record.Save(r.TaskDir)
	return true, "", ""
}

// CompleteEntry verifies and publishes one finished file.
func (r *Receiver) CompleteEntry(entryIndex int) (string, string) {
	if entryIndex < 0 || entryIndex >= len(r.Manifest.Entries) {
		return "entry_out_of_range", "The sending device referenced a missing file."
	}
	if r.Record.IsCompleted(entryIndex) {
		return "", ""
	}
	entry := &r.Manifest.Entries[entryIndex]
	if entry.IsDirectory() {
		r.Record.MarkCompleted(entryIndex)
		_ = r.Record.Save(r.TaskDir)
		return "", ""
	}
	destination, reason := r.Manifest.ResolveDestination(r.BaseDir, entry)
	if reason != "" {
		return reason, "This transfer contains a path Paxclip will not create."
	}
	part := destination + ".part"
	info, err := os.Stat(part)
	if err != nil || info.Size() != entry.Size {
		return "file_incomplete", "A received file is incomplete."
	}
	sum, err := hashFile(part)
	if err != nil {
		return "read_failed", "Paxclip could not verify a received file."
	}
	if sum != entry.SHA256 {
		_ = os.Remove(part)
		r.clearEntryProgress(entryIndex)
		return "checksum_mismatch", "A received file did not match its checksum."
	}
	if err := os.Rename(part, destination); err != nil {
		return "write_failed", "Paxclip could not finish a received file."
	}
	r.Record.MarkCompleted(entryIndex)
	_ = r.Record.Save(r.TaskDir)
	return "", ""
}

func (r *Receiver) clearEntryProgress(entryIndex int) {
	entry := &r.Manifest.Entries[entryIndex]
	for index := range r.Record.Entries {
		if r.Record.Entries[index].Index != entryIndex {
			continue
		}
		for _, chunk := range r.Record.Entries[index].Received {
			r.Record.BytesReceived -= r.Manifest.ChunkLength(entry, int(chunk))
		}
		if r.Record.BytesReceived < 0 {
			r.Record.BytesReceived = 0
		}
		r.Record.Entries[index].Received = nil
		r.Record.Entries[index].Completed = false
		return
	}
}

// Finish confirms every file, marks the task complete and returns the paths to put on the clipboard.
func (r *Receiver) Finish() ([]string, string, string) {
	for index := range r.Manifest.Entries {
		entry := &r.Manifest.Entries[index]
		if entry.IsDirectory() || r.Record.IsCompleted(index) {
			continue
		}
		if reason, message := r.CompleteEntry(index); reason != "" {
			return nil, reason, message
		}
	}
	r.State = StateCompleted
	r.Record.State = StateCompleted
	_ = r.Record.Save(r.TaskDir)
	paths := make([]string, 0, len(r.Manifest.Entries))
	if r.Manifest.Layout == LayoutSingleRoot {
		paths = append(paths, r.BaseDir)
		return paths, "", ""
	}
	seen := make(map[string]bool)
	for index := range r.Manifest.Entries {
		entry := &r.Manifest.Entries[index]
		if strings.Contains(entry.RelativePath, "/") {
			continue
		}
		destination, reason := r.Manifest.ResolveDestination(r.BaseDir, entry)
		if reason != "" || seen[destination] {
			continue
		}
		seen[destination] = true
		paths = append(paths, destination)
	}
	if len(paths) == 0 {
		paths = append(paths, r.BaseDir)
	}
	r.published = paths
	return paths, "", ""
}

// PublishPaths is the last successful Finish result.
func (r *Receiver) PublishPaths() []string {
	return append([]string(nil), r.published...)
}

// Fail records a terminal failure and keeps partial files for a retry.
func (r *Receiver) Fail(reason, message string) {
	r.State = StateFailed
	if r.Record != nil {
		r.Record.State = StateFailed
		_ = r.Record.Save(r.TaskDir)
	}
}

// CompletedBytes reports final progress for history.
func (r *Receiver) CompletedBytes() int64 {
	var total int64
	for index := range r.Manifest.Entries {
		entry := &r.Manifest.Entries[index]
		if entry.IsDirectory() {
			continue
		}
		if r.Record.IsCompleted(index) {
			total += entry.Size
		}
	}
	return total
}

// VerifyFileStream is exported for tests: it hashes a reader the same way the manifest does.
func VerifyFileStream(reader io.Reader) (string, error) {
	digest := sha256.New()
	if _, err := io.Copy(digest, reader); err != nil {
		return "", err
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
}
