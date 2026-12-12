package filetransfer

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"
)

// HistoryEntry is one finished or failed transfer, kept locally for the activity window.
type HistoryEntry struct {
	ID             string   `json:"id"`
	Direction      string   `json:"direction"`
	DeviceID       string   `json:"device_id"`
	DeviceName     string   `json:"device_name"`
	Summary        string   `json:"summary"`
	Payload        string   `json:"payload"`
	State          string   `json:"state"`
	Reason         string   `json:"reason,omitempty"`
	Message        string   `json:"message,omitempty"`
	Paths          []string `json:"paths,omitempty"`
	Bytes          int64    `json:"bytes"`
	Entries        int      `json:"entries"`
	StartedUnixMs  int64    `json:"started_unix_ms"`
	FinishedUnixMs int64    `json:"finished_unix_ms"`
	ClipboardReady bool     `json:"clipboard_ready"`
}

// HistoryStore keeps the most recent entries on disk.
type HistoryStore struct {
	path    string
	entries []HistoryEntry
	maximum int
}

// LoadHistory reads the history file, tolerating a damaged or missing one.
func LoadHistory(directory string) *HistoryStore {
	store := &HistoryStore{path: filepath.Join(directory, "transfer-history.json"), maximum: 200}
	data, err := os.ReadFile(store.path)
	if err != nil {
		return store
	}
	var root struct {
		Version int            `json:"version"`
		Entries []HistoryEntry `json:"entries"`
	}
	if json.Unmarshal(data, &root) == nil {
		store.entries = root.Entries
	}
	return store
}

// Add inserts an entry at the front and trims the list.
func (s *HistoryStore) Add(entry HistoryEntry) {
	if entry.ID == "" {
		entry.ID = NewTransferID()
	}
	if entry.FinishedUnixMs == 0 {
		entry.FinishedUnixMs = NowUnixMs()
	}
	s.entries = append([]HistoryEntry{entry}, s.entries...)
	if len(s.entries) > s.maximum {
		s.entries = s.entries[:s.maximum]
	}
	_ = s.save()
}

// List returns a copy of every entry.
func (s *HistoryStore) List() []HistoryEntry {
	return append([]HistoryEntry(nil), s.entries...)
}

// Clear forgets every entry but leaves received files alone.
func (s *HistoryStore) Clear() {
	s.entries = nil
	_ = s.save()
}

// MarkClipboardReady records that the received items reached the clipboard.
func (s *HistoryStore) MarkClipboardReady(id string) {
	for index := range s.entries {
		if s.entries[index].ID == id {
			s.entries[index].ClipboardReady = true
			s.entries[index].State = StateClipboardReady
			_ = s.save()
			return
		}
	}
}

func (s *HistoryStore) save() error {
	data, err := json.Marshal(map[string]any{"version": 1, "entries": s.entries})
	if err != nil {
		return err
	}
	directory := filepath.Dir(s.path)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return err
	}
	temp := s.path + ".tmp"
	if err := os.WriteFile(temp, data, 0600); err != nil {
		return err
	}
	return os.Rename(temp, s.path)
}

// HistoryPath is used by the settings window.
func (s *HistoryStore) HistoryPath() string {
	return s.path
}

// nowStamp is a small helper for summaries printed by the UI.
func nowStamp() int64 {
	return time.Now().UnixNano() / int64(time.Millisecond)
}
