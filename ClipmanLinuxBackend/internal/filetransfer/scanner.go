package filetransfer

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// rootEntry is one selected top-level item.
type rootEntry struct {
	path string
	info os.FileInfo
}

// SourceSet is a built manifest plus the local path behind every file entry.
type SourceSet struct {
	Manifest *Manifest
	Files    map[int]string
	// Temporary lists files this process created purely to carry a text payload; they are removed
	// once the session ends.
	Temporary []string
}

// BuildFilesSource expands a selection into a manifest. The returned reason and message are stable
// and safe to show; on success both are empty.
func BuildFilesSource(identity *Identity, paths []string, limits Limits) (*SourceSet, string, string) {
	if identity == nil {
		return nil, "identity_missing", "File transfer has no local identity."
	}
	if limits.MaximumEntries <= 0 {
		limits = DefaultLimits()
	}
	if len(paths) == 0 {
		return nil, "empty_selection", "There was nothing to send."
	}
	roots := make([]rootEntry, 0, len(paths))
	seenRoots := make(map[string]bool, len(paths))
	for _, selected := range paths {
		cleaned := filepath.Clean(strings.TrimSpace(selected))
		if cleaned == "" || cleaned == "." {
			continue
		}
		absolute, err := filepath.Abs(cleaned)
		if err != nil {
			continue
		}
		key := strings.ToLower(absolute)
		if seenRoots[key] {
			continue
		}
		info, err := os.Lstat(absolute)
		if err != nil {
			return nil, "source_missing", "Some selected items no longer exist. Copy them again and retry."
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return nil, "symlink_not_supported", "Links are not copied between devices. Select the file or folder itself instead."
		}
		if !info.Mode().IsRegular() && !info.IsDir() {
			return nil, "unsupported_source", "Only files and folders can be copied between devices."
		}
		if !info.Mode().IsRegular() {
			if filepath.Dir(absolute) == absolute {
				return nil, "unsupported_source", "A whole filesystem cannot be copied."
			}
		}
		seenRoots[key] = true
		roots = append(roots, rootEntry{path: absolute, info: info})
	}
	if len(roots) == 0 {
		return nil, "empty_selection", "There was nothing to send."
	}
	sort.Slice(roots, func(i, j int) bool { return strings.ToLower(roots[i].path) < strings.ToLower(roots[j].path) })
	if len(roots) == 1 && roots[0].info.IsDir() &&
		filepath.Base(roots[0].path) != "" && filepath.Base(roots[0].path) != "." &&
		filepath.Base(roots[0].path) != string(filepath.Separator) {
		return buildSingleRoot(identity, roots[0].path, roots[0].info, limits)
	}
	return buildFlat(identity, roots, limits)
}

func buildSingleRoot(identity *Identity, path string, info os.FileInfo, limits Limits) (*SourceSet, string, string) {
	rootName := filepath.Base(path)
	if reason := ValidateRootName(rootName, limits); reason != "" {
		return nil, "root_name_invalid", "The selected folder has a name Paxclip cannot transfer."
	}
	manifest := NewManifest(NewTransferID(), identity.DeviceID, identity.Name, rootName, LayoutSingleRoot)
	manifest.ChunkSize = limits.ChunkSize
	source := &SourceSet{Manifest: manifest, Files: map[int]string{}}
	if reason, message := appendItem(source, path, rootName, limits); reason != "" {
		return nil, reason, message
	}
	if reason, message := walkChildren(source, path, rootName, limits); reason != "" {
		return nil, reason, message
	}
	return source, "", ""
}

func buildFlat(identity *Identity, roots []rootEntry, limits Limits) (*SourceSet, string, string) {
	used := make(map[string]bool, len(roots))
	rootName := "Selection"
	if len(roots) == 1 {
		rootName = filepath.Base(roots[0].path)
	}
	if reason := ValidateRootName(rootName, limits); reason != "" {
		rootName = "Selection"
	}
	manifest := NewManifest(NewTransferID(), identity.DeviceID, identity.Name, rootName, LayoutFlat)
	manifest.ChunkSize = limits.ChunkSize
	source := &SourceSet{Manifest: manifest, Files: map[int]string{}}
	for _, item := range roots {
		name := validateBaseName(filepath.Base(item.path), limits)
		if name == "" {
			return nil, "root_name_invalid", "A selected item has a name Paxclip cannot transfer."
		}
		name = uniqueFlatName(name, used)
		if reason, message := appendItem(source, item.path, name, limits); reason != "" {
			return nil, reason, message
		}
		if item.info.IsDir() {
			if reason, message := walkChildren(source, item.path, name, limits); reason != "" {
				return nil, reason, message
			}
		}
	}
	return source, "", ""
}

