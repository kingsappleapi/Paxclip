package filetransfer

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// streamRow is one entry plus the absolute source path it came from. The source travels with the row
// so a spilled table never needs a parallel index (the desktop client made the same choice).
type streamRow struct {
	Entry  StreamEntry `json:"entry"`
	Source string      `json:"source,omitempty"`
}

// StreamStore holds the rows of one quote. Small selections stay in memory; the first row past the
// threshold moves the table to a temp directory and every later row is appended there, so a quote of
// a huge folder costs one window of memory at a time (ADR-003).
type StreamStore struct {
	threshold   int
	root        string
	rows        []streamRow
	dir         string
	file        *os.File
	writer      *bufio.Writer
	spilledRows int
	closed      bool
}

// DefaultSpillThreshold is well below the 200,000 ceiling, so a big folder spills early.
const DefaultSpillThreshold = 4096

// NewStreamStore creates an empty table. threshold <= 0 uses DefaultSpillThreshold; root == ""
// uses the system temp directory.
func NewStreamStore(root string, threshold int) *StreamStore {
	if threshold <= 0 {
		threshold = DefaultSpillThreshold
	}
	return &StreamStore{threshold: threshold, root: root}
}

// Count is how many rows were added.
func (s *StreamStore) Count() int {
	if s.dir != "" {
		// The spilled file is the table; the counter is kept next to the writer so callers never
		// pay for a scan.
		return s.spilledRows
	}
	return len(s.rows)
}

var errStoreClosed = errors.New("entry table is closed")

// Spilled reports whether the rows left memory.
func (s *StreamStore) Spilled() bool { return s.dir != "" }

// SpillDirectory is where the rows went, or "" while they are still in memory.
func (s *StreamStore) SpillDirectory() string { return s.dir }

// Add appends one row; the entry's index is its position.
func (s *StreamStore) Add(entry StreamEntry, source string) error {
	if s.closed {
		return errStoreClosed
	}
	if s.dir == "" && len(s.rows)+1 > s.threshold {
		if err := s.spill(); err != nil {
			return err
		}
	}
	if s.dir != "" {
		line, err := json.Marshal(streamRow{Entry: entry, Source: source})
		if err != nil {
			return err
		}
		if _, err := s.writer.Write(line); err != nil {
			return err
		}
		if err := s.writer.WriteByte('\n'); err != nil {
			return err
		}
		s.spilledRows++
		return nil
	}
	s.rows = append(s.rows, streamRow{Entry: entry, Source: source})
	return nil
}

// spill copies the in-memory rows to a temp file and drops them.
func (s *StreamStore) spill() error {
	root := s.root
	if root == "" {
		root = os.TempDir()
	}
	dir, err := os.MkdirTemp(root, "paxclip-sender-")
	if err != nil {
		return err
	}
	file, err := os.OpenFile(filepath.Join(dir, "rows.jsonl"), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		_ = os.RemoveAll(dir)
		return err
	}
	writer := bufio.NewWriterSize(file, 64*1024)
	for _, row := range s.rows {
		line, err := json.Marshal(row)
		if err != nil {
			_ = file.Close()
			_ = os.RemoveAll(dir)
			return err
		}
		if _, err := writer.Write(line); err != nil {
			_ = file.Close()
			_ = os.RemoveAll(dir)
			return err
		}
		if err := writer.WriteByte('\n'); err != nil {
			_ = file.Close()
			_ = os.RemoveAll(dir)
			return err
		}
	}
	s.dir = dir
	s.file = file
	s.writer = writer
	s.spilledRows = len(s.rows)
	s.rows = nil
	return nil
}

// ForEach walks the rows in table order without materialising them.
func (s *StreamStore) ForEach(action func(streamRow) error) error {
	if s.dir == "" {
		for _, row := range s.rows {
			if err := action(row); err != nil {
				return err
			}
		}
		return nil
	}
	if err := s.flush(); err != nil {
		return err
	}
	file, err := os.Open(filepath.Join(s.dir, "rows.jsonl"))
	if err != nil {
		return err
	}
	defer file.Close()
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := scanner.Bytes()
		if len(line) == 0 {
			continue
		}
		var row streamRow
		if err := json.Unmarshal(line, &row); err != nil {
			return err
		}
		if err := action(row); err != nil {
			return err
		}
	}
	return scanner.Err()
}

func (s *StreamStore) flush() error {
	if s.writer == nil {
		return nil
	}
	if err := s.writer.Flush(); err != nil {
		return err
	}
	return s.file.Sync()
}

