package localstore

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/clipdb"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/merge"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/model"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/platform"
)

const (
	ModeLocal         = "local"
	ModeSharedFolder  = "shared_folder"
	CanonicalFileName = "clipvault-history.clipdb"
)

var numberedConflictPattern = regexp.MustCompile(`^\s*[\[(]\d+[\])]\s*$`)

type Store struct {
	mu     sync.Mutex
	Mode   string
	Path   string
	Limits clipdb.Limits
}

type State struct {
	Database model.Database
	Revision string
	Exists   bool
	SaltBlob []byte
}

type candidate struct {
	name string
	path string
	data []byte
}

func New(mode, path string, limits clipdb.Limits) *Store {
	if strings.TrimSpace(mode) == "" {
		mode = ModeLocal
	}
	return &Store{
		Mode:   mode,
		Path:   path,
		Limits: limits,
	}
}

func (s *Store) Read(password string) (State, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.readLocked(password)
}

func (s *Store) Metadata() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	candidates, err := s.readCandidates()
	if err != nil {
		return "", err
	}
	if len(candidates) == 0 {
		return "", nil
	}
	return computeRevision(candidates), nil
}

func (s *Store) Save(database model.Database, password string, saltBlob []byte) (State, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.saveLocked(database, password, saltBlob)
}

func (s *Store) Mutate(password, expectedRevision string, apply func(model.Database) (model.Database, error)) (State, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if apply == nil {
		return State{}, errors.New("mutation callback is required")
	}
	candidates, err := s.readCandidates()
	if err != nil {
		return State{}, err
	}
	var current model.Database
	var saltBlob []byte
	if len(candidates) > 0 {
		current, saltBlob, err = s.decodeCandidates(candidates, password)
		if err != nil {
			return State{}, err
		}
	} else {
		now := time.Now().UnixMilli()
		current = model.Database{Version: 1}
		merge.Normalize(&current, now)
	}
	// Reloaded current disk state ensures concurrent Shared Folder writes or conflict copies
	// are merged rather than clobbered when expectedRevision is stale or blank.
	_ = expectedRevision
	updated, err := apply(current)
	if err != nil {
		return State{}, err
	}
	state, err := s.saveLocked(updated, password, saltBlob)
	if err != nil {
		return State{}, err
	}
	s.cleanupConflictSiblings(candidates)
	return state, nil
}

func (s *Store) readLocked(password string) (State, error) {
	candidates, err := s.readCandidates()
	if err != nil {
		return State{}, err
	}
	if len(candidates) == 0 {
		db := model.Database{Version: 1}
		merge.Normalize(&db, time.Now().UnixMilli())
		return State{Database: db, Revision: "", Exists: false}, nil
	}
	db, saltBlob, err := s.decodeCandidates(candidates, password)
	if err != nil {
		return State{}, err
	}
	if len(candidates) > 1 {
		encoded, err := clipdb.EncodeWithLimits(db, password, saltBlob, s.Limits)
		if err != nil {
			return State{}, err
		}
		if err := s.writeBlob(encoded); err != nil {
			return State{}, err
		}
		s.cleanupConflictSiblings(candidates)
		return State{
			Database: db,
			Revision: hashHex(sha256Hex(encoded)),
			Exists:   true,
			SaltBlob: saltBlob,
		}, nil
	}
	return State{
		Database: db,
		Revision: computeRevision(candidates),
		Exists:   true,
		SaltBlob: saltBlob,
	}, nil
}

func (s *Store) saveLocked(database model.Database, password string, saltBlob []byte) (State, error) {
	now := time.Now().UnixMilli()
	merge.Normalize(&database, now)
	encoded, err := clipdb.EncodeWithLimits(database, password, saltBlob, s.Limits)
	if err != nil {
		return State{}, err
	}
	if err := s.writeBlob(encoded); err != nil {
		return State{}, err
	}
	nextSalt := saltBlob
	if clipdb.IsEncrypted(encoded) {
		nextSalt = encoded
	} else {
		nextSalt = nil
	}
	return State{
		Database: database,
		Revision: hashHex(sha256Hex(encoded)),
		Exists:   true,
		SaltBlob: nextSalt,
	}, nil
}