// BuildTextSource wraps clipboard text in a one-file manifest marked as a text payload. The desktop
// client does the same, so the receiving side can put the text back on the clipboard.
func BuildTextSource(identity *Identity, text string, workDirectory string, limits Limits) (*SourceSet, string, string) {
	if text == "" {
		return nil, "empty_text", "There was nothing to send."
	}
	limit := limits.MaximumFileBytes
	if limit <= 0 {
		limit = DefaultLimits().MaximumFileBytes
	}
	if int64(len(text)) > limit {
		return nil, "text_too_large", "This clip is too large to send between devices."
	}
	if err := os.MkdirAll(workDirectory, 0700); err != nil {
		return nil, "cache_unavailable", "Paxclip could not prepare the outgoing clipboard item."
	}
	file, err := os.CreateTemp(workDirectory, "outgoing-text-*.txt")
	if err != nil {
		return nil, "cache_unavailable", "Paxclip could not prepare the outgoing clipboard item."
	}
	path := file.Name()
	if _, err := file.WriteString(text); err != nil {
		file.Close()
		os.Remove(path)
		return nil, "cache_unavailable", "Paxclip could not prepare the outgoing clipboard item."
	}
	if err := file.Close(); err != nil {
		os.Remove(path)
		return nil, "cache_unavailable", "Paxclip could not prepare the outgoing clipboard item."
	}
	_ = os.Chmod(path, 0600)
	rootName := "Clipboard-text.txt"
	manifest := NewManifest(NewTransferID(), identity.DeviceID, identity.Name, rootName, LayoutFlat)
	manifest.Payload = PayloadText
	manifest.ChunkSize = DefaultChunkSize
	entry := Entry{Index: 0, EntryID: "0", RelativePath: rootName, Type: EntryFile, Size: int64(len(text))}
	sum := sha256.Sum256([]byte(text))
	entry.SHA256 = hex.EncodeToString(sum[:])
	manifest.Entries = []Entry{entry}
	manifest.TotalFiles = 1
	manifest.TotalBytes = int64(len(text))
	manifest.ExpiresUnixMs = NowUnixMs() + 24*60*60*1000
	return &SourceSet{Manifest: manifest, Files: map[int]string{0: path}, Temporary: []string{path}}, "", ""
}

func appendItem(source *SourceSet, path, relative string, limits Limits) (string, string) {
	info, err := os.Lstat(path)
	if err != nil {
		return "source_missing", "Some selected items no longer exist. Copy them again and retry."
	}
	entry := Entry{EntryID: fmt.Sprintf("%d", len(source.Manifest.Entries)), RelativePath: relative}
	entry.ModifiedTime = info.ModTime().UnixNano() / int64(1e6)
	if info.IsDir() {
		entry.Type = EntryDirectory
	} else {
		if info.Size() > limits.MaximumFileBytes {
			return "file_too_large", "A file in this selection is larger than the configured limit."
		}
		entry.Type = EntryFile
		entry.Size = info.Size()
		sum, err := hashFile(path)
		if err != nil {
			return "source_unreadable", "A file in this selection could not be read."
		}
		entry.SHA256 = sum
		source.Files[len(source.Manifest.Entries)] = path
		source.Manifest.TotalFiles++
		source.Manifest.TotalBytes += entry.Size
	}
	source.Manifest.Entries = append(source.Manifest.Entries, entry)
	if err := checkLimits(source.Manifest, limits); err != "" {
		if err == "too_many_entries" || err == "too_many_files" {
			return err, "This selection has more items than Paxclip can transfer at once."
		}
		return err, "This selection is larger than the configured transfer limit."
	}
	return "", ""
}

func walkChildren(source *SourceSet, directory, prefix string, limits Limits) (string, string) {
	children, err := os.ReadDir(directory)
	if err != nil {
		return "source_unreadable", "A folder in this selection could not be read."
	}
	sort.Slice(children, func(i, j int) bool {
		return strings.ToLower(children[i].Name()) < strings.ToLower(children[j].Name())
	})
	for _, child := range children {
		path := filepath.Join(directory, child.Name())
		info, err := os.Lstat(path)
		if err != nil {
			return "source_unreadable", "A folder in this selection could not be read."
		}
		relative := prefix + "/" + child.Name()
		if info.Mode()&os.ModeSymlink != 0 {
			// Links are skipped rather than followed so a transfer can never escape the selection.
			continue
		}
		if info.IsDir() {
			if reason, message := appendItem(source, path, relative, limits); reason != "" {
				return reason, message
			}
			if reason, message := walkChildren(source, path, relative, limits); reason != "" {
				return reason, message
			}
			continue
		}
		if !info.Mode().IsRegular() {
			continue
		}
		if reason, message := appendItem(source, path, relative, limits); reason != "" {
			return reason, message
		}
	}
	return "", ""
}

func checkLimits(manifest *Manifest, limits Limits) string {
	if len(manifest.Entries) > limits.MaximumEntries {
		return "too_many_entries"
	}
	if manifest.TotalFiles > limits.MaximumFiles {
		return "too_many_files"
	}
	if manifest.TotalBytes > limits.MaximumTransferBytes {
		return "transfer_too_large"
	}
	return ""
}

func hashFile(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	digest := sha256.New()
	buffer := make([]byte, 1024*1024)
	if _, err := io.CopyBuffer(digest, file, buffer); err != nil {
		return "", err
	}
	return hex.EncodeToString(digest.Sum(nil)), nil
}

func uniqueFlatName(name string, used map[string]bool) string {
	candidate := name
	extension := ""
	stem := name
	if dot := strings.LastIndex(name, "."); dot > 0 {
		stem = name[:dot]
		extension = name[dot:]
	}
	for counter := 2; used[strings.ToLower(candidate)]; counter++ {
		candidate = fmt.Sprintf("%s (%d)%s", stem, counter, extension)
	}
	used[strings.ToLower(candidate)] = true
	return candidate
}

func validateBaseName(name string, limits Limits) string {
	if name == "" || name == "." || name == ".." || name == "/" {
		return ""
	}
	if strings.ContainsAny(name, "/\x00") {
		return ""
	}
	if len(name) > limits.MaximumSegmentBytes {
		return ""
	}
	return name
}

// NewTransferID produces a random lowercase hex id, the same shape the desktop client uses.
func NewTransferID() string {
	var raw [16]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return fmt.Sprintf("%d", NowUnixMs())
	}
	return hex.EncodeToString(raw[:])
}