// Close removes the spill directory and releases the file handle.
func (s *StreamStore) Close() error {
	if s.closed {
		return nil
	}
	s.closed = true
	var firstErr error
	if s.writer != nil {
		if err := s.writer.Flush(); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	if s.file != nil {
		if err := s.file.Close(); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	if s.dir != "" {
		if err := os.RemoveAll(s.dir); err != nil && firstErr == nil {
			firstErr = err
		}
	}
	s.rows = nil
	return firstErr
}

// StreamWindowReader produces the windows of a table one at a time.
type StreamWindowReader struct {
	store        *StreamStore
	memoryIndex  int
	file         *os.File
	scanner      *bufio.Scanner
	pending      *streamRow
	hasPending   bool
	windowNumber int
	finished     bool
}

// windows opens a reader over this table; Close it when done.
func (s *StreamStore) windows() (*StreamWindowReader, error) {
	reader := &StreamWindowReader{store: s}
	if s.dir != "" {
		if err := s.flush(); err != nil {
			return nil, err
		}
		file, err := os.Open(filepath.Join(s.dir, "rows.jsonl"))
		if err != nil {
			return nil, err
		}
		scanner := bufio.NewScanner(file)
		scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
		reader.file = file
		reader.scanner = scanner
	}
	return reader, nil
}

// Close releases the reader's file handle.
func (r *StreamWindowReader) Close() {
	if r.file != nil {
		_ = r.file.Close()
		r.file = nil
	}
}

func (r *StreamWindowReader) nextRow() (streamRow, bool, error) {
	if r.hasPending {
		row := *r.pending
		r.pending = nil
		r.hasPending = false
		return row, true, nil
	}
	if r.store.dir == "" {
		if r.memoryIndex >= len(r.store.rows) {
			return streamRow{}, false, nil
		}
		row := r.store.rows[r.memoryIndex]
		r.memoryIndex++
		return row, true, nil
	}
	for r.scanner.Scan() {
		line := r.scanner.Bytes()
		if len(line) == 0 {
			continue
		}
		var row streamRow
		if err := json.Unmarshal(line, &row); err != nil {
			return streamRow{}, false, err
		}
		return row, true, nil
	}
	return streamRow{}, false, r.scanner.Err()
}

// Next fills the next window. It returns false when the table is exhausted.
func (r *StreamWindowReader) Next() (*ManifestWindow, []string, error) {
	if r.finished {
		return nil, nil, nil
	}
	window := &ManifestWindow{Window: r.windowNumber}
	sources := []string{}
	entryBytes := 0
	for {
		row, ok, err := r.nextRow()
		if err != nil {
			return nil, nil, err
		}
		if !ok {
			r.finished = true
			break
		}
		encoded, err := json.Marshal(row.Entry)
		if err != nil {
			return nil, nil, err
		}
		size := len(encoded)
		projected := windowWrapperBytes(window.Window, len(window.Entries)+1) + entryBytes + size
		if len(window.Entries) > 0 &&
			(len(window.Entries)+1 > ManifestWindowMaximumEntries || projected > windowByteBudget()) {
			r.pending = &row
			r.hasPending = true
			break
		}
		window.Entries = append(window.Entries, row.Entry)
		sources = append(sources, row.Source)
		entryBytes += size
	}
	if len(window.Entries) == 0 {
		return nil, nil, nil
	}
	r.windowNumber++
	return window, sources, nil
}

// windowByteBudget keeps the finished window comfortably inside the 1 MiB control-frame ceiling.
func windowByteBudget() int {
	return ManifestWindowMaximumBytes - 4096
}

// windowWrapperBytes is the exact size of everything around the entries in a window's JSON text.
func windowWrapperBytes(windowNumber, entryCount int) int {
	digits := 1
	for value := windowNumber; value >= 10; value /= 10 {
		digits++
	}
	spread := 0
	if entryCount > 1 {
		spread = entryCount - 1
	}
	return 10 + digits + 12 + spread + 2
}

// StreamPlan is a quote: the offer, the stat snapshot behind it and the source paths. The rows may
// live in memory or on disk; nothing outside this file has to care which.
type StreamPlan struct {
	Offer      *Offer
	store      *StreamStore
	files      int
	bytes      int64
	bytesKnown bool
}

// NewStreamPlan creates an empty plan. spillRoot and spillThreshold exist for tests.
func NewStreamPlan(spillRoot string, spillThreshold int) *StreamPlan {
	return &StreamPlan{store: NewStreamStore(spillRoot, spillThreshold), bytesKnown: true}
}

// Count is how many rows the plan holds.
func (p *StreamPlan) Count() int { return p.store.Count() }

// FileCount is how many rows are files.
func (p *StreamPlan) FileCount() int { return p.files }

// DirectoryCount is how many rows are folders.
func (p *StreamPlan) DirectoryCount() int { return p.store.Count() - p.files }

// TotalBytes is the sum of the stat snapshot.
func (p *StreamPlan) TotalBytes() int64 { return p.bytes }

// Spilled reports whether the rows left memory.
func (p *StreamPlan) Spilled() bool { return p.store.Spilled() }

// Close releases the rows and removes any spill directory.
func (p *StreamPlan) Close() error { return p.store.Close() }

// Add appends one row; the entry's index is its position.
func (p *StreamPlan) Add(entry StreamEntry, source string) error {
	entry.Index = p.store.Count()
	if err := p.store.Add(entry, source); err != nil {
		return err
	}
	if !entry.IsDirectory() {
		p.files++
		p.bytes += entry.Size
	}
	return nil
}

// Windows opens a reader over the table.
func (p *StreamPlan) Windows() (*StreamWindowReader, error) { return p.store.windows() }

// BuildEnd assembles MANIFEST_END after all windows went out.
func (p *StreamPlan) BuildEnd(windows int) (ManifestEnd, error) {
	var entries []StreamEntry
	err := p.store.ForEach(func(row streamRow) error {
		entries = append(entries, row.Entry)
		return nil
	})
	if err != nil {
		return ManifestEnd{}, err
	}
	return ManifestEnd{
		TotalFiles:       p.files,
		TotalDirectories: p.store.Count() - p.files,
		TotalBytes:       p.bytes,
		Windows:          windows,
		ManifestDigest:   ManifestDigestV2(entries),
	}, nil
}

// PlanDirectSend walks a selection with stat only: nothing is read and nothing is hashed, because a
// quote has to be seconds away even for a huge folder (ADR-003). The same snapshot is used for the
// transfer, and every file is re-checked for size and modification time as it is sent.
func PlanDirectSend(paths []string, limits Limits, chunkSize int, nowUnixMs int64) (*StreamPlan, string, string) {
	return PlanDirectSendWithSpill(paths, limits, chunkSize, nowUnixMs, "", DefaultSpillThreshold)
}

// PlanDirectSendWithSpill is PlanDirectSend with the spill knobs exposed for tests.
func PlanDirectSendWithSpill(paths []string, limits Limits, chunkSize int, nowUnixMs int64, spillRoot string, spillThreshold int) (*StreamPlan, string, string) {
	if limits.MaximumEntries <= 0 {
		limits = V2Limits()
	}
	if chunkSize <= 0 {
		chunkSize = DefaultChunkSize
	}

	cleaned := make([]string, 0, len(paths))
	seen := map[string]bool{}
	for _, raw := range paths {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" {
			continue
		}
		absolute, err := filepath.Abs(trimmed)
		if err != nil {
			continue
		}
		key := strings.ToLower(absolute)
		if seen[key] {
			continue
		}
		info, err := os.Lstat(absolute)
		if err != nil {
			continue
		}
		if info.Mode()&os.ModeSymlink != 0 {
			continue
		}
		if !info.Mode().IsRegular() && !info.IsDir() {
			continue
		}
		seen[key] = true
		cleaned = append(cleaned, absolute)
	}
	if len(cleaned) == 0 {
		return nil, "no_selection", "There was nothing to send."
	}

	singleRoot := len(cleaned) == 1 && isDirectory(cleaned[0])
	plan := NewStreamPlan(spillRoot, spillThreshold)
	fail := func(reason, message string) (*StreamPlan, string, string) {
		_ = plan.Close()
		return nil, reason, message
	}

	for _, full := range cleaned {
		name := filepath.Base(full)
		if name == "" || name == string(filepath.Separator) {
			name = full
		}
		if isDirectory(full) {
			if reason, message := plan.appendDirectory(name, full, limits); reason != "" {
				return fail(reason, message)
			}
			if reason, message := plan.walk(name, full, limits); reason != "" {
				return fail(reason, message)
			}
			continue
		}
		if reason, message := plan.appendFile(name, full, limits); reason != "" {
			return fail(reason, message)
		}
	}

	if plan.Count() == 0 {
		return fail("no_selection", "There was nothing to send.")
	}

	offer := &Offer{
		TransferID:    NewTransferID(),
		Operation:     OperationCopy,
		Payload:       PayloadFiles,
		Layout:        LayoutFlat,
		RootName:      filepath.Base(cleaned[0]),
		ChunkSize:     chunkSize,
		CreatedUnixMs: nowUnixMs,
		ExpiresUnixMs: nowUnixMs + OfferTTLMilliseconds,
	}
	if singleRoot {
		offer.Layout = LayoutSingleRoot
	}
	for _, full := range cleaned {
		name := filepath.Base(full)
		if singleRoot {
			name = filepath.Base(cleaned[0])
		}
		if name == "" {
			name = full
		}
		offer.TopLevel = append(offer.TopLevel, name)
	}
	estimate := int64(plan.Count())
	offer.EntriesEstimate = &estimate
	if plan.bytesKnown {
		bytes := plan.TotalBytes()
		offer.BytesEstimate = &bytes
	}
	plan.Offer = offer
	return plan, "", ""
}

func (p *StreamPlan) walk(relative, directory string, limits Limits) (string, string) {
	children, err := os.ReadDir(directory)
	if err != nil {
		// A subtree Paxclip cannot read also cannot be sized, so the quote says "unknown".
		p.bytesKnown = false
		return "", ""
	}
	names := make([]string, 0, len(children))
	for _, child := range children {
		names = append(names, child.Name())
	}
	sort.Strings(names)
	directories := make([]string, 0, len(names))
	files := make([]string, 0, len(names))
	for _, name := range names {
		full := filepath.Join(directory, name)
		info, err := os.Lstat(full)
		if err != nil {
			continue
		}
		if info.Mode()&os.ModeSymlink != 0 {
			// Links are skipped rather than followed, so a selection can never escape itself.
			continue
		}
		if info.IsDir() {
			directories = append(directories, name)
		} else if info.Mode().IsRegular() {
			files = append(files, name)
		}
	}
	for _, name := range directories {
		childRelative := relative + "/" + name
		if reason, message := p.appendDirectory(childRelative, filepath.Join(directory, name), limits); reason != "" {
			return reason, message
		}
		if reason, message := p.walk(childRelative, filepath.Join(directory, name), limits); reason != "" {
			return reason, message
		}
	}
	for _, name := range files {
		childRelative := relative + "/" + name
		if reason, message := p.appendFile(childRelative, filepath.Join(directory, name), limits); reason != "" {
			return reason, message
		}
	}
	return "", ""
}

func (p *StreamPlan) appendDirectory(relative, path string, limits Limits) (string, string) {
	if reason := ValidateRelativePath(relative, limits); reason != "" {
		return reason, "Paxclip cannot create this folder name on every platform."
	}
	entry := StreamEntry{
		EntryID:      EntryIDFor(relative),
		RelativePath: relative,
		Type:         EntryDirectory,
	}
	if err := p.Add(entry, ""); err != nil {
		return "cache_unavailable", "Paxclip could not prepare the file list."
	}
	return p.checkCount(limits)
}

func (p *StreamPlan) appendFile(relative, path string, limits Limits) (string, string) {
	if reason := ValidateRelativePath(relative, limits); reason != "" {
		return reason, "Paxclip cannot create this file name on every platform."
	}
	size, modified, ok := TryStat(path)
	if !ok {
		// Unreadable files cannot be quoted or sent; the estimate drops to "unknown".
		p.bytesKnown = false
		return "", ""
	}
	entry := StreamEntry{
		EntryID:      EntryIDFor(relative),
		RelativePath: relative,
		Type:         EntryFile,
		Size:         size,
		ModifiedUnix: modified,
	}
	if err := p.Add(entry, path); err != nil {
		return "cache_unavailable", "Paxclip could not prepare the file list."
	}
	return p.checkCount(limits)
}

func (p *StreamPlan) checkCount(limits Limits) (string, string) {
	if p.Count() > limits.MaximumEntries {
		return "too_many_entries", "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder."
	}
	return "", ""
}

// TryStat returns the size and modification time (Unix seconds) of a regular file.
func TryStat(path string) (size int64, modifiedUnix int64, ok bool) {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() {
		return 0, 0, false
	}
	return info.Size(), info.ModTime().Unix(), true
}

func isDirectory(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// EntryIDFor is the entry id the desktop client derives: the first 32 hex characters of
// SHA-256("entry/1" US relative_path).
func EntryIDFor(relativePath string) string {
	sum := sha256.Sum256([]byte("entry/1\x1f" + relativePath))
	return hex.EncodeToString(sum[:])[:32]
}
