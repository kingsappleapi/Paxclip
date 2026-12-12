package filetransfer

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// Cache owns received files until the person clears or replaces them. The desktop client uses the
// same idea: a task folder per transfer, pruned by age once the quota is reached.
type Cache struct {
	root       string
	tasksDir   string
	maxBytes   int64
	retention  time.Duration
}

// NewCache prepares the cache directories.
func NewCache(root string) (*Cache, error) {
	absolute, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	cache := &Cache{root: absolute, tasksDir: filepath.Join(absolute, "tasks"), maxBytes: 2 * 1024 * 1024 * 1024, retention: 24 * time.Hour}
	if err := os.MkdirAll(cache.tasksDir, 0700); err != nil {
		return nil, err
	}
	return cache, nil
}

// Root is the configured cache folder.
func (c *Cache) Root() string {
	return c.root
}

// Configure applies retention and quota settings.
func (c *Cache) Configure(maxBytes int64, retention time.Duration) {
	if maxBytes > 0 {
		c.maxBytes = maxBytes
	}
	if retention > 0 {
		c.retention = retention
	}
}

// TaskDir is where one transfer's partial files live.
func (c *Cache) TaskDir(transferID string) string {
	return filepath.Join(c.tasksDir, sanitizeTransferID(transferID))
}

// EnsureTask creates the task folder and returns it.
func (c *Cache) EnsureTask(transferID string) (string, error) {
	directory := c.TaskDir(transferID)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return "", err
	}
	return directory, nil
}

// RemoveTask deletes one transfer's folder.
func (c *Cache) RemoveTask(transferID string) error {
	if sanitizeTransferID(transferID) == "" {
		return errors.New("invalid transfer id")
	}
	return os.RemoveAll(c.TaskDir(transferID))
}

// TaskUsage reports how many bytes and folders the cache holds.
func (c *Cache) TaskUsage() (int64, int) {
	entries, err := os.ReadDir(c.tasksDir)
	if err != nil {
		return 0, 0
	}
	var bytes int64
	count := 0
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		count++
		bytes += directorySize(filepath.Join(c.tasksDir, entry.Name()))
	}
	return bytes, count
}

// Prune deletes the oldest unreferenced task folders until the quota and age limits hold.
func (c *Cache) Prune(protected map[string]bool) {
	entries, err := os.ReadDir(c.tasksDir)
	if err != nil {
		return
	}
	type candidate struct {
		name    string
		path    string
		size    int64
		modTime time.Time
	}
	candidates := make([]candidate, 0, len(entries))
	var total int64
	for _, entry := range entries {
		if !entry.IsDir() || protected[entry.Name()] {
			continue
		}
		path := filepath.Join(c.tasksDir, entry.Name())
		info, err := entry.Info()
		if err != nil {
			continue
		}
		size := directorySize(path)
		total += size
		candidates = append(candidates, candidate{name: entry.Name(), path: path, size: size, modTime: info.ModTime()})
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].modTime.Before(candidates[j].modTime) })
	deadline := time.Now().Add(-c.retention)
	for _, item := range candidates {
		if total <= c.maxBytes && item.modTime.After(deadline) {
			continue
		}
		if err := os.RemoveAll(item.path); err == nil {
			total -= item.size
		}
	}
}

// Clear removes every task folder that is not currently receiving.
func (c *Cache) Clear(protected map[string]bool) error {
	entries, err := os.ReadDir(c.tasksDir)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if !entry.IsDir() || protected[entry.Name()] {
			continue
		}
		if err := os.RemoveAll(filepath.Join(c.tasksDir, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

func directorySize(path string) int64 {
	var total int64
	_ = filepath.Walk(path, func(_ string, info os.FileInfo, err error) error {
		if err == nil && info != nil && info.Mode().IsRegular() {
			total += info.Size()
		}
		return nil
	})
	return total
}

func sanitizeTransferID(value string) string {
	var builder strings.Builder
	for _, character := range value {
		switch {
		case character >= 'a' && character <= 'z', character >= 'A' && character <= 'Z',
			character >= '0' && character <= '9', character == '-', character == '_':
			builder.WriteRune(character)
		}
		if builder.Len() >= 64 {
			break
		}
	}
	return builder.String()
}

// TaskEntry is the resume state of one manifest entry.
type TaskEntry struct {
	Index     int     `json:"index"`
	Received  []int64 `json:"received"`
	Completed bool    `json:"completed"`
}

// TaskRecord stores what already arrived so an interrupted transfer can resume.
type TaskRecord struct {
	Version        int         `json:"version"`
	TransferID     string      `json:"transfer_id"`
	ManifestDigest string      `json:"manifest_digest"`
	State          string      `json:"state"`
	BytesReceived  int64       `json:"bytes_received"`
	Entries        []TaskEntry `json:"entries"`
}

func taskPath(taskDir string) string {
	return filepath.Join(taskDir, "task.json")
}

// LoadTaskRecord returns the stored record, or a fresh one when the manifest changed.
func LoadTaskRecord(taskDir, transferID, digest string) *TaskRecord {
	record := &TaskRecord{Version: 1, TransferID: transferID, ManifestDigest: digest, State: StateAccepted}
	data, err := os.ReadFile(taskPath(taskDir))
	if err != nil {
		return record
	}
	var stored TaskRecord
	if json.Unmarshal(data, &stored) != nil || stored.ManifestDigest != digest {
		return record
	}
	stored.TransferID = transferID
	return &stored
}

// Save writes the record atomically.
func (r *TaskRecord) Save(taskDir string) error {
	data, err := json.Marshal(r)
	if err != nil {
		return err
	}
	temp := taskPath(taskDir) + ".tmp"
	if err := os.WriteFile(temp, data, 0600); err != nil {
		return err
	}
	return os.Rename(temp, taskPath(taskDir))
}

// MarkChunk records one acknowledged chunk.
func (r *TaskRecord) MarkChunk(entry int, chunk int64, bytes int64) {
	for index := range r.Entries {
		if r.Entries[index].Index != entry {
			continue
		}
		for _, existing := range r.Entries[index].Received {
			if existing == chunk {
				return
			}
		}
		r.Entries[index].Received = append(r.Entries[index].Received, chunk)
		r.BytesReceived += bytes
		return
	}
	r.Entries = append(r.Entries, TaskEntry{Index: entry, Received: []int64{chunk}})
	r.BytesReceived += bytes
}

// MarkCompleted records a finished file.
func (r *TaskRecord) MarkCompleted(entry int) {
	for index := range r.Entries {
		if r.Entries[index].Index == entry {
			r.Entries[index].Completed = true
			return
		}
	}
	r.Entries = append(r.Entries, TaskEntry{Index: entry, Completed: true})
}

// ReceivedChunks returns the chunks already present for one entry.
func (r *TaskRecord) ReceivedChunks(entry int) []int64 {
	for index := range r.Entries {
		if r.Entries[index].Index == entry {
			return append([]int64(nil), r.Entries[index].Received...)
		}
	}
	return nil
}

// IsCompleted reports whether one entry finished.
func (r *TaskRecord) IsCompleted(entry int) bool {
	for index := range r.Entries {
		if r.Entries[index].Index == entry {
			return r.Entries[index].Completed
		}
	}
	return false
}