func (s *Store) readCandidates() ([]candidate, error) {
	if strings.TrimSpace(s.Path) == "" {
		return nil, errors.New("history database path is not configured")
	}
	dir := filepath.Dir(s.Path)
	canonical := filepath.Base(s.Path)
	entries, err := os.ReadDir(dir)
	if err != nil {
		if os.IsNotExist(err) && s.Mode == ModeLocal {
			return nil, nil
		}
		return nil, err
	}
	maxBytes := s.Limits.MaxBlobBytes
	if maxBytes <= 0 {
		maxBytes = clipdb.DefaultMaxBlobBytes
	}
	var out []candidate
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		if !strings.EqualFold(name, canonical) && !IsConflictSibling(name, canonical) {
			continue
		}
		fullPath := filepath.Join(dir, name)
		var data []byte
		var readErr error
		if s.Mode == ModeLocal && strings.EqualFold(name, canonical) {
			data, readErr = platform.ReadPrivateBounded(fullPath, maxBytes)
		} else {
			data, readErr = platform.ReadFileBounded(fullPath, maxBytes)
		}
		if readErr != nil {
			return nil, readErr
		}
		out = append(out, candidate{name: name, path: fullPath, data: data})
	}
	sort.Slice(out, func(i, j int) bool {
		if strings.EqualFold(out[i].name, canonical) != strings.EqualFold(out[j].name, canonical) {
			return strings.EqualFold(out[i].name, canonical)
		}
		return strings.ToLower(out[i].name) < strings.ToLower(out[j].name)
	})
	return out, nil
}

func (s *Store) decodeCandidates(candidates []candidate, password string) (model.Database, []byte, error) {
	now := time.Now().UnixMilli()
	merged := model.Database{Version: 1}
	var saltBlob []byte
	for _, item := range candidates {
		decoded, err := clipdb.Decode(item.data, password, s.Limits)
		if err != nil {
			return model.Database{}, nil, err
		}
		if saltBlob == nil && clipdb.IsEncrypted(item.data) {
			saltBlob = item.data
		}
		merge.Merge(&merged, decoded, now)
	}
	merge.Normalize(&merged, now)
	return merged, saltBlob, nil
}

func (s *Store) writeBlob(data []byte) error {
	if s.Mode == ModeSharedFolder {
		return platform.SaveSharedFile(s.Path, data)
	}
	return platform.SavePrivate(s.Path, data)
}

func (s *Store) cleanupConflictSiblings(candidates []candidate) {
	canonical := filepath.Base(s.Path)
	for _, item := range candidates {
		if !strings.EqualFold(item.name, canonical) {
			_ = os.Remove(item.path)
		}
	}
}

func computeRevision(candidates []candidate) string {
	hashes := make([]string, 0, len(candidates))
	for _, item := range candidates {
		hashes = append(hashes, sha256Hex(item.data))
	}
	sort.Strings(hashes)
	return hashHex(strings.Join(hashes, "|"))
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func hashHex(value string) string {
	return sha256Hex([]byte(value))
}

// IsConflictSibling identifies cloud/NAS conflict copies of the canonical history file
// while leaving unrelated legacy files (e.g. clipman-channel-*.clipdb, clipman-sync-rules.clipdb) untouched.
func IsConflictSibling(candidate, canonical string) bool {
	ext := filepath.Ext(canonical)
	base := strings.TrimSuffix(canonical, ext)
	if !strings.HasSuffix(strings.ToLower(candidate), strings.ToLower(ext)) {
		return false
	}
	candExt := filepath.Ext(candidate)
	candBase := strings.TrimSuffix(candidate, candExt)
	if len(candBase) <= len(base) || !strings.EqualFold(candBase[:len(base)], base) {
		return false
	}
	suffix := strings.ToLower(candBase[len(base):])
	if strings.Contains(suffix, "conflicted copy") ||
		strings.Contains(suffix, "[conflict]") ||
		strings.Contains(suffix, " conflict") ||
		strings.HasPrefix(suffix, "_conf(") ||
		strings.HasPrefix(suffix, " _conf(") {
		return true
	}
	return numberedConflictPattern.MatchString(suffix)
}
