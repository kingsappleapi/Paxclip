package filetransfer

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
)

// PendingPartRecord is one interrupted direct send: where it was landing and which part files it
// left behind. It lets the same folder resume and lets a retention sweep clean the others.
type PendingPartRecord struct {
	TransferID    string   `json:"transfer_id"`
	RootPath      string   `json:"root_path"`
	Parts         []string `json:"parts"`
	CreatedUnixMs int64    `json:"created_unix_ms"`
}

// IsExpired reports whether the record is older than the retention window.
func (r PendingPartRecord) IsExpired(retentionMilliseconds, nowUnixMs int64) bool {
	return retentionMilliseconds > 0 && nowUnixMs-r.CreatedUnixMs >= retentionMilliseconds
}

// PendingPartsStore is the on-disk ledger of half-received files ("file-transfer-pending.json").
type PendingPartsStore struct {
	mu                    sync.Mutex
	filePath              string
	records               []PendingPartRecord
	RetentionMilliseconds int64
}

// NewPendingPartsStore creates a store for one data directory.
func NewPendingPartsStore(directory string) *PendingPartsStore {
	return &PendingPartsStore{filePath: filepath.Join(directory, "file-transfer-pending.json")}
}

// FilePath is where the ledger lives.
func (s *PendingPartsStore) FilePath() string { return s.filePath }

// Load reads the ledger, tolerating a damaged or missing file.
func (s *PendingPartsStore) Load() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.records = nil
	data, err := os.ReadFile(s.filePath)
	if err != nil {
		return
	}
	var root struct {
		Pending []PendingPartRecord `json:"pending"`
	}
	if err := json.Unmarshal(data, &root); err != nil {
		return
	}
	for _, record := range root.Pending {
		if record.TransferID == "" || len(record.Parts) == 0 {
			continue
		}
		s.records = append(s.records, record)
	}
}

// Records returns a copy of every record.
func (s *PendingPartsStore) Records() []PendingPartRecord {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]PendingPartRecord, len(s.records))
	copy(out, s.records)
	return out
}

// Find returns the unfinished attempt of one transfer inside the retention window.
func (s *PendingPartsStore) Find(transferID string, nowUnixMs int64) *PendingPartRecord {
	if transferID == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, record := range s.records {
		if record.TransferID != transferID {
			continue
		}
		if record.IsExpired(s.RetentionMilliseconds, nowUnixMs) {
			return nil
		}
		copy := record
		copy.Parts = append([]string(nil), record.Parts...)
		return &copy
	}
	return nil
}

// Add records the parts left by one interrupted transfer, replacing an older record of the same id.
func (s *PendingPartsStore) Add(transferID, rootPath string, parts []string, createdAtUnixMs int64) {
	unique := map[string]bool{}
	list := make([]string, 0, len(parts))
	for _, part := range parts {
		trimmed := strings.TrimSpace(part)
		if trimmed == "" || unique[strings.ToLower(trimmed)] {
			continue
		}
		unique[strings.ToLower(trimmed)] = true
		list = append(list, trimmed)
	}
	if len(list) == 0 {
		return
	}
	s.mu.Lock()
	kept := s.records[:0]
	for _, record := range s.records {
		if record.TransferID != transferID {
			kept = append(kept, record)
		}
	}
	s.records = append(kept, PendingPartRecord{
		TransferID:    transferID,
		RootPath:      rootPath,
		Parts:         list,
		CreatedUnixMs: createdAtUnixMs,
	})
	s.saveLocked()
	s.mu.Unlock()
}

// Remove forgets one transfer and deletes its parts.
func (s *PendingPartsStore) Remove(transferID string) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	removed := 0
	kept := s.records[:0]
	for _, record := range s.records {
		if record.TransferID != transferID {
			kept = append(kept, record)
			continue
		}
		for _, part := range record.Parts {
			if err := os.Remove(part); err == nil {
				removed++
			}
		}
	}
	s.records = kept
	s.saveLocked()
	return removed
}

// RemoveAll deletes every recorded part.
func (s *PendingPartsStore) RemoveAll() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	removed := 0
	for _, record := range s.records {
		for _, part := range record.Parts {
			if err := os.Remove(part); err == nil {
				removed++
			}
		}
	}
	s.records = nil
	s.saveLocked()
	return removed
}

// Sweep deletes the parts of every record older than the retention window.
func (s *PendingPartsStore) Sweep(retentionMilliseconds, nowUnixMs int64) int {
	if retentionMilliseconds <= 0 {
		return 0
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	removed := 0
	kept := s.records[:0]
	for _, record := range s.records {
		if !record.IsExpired(retentionMilliseconds, nowUnixMs) {
			kept = append(kept, record)
			continue
		}
		for _, part := range record.Parts {
			if err := os.Remove(part); err == nil {
				removed++
			}
		}
	}
	s.records = kept
	s.saveLocked()
	return removed
}

func (s *PendingPartsStore) saveLocked() {
	sort.SliceStable(s.records, func(i, j int) bool { return s.records[i].CreatedUnixMs < s.records[j].CreatedUnixMs })
	data, err := json.MarshalIndent(map[string]any{"version": 1, "pending": s.records}, "", "  ")
	if err != nil {
		return
	}
	if err := os.MkdirAll(filepath.Dir(s.filePath), 0700); err != nil {
		return
	}
	temp := s.filePath + ".tmp"
	if err := os.WriteFile(temp, data, 0600); err != nil {
		return
	}
	_ = os.Rename(temp, s.filePath)
}
