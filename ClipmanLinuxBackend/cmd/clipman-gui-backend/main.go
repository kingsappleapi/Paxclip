package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/clipdb"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/config"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/localstore"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/merge"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/model"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/operation"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/platform"
	tmpl "github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/template"
)

const protocolVersion = 1

const (
	maxRichHTMLBytes     = 768 * 1024
	maxRichRTFBytes      = 1024 * 1024
	maxRichCombinedBytes = 1792 * 1024
	maxLinkURLRunes      = 8192
)

var standaloneURL = regexp.MustCompile(`(?i)^(?:(?:https?://|clipman://|www\.)\S+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?::\d+)?(?:/\S*)?)$`)

type request struct {
	ID     int64           `json:"id"`
	Action string          `json:"action"`
	Params json.RawMessage `json:"params"`
}

type response struct {
	ID     int64  `json:"id,omitempty"`
	OK     bool   `json:"ok"`
	Result any    `json:"result,omitempty"`
	Error  string `json:"error,omitempty"`
}

type session struct {
	mu                 sync.Mutex
	configPath         string
	legacyCachePath    string
	localDBPath        string
	cfg                config.Config
	password           string
	store              *localstore.Store
	database           model.Database
	saltBlob           []byte
	filePath           string
	fileDB             model.FileDatabase
	fileLoaded         bool
	revision           string
	loaded             bool
	migratedFromServer bool
	// ft owns LAN file transfer and clipboard sync. It is created at startup but only
	// starts listening after the GUI applies its preferences.
	ft *fileTransferBridge
}

var version = "0.1.0-preview"
var responseWriteMu sync.Mutex

type entryJSON struct {
	ID                    string        `json:"id"`
	Text                  string        `json:"text"`
	Name                  string        `json:"name"`
	Group                 string        `json:"group"`
	Device                string        `json:"device"`
	CreatedUnixMs         int64         `json:"created_unix_ms"`
	LastUsedUnixMs        int64         `json:"last_used_unix_ms"`
	ModifiedUnixMs        int64         `json:"modified_unix_ms"`
	Pinned                bool          `json:"pinned"`
	IsTemplate            bool          `json:"is_template"`
	ManualOrder           int64         `json:"manual_order"`
	Section               string        `json:"section"`
	Display               string        `json:"display"`
	RichText              *richTextJSON `json:"rich_text,omitempty"`
	RichTextUpdatedUnixMs int64         `json:"rich_text_updated_unix_ms,omitempty"`
}

type richTextJSON struct {
	Version         int    `json:"version"`
	HTMLFragment    string `json:"html_fragment"`
	RTFBase64       string `json:"rtf_base64"`
	PreferredFormat string `json:"preferred_format"`
}

type storedRichText struct {
	Version         int    `json:"Version"`
	HTMLFragment    string `json:"HtmlFragment"`
	RTFBase64       string `json:"RtfBase64"`
	PreferredFormat string `json:"PreferredFormat"`
}

func main() {
	configPath := flag.String("config", "", "Paxclip Linux GUI configuration path")
	flag.Parse()
	path, err := platform.ConfigPath(*configPath)
	if err != nil {
		write(response{OK: false, Error: "Cannot locate Paxclip configuration: " + err.Error()})
		return
	}
	dir, err := platform.ConfigDir()
	if err != nil {
		write(response{OK: false, Error: "Cannot locate Paxclip data directory: " + err.Error()})
		return
	}
	historyPath, err := platform.DefaultHistoryPath()
	if err != nil {
		write(response{OK: false, Error: "Cannot locate Paxclip history directory: " + err.Error()})
		return
	}
	s := &session{
		configPath:      path,
		legacyCachePath: filepath.Join(dir, "gui-cache.clipdb"),
		localDBPath:     historyPath,
		cfg:             config.Default(),
	}
	s.ft = newFileTransferBridge(filepath.Join(dir, "file-transfer"), filepath.Join(dir, "file-transfer.json"), writeEvent)
	s.loadConfiguration()
	write(response{OK: true, Result: map[string]any{
		"event":                "ready",
		"protocol":             protocolVersion,
		"configured":           true,
		"needs_password":       s.store == nil,
		"config_path":          path,
		"storage_mode":         s.effectiveStorageMode(),
		"migrated_from_server": s.migratedFromServer,
	}})

	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM)
	go func() { <-signals; os.Exit(0) }()

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 64*1024), 70<<20)
	for scanner.Scan() {
		var req request
		if err := json.Unmarshal(scanner.Bytes(), &req); err != nil {
			write(response{OK: false, Error: "Invalid backend request"})
			continue
		}
		if isFileTransferAction(req.Action) {
			// File transfer actions can block on pairing prompts or transfers; keep the
			// history RPC loop responsive while they run.
			go respond(s, req)
			continue
		}
		respond(s, req)
		if req.Action == "shutdown" {
			if s.ft != nil {
				s.ft.close()
			}
			return
		}
	}
}

func respond(s *session, req request) {
	result, err := s.handle(req.Action, req.Params)
	if err != nil {
		write(response{ID: req.ID, OK: false, Error: friendlyError(err)})
	} else {
		write(response{ID: req.ID, OK: true, Result: result})
	}
}

func (s *session) handle(action string, raw json.RawMessage) (any, error) {
	if isFileTransferAction(action) {
		return s.ft.handle(action, raw)
	}
	switch action {
	case "prepare_image":
		var p struct {
			MIME       string `json:"mime"`
			Filename   string `json:"filename"`
			DataBase64 string `json:"data_base64"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		return prepareEmbeddedImage(p.MIME, p.Filename, p.DataBase64)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	switch action {
	case "configuration":
		return s.configurationResult(), nil
	case "configure":
		return s.configure(raw)
	case "unlock":
		var p struct {
			Password string `json:"password"`
			Remember bool   `json:"remember"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		if err := s.activate(s.cfg, p.Password); err != nil {
			return nil, err
		}
		if p.Password == "" {
			s.cfg.PasswordMode, s.cfg.PasswordProtected, s.cfg.Password = "none", "", ""
			if err := config.Save(s.configPath, s.cfg); err != nil {
				return nil, err
			}
		} else if p.Remember {
			protected, err := config.ProtectForConfig(p.Password)
			if err != nil {
				return nil, err
			}
			s.cfg.PasswordMode, s.cfg.PasswordProtected, s.cfg.Password = "config", protected, ""
			if err := config.Save(s.configPath, s.cfg); err != nil {
				return nil, err
			}
		}
		return s.refresh(true)
	case "refresh":
		var p struct {
			Force bool `json:"force"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		return s.refresh(p.Force)
	case "put":
		return s.put(raw)
	case "merge_capture":
		return s.mergeCapture(raw)
	case "put_after":
		return s.putAfter(raw)
	case "update":
		return s.update(raw)
	case "update_many":
		return s.updateMany(raw)
	case "delete":
		return s.delete(raw)
	case "delete_many":
		return s.deleteMany(raw)
	case "pin":
		return s.pin(raw)
	case "pin_many":
		return s.pinMany(raw)
	case "swap":
		return s.swap(raw)
	case "touch":
		return s.touch(raw)
	case "touch_many":
		return s.touchMany(raw)
	case "resolve_template":
		var p struct {
			ID string `json:"id"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		entry, err := s.find(p.ID)
		if err != nil {
			return nil, err
		}
		return map[string]string{"text": resolved(entry)}, nil
	case "resolve_many":
		var p struct {
			IDs []string `json:"ids"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		texts := make([]string, 0, len(p.IDs))
		for _, id := range p.IDs {
			entry, err := s.find(id)
			if err != nil {
				return nil, err
			}
			texts = append(texts, resolved(entry))
		}
		return map[string][]string{"texts": texts}, nil
	case "resolve_template_text":
		var p struct {
			Text string `json:"text"`
		}
		if err := decode(raw, &p); err != nil {
			return nil, err
		}
		return map[string]string{"text": tmpl.Resolve(p.Text, time.Now())}, nil
	case "file_add":
		return s.addFileEvent(raw)
	case "file_merge_capture":
		return s.mergeFileCapture(raw)
	case "file_delete":
		return s.deleteFileEvent(raw)
	case "file_delete_many":
		return s.deleteFileEvents(raw)
	case "file_pin":
		return s.pinFileEvent(raw)
	case "file_pin_many":
		return s.pinFileEvents(raw)
	case "file_swap":
		return s.swapFileEvents(raw)
	case "file_clear":
		return s.clearFileEvents()
	case "file_remove_unavailable":
		return s.removeUnavailableFileEvents()
	case "clear_history":
		return s.clearHistory(raw)
	case "push":
		return s.pushEntries(raw)
	case "import":
		return s.importHistory(raw)
	case "export":
		return s.exportHistory(raw)
	case "secrets_list":
		return s.listSecrets(raw)
	case "secret_put":
		return s.putSecret(raw)
	case "secret_get":
		return s.getSecret(raw)
	case "secret_delete":
		return s.deleteSecret(raw)
	case "shutdown":
		return map[string]bool{"stopped": true}, nil
	default:
		return nil, fmt.Errorf("unknown backend action %q", action)
	}
}

func (s *session) effectiveStorageMode() string {
	if strings.EqualFold(strings.TrimSpace(s.cfg.StorageMode), localstore.ModeSharedFolder) {
		return localstore.ModeSharedFolder
	}
	return localstore.ModeLocal
}

func (s *session) resolveHistoryPath(cfg config.Config) (string, string, error) {
	if strings.EqualFold(strings.TrimSpace(cfg.StorageMode), localstore.ModeSharedFolder) {
		folder := strings.TrimSpace(cfg.SharedFolder)
		if folder == "" {
			return "", "", errors.New("shared folder path is required for shared folder storage")
		}
		return localstore.ModeSharedFolder, filepath.Join(folder, localstore.CanonicalFileName), nil
	}
	path := s.localDBPath
	if path == "" {
		resolved, err := platform.DefaultHistoryPath()
		if err != nil {
			return "", "", err
		}
		path = resolved
		s.localDBPath = resolved
	}
	return localstore.ModeLocal, path, nil
}

func (s *session) migrateLegacyCacheIfNeeded() {
	if s.localDBPath == "" || s.legacyCachePath == "" {
		return
	}
	if _, err := os.Stat(s.localDBPath); err == nil {
		return
	}
	blob, err := platform.ReadPrivate(s.legacyCachePath)
	if err != nil || len(blob) == 0 {
		return
	}
	_ = platform.SavePrivate(s.localDBPath, blob)
}

func (s *session) loadConfiguration() {
	cfg := config.Default()
	if config.Exists(s.configPath) {
		loaded, err := config.Load(s.configPath)
		if err != nil {
			return
		}
		cfg = loaded
	}
	s.cfg = cfg
	s.migratedFromServer = cfg.MigratedFromServer
	s.migrateLegacyCacheIfNeeded()
	if cfg.MigratedFromServer {
		_ = config.Save(s.configPath, cfg)
	}
	if strings.EqualFold(cfg.PasswordMode, "config") {
		if password, ok, err := cfg.ResolvedPassword(); err == nil && ok {
			_ = s.activate(cfg, password)
		}
		return
	}
	if !strings.EqualFold(cfg.PasswordMode, "prompt") {
		_ = s.activate(cfg, "")
	}
}

func (s *session) configurationResult() map[string]any {
	historyPath := s.localDBPath
	if s.store != nil {
		historyPath = s.store.Path
	} else if _, resolved, err := s.resolveHistoryPath(s.cfg); err == nil {
		historyPath = resolved
	}
	return map[string]any{
		"configured":           true,
		"storage_mode":         s.effectiveStorageMode(),
		"shared_folder":        s.cfg.SharedFolder,
		"history_path":         historyPath,
		"machine":              s.cfg.Machine,
		"password_set":         s.password != "" || strings.EqualFold(s.cfg.PasswordMode, "config") || strings.EqualFold(s.cfg.PasswordMode, "prompt"),
		"password_saved":       strings.EqualFold(s.cfg.PasswordMode, "config") && s.cfg.PasswordProtected != "",
		"unlocked":             s.store != nil,
		"config_path":          s.configPath,
		"migrated_from_server": s.migratedFromServer,
	}
}

func (s *session) configure(raw json.RawMessage) (any, error) {
	var p struct {
		StorageMode   string `json:"storage_mode"`
		SharedFolder  string `json:"shared_folder"`
		Password      string `json:"password"`
		ClearPassword bool   `json:"clear_password"`
		Machine       string `json:"machine"`
		Remember      bool   `json:"remember"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	mode := strings.ToLower(strings.TrimSpace(p.StorageMode))
	if mode == "" {
		mode = s.effectiveStorageMode()
	}
	if mode != localstore.ModeLocal && mode != localstore.ModeSharedFolder {
		return nil, errors.New("unsupported storage mode; choose Local or Shared Folder")
	}
	sharedFolder := strings.TrimSpace(p.SharedFolder)
	if mode == localstore.ModeSharedFolder && sharedFolder == "" {
		return nil, errors.New("shared folder path is required for Shared Folder storage")
	}
	effectivePassword := s.password
	if p.ClearPassword {
		effectivePassword = ""
	} else if p.Password != "" {
		effectivePassword = p.Password
	}
	machine := strings.TrimSpace(p.Machine)
	if machine == "" {
		machine = strings.TrimSpace(s.cfg.Machine)
	}
	if machine == "" {
		machine, _ = os.Hostname()
	}
	cfg := s.cfg
	if cfg.Limits.MaxBlobBytes <= 0 {
		cfg = config.Default()
	}
	cfg.StorageMode = mode
	cfg.SharedFolder = sharedFolder
	cfg.Machine = machine
	cfg.Password = ""
	cfg.PasswordProtected = ""
	if effectivePassword == "" {
		cfg.PasswordMode = "none"
	} else if p.Remember {
		protected, err := config.ProtectForConfig(effectivePassword)
		if err != nil {
			return nil, err
		}
		cfg.PasswordMode = "config"
		cfg.PasswordProtected = protected
	} else {
		cfg.PasswordMode = "prompt"
	}
	if err := s.activate(cfg, effectivePassword); err != nil {
		return nil, err
	}
	if err := config.Save(s.configPath, cfg); err != nil {
		return nil, err
	}
	s.cfg = cfg
	return s.refresh(true)
}

func (s *session) activate(cfg config.Config, password string) error {
	previousPassword := s.password
	previousStore := s.store
	mode, historyPath, err := s.resolveHistoryPath(cfg)
	if err != nil {
		return err
	}
	limits := clipdb.Limits{
		MaxBlobBytes: cfg.Limits.MaxBlobBytes,
		MaxJSONBytes: cfg.Limits.MaxJSONBytes,
		MaxEntries:   cfg.Limits.MaxEntries,
		MaxTextBytes: cfg.Limits.MaxTextBytes,
	}
	store := localstore.New(mode, historyPath, limits)
	var state localstore.State
	if previousStore != nil && s.loaded && previousStore.Path == historyPath && password != previousPassword {
		state, err = store.Save(s.database, password, nil)
		if err != nil {
			return fmt.Errorf("history could not be updated with the new password: %w", err)
		}
	} else {
		state, err = store.Read(password)
		if err != nil {
			if errors.Is(err, clipdb.ErrPasswordRequired) {
				return err
			}
			return fmt.Errorf("history could not be opened; check the history password: %w", err)
		}
	}
	candidate := &session{
		configPath:  s.configPath,
		localDBPath: s.localDBPath,
		cfg:         cfg,
		password:    password,
	}
	if err := candidate.loadFileHistory(previousPassword); err != nil {
		return fmt.Errorf("file history could not be opened; check the history password: %w", err)
	}
	if err := candidate.rekeySecrets(previousPassword); err != nil {
		return fmt.Errorf("secrets could not be updated with the new password: %w", err)
	}
	s.cfg = cfg
	s.password = password
	s.store = store
	s.database = state.Database
	s.revision = state.Revision
	s.saltBlob = state.SaltBlob
	s.loaded = true
	s.filePath, s.fileDB, s.fileLoaded = candidate.filePath, candidate.fileDB, candidate.fileLoaded
	s.normalizeFileHistory()
	return nil
}

func (s *session) refresh(force bool) (any, error) {
	if s.store == nil {
		return nil, errors.New("history password has not been entered")
	}
	if !force && s.loaded {
		metaRev, err := s.store.Metadata()
		if err == nil && metaRev == s.revision {
			return s.historyResult(false), nil
		}
	}
	state, err := s.store.Read(s.password)
	if err != nil {
		return nil, fmt.Errorf("history could not be read: %w", err)
	}
	changed := !s.loaded || state.Revision != s.revision || len(state.Database.Entries) != len(s.database.Entries)
	s.database = state.Database
	s.revision = state.Revision
	s.saltBlob = state.SaltBlob
	s.loaded = true
	return s.historyResult(changed), nil
}

func (s *session) historyResult(changed bool) map[string]any {
	entries := make([]entryJSON, 0, len(s.database.Entries))
	for _, entry := range s.database.Entries {
		entries = append(entries, exportEntry(entry))
	}
	sort.SliceStable(entries, func(i, j int) bool {
		if entries[i].Pinned != entries[j].Pinned {
			return entries[i].Pinned
		}
		if entries[i].ManualOrder != entries[j].ManualOrder {
			return entries[i].ManualOrder < entries[j].ManualOrder
		}
		return entries[i].CreatedUnixMs < entries[j].CreatedUnixMs
	})
	groupNames := canonicalLabels(s.database.Entries, func(entry model.Entry) string { return entry.Group })
	historyPath := ""
	if s.store != nil {
		historyPath = s.store.Path
	}
	return map[string]any{
		"entries":              entries,
		"file_events":          s.exportFileEvents(),
		"groups":               groupNames,
		"revision":             s.revision,
		"changed":              changed,
		"offline":              false,
		"storage_mode":         s.effectiveStorageMode(),
		"shared_folder":        s.cfg.SharedFolder,
		"history_path":         historyPath,
		"machine":              s.cfg.Machine,
		"migrated_from_server": s.migratedFromServer,
	}
}

type labelStats struct {
	label  string
	count  int
	latest int64
}

func canonicalLabels(entries []model.Entry, selector func(model.Entry) string) []string {
	clusters := map[string]map[string]*labelStats{}
	for _, entry := range entries {
		label := strings.TrimSpace(selector(entry))
		if label == "" {
			continue
		}
		key := strings.ToLower(label)
		if clusters[key] == nil {
			clusters[key] = map[string]*labelStats{}
		}
		stats := clusters[key][label]
		if stats == nil {
			stats = &labelStats{label: label}
			clusters[key][label] = stats
		}
		stats.count++
		latest := entry.ModifiedUnixMs
		if entry.LastUsedUnixMs > latest {
			latest = entry.LastUsedUnixMs
		}
		if entry.CreatedUnixMs > latest {
			latest = entry.CreatedUnixMs
		}
		if latest > stats.latest {
			stats.latest = latest
		}
	}
	result := make([]string, 0, len(clusters))
	for _, spellings := range clusters {
		var winner *labelStats
		for _, candidate := range spellings {
			if winner == nil || candidate.count > winner.count ||
				(candidate.count == winner.count && candidate.latest > winner.latest) ||
				(candidate.count == winner.count && candidate.latest == winner.latest && candidate.label < winner.label) {
				winner = candidate
			}
		}
		result = append(result, winner.label)
	}
	sort.Slice(result, func(i, j int) bool {
		left, right := strings.ToLower(result[i]), strings.ToLower(result[j])
		if left == right {
			return result[i] < result[j]
		}
		return left < right
	})
	return result
}

func canonicalLabelFor(entries []model.Entry, selector func(model.Entry) string, requested string) string {
	requested = strings.TrimSpace(requested)
	if requested == "" {
		return ""
	}
	for _, label := range canonicalLabels(entries, selector) {
		if strings.EqualFold(label, requested) {
			return label
		}
	}
	return requested
}

// mutate applies one clipboard history mutation through the active localstore.Store.
func (s *session) mutate(fn func(*model.Database, int64) (bool, any, error)) (any, error) {
	if s.store == nil {
		return nil, errors.New("history is locked")
	}
	var result any
	var mutChanged bool
	state, err := s.store.Mutate(s.password, s.revision, func(db model.Database) (model.Database, error) {
		changed, r, mutErr := fn(&db, time.Now().UnixMilli())
		result = r
		mutChanged = changed
		if mutErr != nil {
			return model.Database{}, mutErr
		}
		return db, nil
	})
	if err != nil {
		return nil, err
	}
	s.database = state.Database
	s.revision = state.Revision
	s.saltBlob = state.SaltBlob
	s.loaded = true
	return map[string]any{"operation": result, "history": s.historyResult(mutChanged)}, nil
}

func (s *session) put(raw json.RawMessage) (any, error) {
	var p struct {
		Text       string        `json:"text"`
		Name       string        `json:"name"`
		Group      string        `json:"group"`
		Pinned     bool          `json:"pinned"`
		IsTemplate bool          `json:"is_template"`
		Duplicate  string        `json:"duplicate"`
		RichText   *richTextJSON `json:"rich_text"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	if strings.TrimSpace(p.Text) == "" {
		return nil, errors.New("clipboard text cannot be empty")
	}
	if !utf8.ValidString(p.Text) {
		return nil, errors.New("clipboard text is not valid UTF-8")
	}
	if p.Duplicate == "" {
		p.Duplicate = "move"
	}
	richText := normalizeRichText(p.RichText)
	id := merge.NewID()
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		if err := validateEmbeddedImageBudget(db, p.Text, p.IsTemplate, p.Duplicate, richText); err != nil {
			return false, nil, err
		}
		entry, outcome := operation.Put(db, p.Text, p.Name, p.Group, s.cfg.Machine, p.Duplicate, id, p.Pinned, p.IsTemplate, now)
		if richText != nil && outcome != "ignored" {
			for index := range db.Entries {
				if strings.EqualFold(db.Entries[index].ID, entry.ID) {
					setRichText(&db.Entries[index], richText, now)
					entry = db.Entries[index]
					break
				}
			}
		}
		return outcome != "ignored", map[string]any{"entry": exportEntry(entry), "outcome": outcome}, nil
	})
}

func (s *session) mergeCapture(raw json.RawMessage) (any, error) {
	var p struct {
		BaseID    string `json:"base_id"`
		BaseText  string `json:"base_text"`
		FirstID   string `json:"first_id"`
		FirstText string `json:"first_text"`
		Text      string `json:"text"`
		Group     string `json:"group"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	if strings.TrimSpace(p.Text) == "" || !utf8.ValidString(p.Text) {
		return nil, errors.New("merged clipboard text cannot be empty or invalid UTF-8")
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		baseIndex, firstIndex := -1, -1
		for index := range db.Entries {
			if strings.EqualFold(db.Entries[index].ID, p.BaseID) {
				baseIndex = index
			}
			if strings.EqualFold(db.Entries[index].ID, p.FirstID) {
				firstIndex = index
			}
		}
		newestMatchingText := func(text string) int {
			found := -1
			for index := range db.Entries {
				entry := db.Entries[index]
				if entry.Pinned || entry.Text != text {
					continue
				}
				if found < 0 || entry.LastUsedUnixMs > db.Entries[found].LastUsedUnixMs {
					found = index
				}
			}
			return found
		}
		if strings.TrimSpace(p.BaseID) == "" {
			baseIndex = newestMatchingText(p.BaseText)
		}
		if strings.TrimSpace(p.FirstID) == "" {
			firstIndex = newestMatchingText(p.FirstText)
		}
		targetIndex := -1
		if baseIndex >= 0 && !db.Entries[baseIndex].Pinned {
			targetIndex = baseIndex
		} else if firstIndex >= 0 && !db.Entries[firstIndex].Pinned {
			targetIndex = firstIndex
		}
		var saved model.Entry
		if targetIndex >= 0 {
			target := &db.Entries[targetIndex]
			target.Text, target.SourceMachine = p.Text, s.cfg.Machine
			target.LastUsedUnixMs, target.ModifiedUnixMs, target.IsTemplate = now, now, false
			if strings.TrimSpace(target.Group) == "" && strings.TrimSpace(p.Group) != "" {
				target.Group = canonicalLabelFor(db.Entries, func(entry model.Entry) string { return entry.Group }, p.Group)
			}
			clearRichText(target, now)
			saved = *target
		} else {
			entry, _ := operation.Put(db, p.Text, "", p.Group, s.cfg.Machine, "keep", merge.NewID(), false, false, now)
			saved = entry
		}
		for index := range db.Entries {
			entry := db.Entries[index]
			matchesFirst := strings.TrimSpace(p.FirstID) != "" && strings.EqualFold(entry.ID, p.FirstID)
			if strings.TrimSpace(p.FirstID) == "" {
				matchesFirst = index == firstIndex
			}
			if matchesFirst && !strings.EqualFold(entry.ID, saved.ID) && !entry.Pinned {
				merge.AddDeleted(db, entry, s.cfg.Machine, now)
				break
			}
		}
		db.UpdatedUnixMs = now
		return true, map[string]any{"entry": exportEntry(saved), "outcome": "merged"}, nil
	})
}

func (s *session) update(raw json.RawMessage) (any, error) {
	var p struct {
		ID         string `json:"id"`
		Text       string `json:"text"`
		Name       string `json:"name"`
		Group      string `json:"group"`
		Pinned     bool   `json:"pinned"`
		IsTemplate bool   `json:"is_template"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	if strings.TrimSpace(p.Text) == "" {
		return nil, errors.New("clipboard text cannot be empty")
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		group := canonicalLabelFor(db.Entries, func(entry model.Entry) string { return entry.Group }, p.Group)
		for i := range db.Entries {
			if strings.EqualFold(db.Entries[i].ID, p.ID) {
				e := &db.Entries[i]
				requested := protectEmbeddedImageUpdate(*e, entryUpdate{ID: p.ID, Text: p.Text, Name: p.Name, Group: group, Pinned: p.Pinned, IsTemplate: p.IsTemplate})
				textChanged := e.Text != requested.Text
				changed := textChanged || e.Name != strings.TrimSpace(requested.Name) || e.Group != requested.Group || e.Pinned != requested.Pinned || e.IsTemplate != requested.IsTemplate
				e.Text, e.Name, e.Group, e.Pinned, e.IsTemplate = requested.Text, strings.TrimSpace(requested.Name), requested.Group, requested.Pinned, requested.IsTemplate
				if changed {
					e.LastUsedUnixMs, e.ModifiedUnixMs, e.SourceMachine, db.UpdatedUnixMs = now, now, s.cfg.Machine, now
				}
				if textChanged {
					clearRichText(e, now)
				}
				return changed, exportEntry(*e), nil
			}
		}
		return false, nil, errors.New("entry was changed or deleted by another client")
	})
}

type entryUpdate struct {
	ID         string `json:"id"`
	Text       string `json:"text"`
	Name       string `json:"name"`
	Group      string `json:"group"`
	Pinned     bool   `json:"pinned"`
	IsTemplate bool   `json:"is_template"`
}

func protectEmbeddedImageUpdate(existing model.Entry, requested entryUpdate) entryUpdate {
	richText, _ := richTextFromEntry(existing)
	if richText == nil {
		return requested
	}
	if _, err := parseEmbeddedImageWrapper(richText.HTMLFragment); err != nil {
		return requested
	}
	requested.Text = existing.Text
	requested.IsTemplate = existing.IsTemplate
	return requested
}

func (s *session) updateMany(raw json.RawMessage) (any, error) {
	var p struct {
		Entries []entryUpdate `json:"entries"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	if len(p.Entries) == 0 {
		return nil, errors.New("select at least one clipboard entry")
	}
	updates := make(map[string]entryUpdate, len(p.Entries))
	for _, item := range p.Entries {
		if strings.TrimSpace(item.ID) == "" || strings.TrimSpace(item.Text) == "" {
			return nil, errors.New("clipboard text cannot be empty")
		}
		updates[strings.ToLower(item.ID)] = item
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		changed, found := false, 0
		for index := range db.Entries {
			item, ok := updates[strings.ToLower(db.Entries[index].ID)]
			if !ok {
				continue
			}
			found++
			entry := &db.Entries[index]
			item = protectEmbeddedImageUpdate(*entry, item)
			name := strings.TrimSpace(item.Name)
			group := canonicalLabelFor(db.Entries, func(entry model.Entry) string { return entry.Group }, item.Group)
			textChanged := entry.Text != item.Text
			itemChanged := textChanged || entry.Name != name || entry.Group != group || entry.Pinned != item.Pinned || entry.IsTemplate != item.IsTemplate
			entry.Text, entry.Name, entry.Group, entry.Pinned, entry.IsTemplate = item.Text, name, group, item.Pinned, item.IsTemplate
			if itemChanged {
				entry.LastUsedUnixMs, entry.ModifiedUnixMs, entry.SourceMachine = now, now, s.cfg.Machine
				changed = true
			}
			if textChanged {
				clearRichText(entry, now)
			}
		}
		if found != len(updates) {
			return false, nil, errors.New("one or more entries were changed or deleted by another client")
		}
		if changed {
			db.UpdatedUnixMs = now
		}
		return changed, map[string]int{"updated": found}, nil
	})
}

func (s *session) delete(raw json.RawMessage) (any, error) {
	var p struct {
		ID string `json:"id"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	entry, err := s.find(p.ID)
	if err != nil {
		return nil, err
	}
	if entry.Pinned {
		return nil, errors.New("unpin this entry before deleting it")
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		removed, e := operation.Delete(db, p.ID, s.cfg.Machine, now)
		return e == nil, exportEntry(removed), e
	})
}

func (s *session) deleteMany(raw json.RawMessage) (any, error) {
	var p struct {
		IDs []string `json:"ids"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	ids := normalizedIDs(p.IDs)
	if len(ids) == 0 {
		return nil, errors.New("select at least one clipboard entry")
	}
	for _, entry := range s.database.Entries {
		if ids[strings.ToLower(entry.ID)] && entry.Pinned {
			return nil, errors.New("unpin selected pinned entries before deleting them")
		}
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		removed := 0
		for id := range ids {
			if _, err := operation.Delete(db, id, s.cfg.Machine, now); err != nil {
				return false, nil, errors.New("one or more entries were changed or deleted by another client")
			}
			removed++
		}
		if removed > 0 {
			db.UpdatedUnixMs = now
		}
		return removed > 0, map[string]int{"deleted": removed}, nil
	})
}

func (s *session) pin(raw json.RawMessage) (any, error) {
	var p struct {
		ID     string `json:"id"`
		Pinned bool   `json:"pinned"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		for i := range db.Entries {
			if strings.EqualFold(db.Entries[i].ID, p.ID) {
				if db.Entries[i].Pinned == p.Pinned {
					return false, exportEntry(db.Entries[i]), nil
				}
				db.Entries[i].Pinned, db.Entries[i].LastUsedUnixMs, db.Entries[i].ModifiedUnixMs, db.UpdatedUnixMs = p.Pinned, now, now, now
				return true, exportEntry(db.Entries[i]), nil
			}
		}
		return false, nil, errors.New("entry was changed or deleted by another client")
	})
}

func (s *session) pinMany(raw json.RawMessage) (any, error) {
	var p struct {
		IDs    []string `json:"ids"`
		Pinned bool     `json:"pinned"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	ids := normalizedIDs(p.IDs)
	if len(ids) == 0 {
		return nil, errors.New("select at least one clipboard entry")
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		changed, found := false, 0
		for index := range db.Entries {
			if !ids[strings.ToLower(db.Entries[index].ID)] {
				continue
			}
			found++
			if db.Entries[index].Pinned != p.Pinned {
				db.Entries[index].Pinned = p.Pinned
				db.Entries[index].LastUsedUnixMs = now
				db.Entries[index].ModifiedUnixMs = now
				changed = true
			}
		}
		if found != len(ids) {
			return false, nil, errors.New("one or more entries were changed or deleted by another client")
		}
		if changed {
			db.UpdatedUnixMs = now
		}
		return changed, map[string]int{"updated": found}, nil
	})
}

func normalizedIDs(values []string) map[string]bool {
	result := make(map[string]bool, len(values))
	for _, value := range values {
		if id := strings.ToLower(strings.TrimSpace(value)); id != "" {
			result[id] = true
		}
	}
	return result
}

func (s *session) swap(raw json.RawMessage) (any, error) {
	var p struct {
		ID      string `json:"id"`
		OtherID string `json:"other_id"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		first, second := -1, -1
		for i := range db.Entries {
			if strings.EqualFold(db.Entries[i].ID, p.ID) {
				first = i
			}
			if strings.EqualFold(db.Entries[i].ID, p.OtherID) {
				second = i
			}
		}
		if first < 0 || second < 0 {
			return false, nil, errors.New("entry was changed or deleted by another client")
		}
		if db.Entries[first].Pinned != db.Entries[second].Pinned {
			return false, nil, errors.New("pinned and normal entries cannot be moved across their separator")
		}
		db.Entries[first].ManualOrder, db.Entries[second].ManualOrder = db.Entries[second].ManualOrder, db.Entries[first].ManualOrder
		db.Entries[first].LastUsedUnixMs, db.Entries[second].LastUsedUnixMs, db.UpdatedUnixMs = now, now, now
		db.Entries[first].ModifiedUnixMs, db.Entries[second].ModifiedUnixMs = now, now
		return true, map[string]string{"id": p.ID, "other_id": p.OtherID}, nil
	})
}

func (s *session) touch(raw json.RawMessage) (any, error) {
	var p struct {
		ID string `json:"id"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		entry, e := operation.Touch(db, p.ID, now)
		return e == nil, exportEntry(entry), e
	})
}

func (s *session) touchMany(raw json.RawMessage) (any, error) {
	var p struct {
		IDs []string `json:"ids"`
	}
	if err := decode(raw, &p); err != nil {
		return nil, err
	}
	ids := normalizedIDs(p.IDs)
	if len(ids) == 0 {
		return nil, errors.New("select at least one clipboard entry")
	}
	return s.mutate(func(db *model.Database, now int64) (bool, any, error) {
		found := 0
		for index := range db.Entries {
			if !ids[strings.ToLower(db.Entries[index].ID)] {
				continue
			}
			found++
			db.Entries[index].LastUsedUnixMs = now
		}
		if found != len(ids) {
			return false, nil, errors.New("one or more entries were changed or deleted by another client")
		}
		db.UpdatedUnixMs = now
		return true, map[string]int{"updated": found}, nil
	})
}

func (s *session) find(id string) (model.Entry, error) {
	for _, entry := range s.database.Entries {
		if strings.EqualFold(entry.ID, id) {
			return entry, nil
		}
	}
	return model.Entry{}, errors.New("entry was changed or deleted by another client")
}

func resolved(entry model.Entry) string {
	if entry.IsTemplate {
		return tmpl.Resolve(entry.Text, time.Now())
	}
	return entry.Text
}

func exportEntry(entry model.Entry) entryJSON {
	display := strings.TrimSpace(entry.Name)
	if display == "" {
		display = strings.TrimSpace(strings.Split(strings.ReplaceAll(entry.Text, "\r\n", "\n"), "\n")[0])
	}
	if display == "" {
		display = "Empty entry"
	}
	richText, richTextUpdated := richTextFromEntry(entry)
	return entryJSON{ID: entry.ID, Text: entry.Text, Name: entry.Name, Group: entry.Group, Device: entry.SourceMachine, CreatedUnixMs: entry.CreatedUnixMs, LastUsedUnixMs: entry.LastUsedUnixMs, ModifiedUnixMs: entry.ModifiedUnixMs, Pinned: entry.Pinned, IsTemplate: entry.IsTemplate, ManualOrder: entry.ManualOrder, Section: section(entry.Text), Display: display, RichText: richText, RichTextUpdatedUnixMs: richTextUpdated}
}

func normalizeRichText(value *richTextJSON) *richTextJSON {
	if value == nil {
		return nil
	}
	html := value.HTMLFragment
	if len([]byte(html)) > maxRichHTMLBytes {
		html = ""
	}
	if strings.Contains(html, `data-clipman-image=`) {
		if _, err := parseEmbeddedImageWrapper(html); err != nil {
			html = ""
		}
	}
	rtf := value.RTFBase64
	rtfBytes, err := base64.StdEncoding.DecodeString(rtf)
	if err != nil || len(rtfBytes) > maxRichRTFBytes {
		rtf, rtfBytes = "", nil
	}
	if len([]byte(html))+len(rtfBytes) > maxRichCombinedBytes {
		if html != "" {
			rtf, rtfBytes = "", nil
		} else {
			return nil
		}
	}
	if html == "" && len(rtfBytes) == 0 {
		return nil
	}
	preferred := strings.ToLower(strings.TrimSpace(value.PreferredFormat))
	if (preferred == "html" && html == "") ||
		(preferred == "rtf" && len(rtfBytes) == 0) ||
		(preferred != "html" && preferred != "rtf") {
		if html != "" {
			preferred = "html"
		} else {
			preferred = "rtf"
		}
	}
	return &richTextJSON{Version: 1, HTMLFragment: html, RTFBase64: rtf, PreferredFormat: strings.ToUpper(preferred[:1]) + preferred[1:]}
}

func richTextFromEntry(entry model.Entry) (*richTextJSON, int64) {
	if entry.Extra == nil {
		return nil, 0
	}
	var stored storedRichText
	if raw := entry.Extra["RichText"]; len(raw) == 0 || json.Unmarshal(raw, &stored) != nil {
		return nil, 0
	}
	normalized := normalizeRichText(&richTextJSON{Version: stored.Version, HTMLFragment: stored.HTMLFragment, RTFBase64: stored.RTFBase64, PreferredFormat: stored.PreferredFormat})
	if normalized == nil {
		return nil, 0
	}
	var updated int64
	_ = json.Unmarshal(entry.Extra["RichTextUpdatedUnixMs"], &updated)
	return normalized, updated
}

func setRichText(entry *model.Entry, value *richTextJSON, now int64) {
	if entry.Extra == nil {
		entry.Extra = map[string]json.RawMessage{}
	}
	stored := storedRichText{Version: 1, HTMLFragment: value.HTMLFragment, RTFBase64: value.RTFBase64, PreferredFormat: value.PreferredFormat}
	entry.Extra["RichText"], _ = json.Marshal(stored)
	entry.Extra["RichTextUpdatedUnixMs"], _ = json.Marshal(now)
}

func clearRichText(entry *model.Entry, now int64) {
	if entry.Extra == nil {
		entry.Extra = map[string]json.RawMessage{}
	}
	delete(entry.Extra, "RichText")
	entry.Extra["RichTextUpdatedUnixMs"], _ = json.Marshal(now)
}

func linkURLWithinLimit(text string) bool {
	return utf8.RuneCountInString(text) <= maxLinkURLRunes
}

func section(text string) string {
	trimmed := strings.TrimSpace(text)
	if !linkURLWithinLimit(trimmed) || strings.ContainsAny(trimmed, " \t\r\n") || !standaloneURL.MatchString(trimmed) {
		return "text"
	}
	value := trimmed
	if strings.HasPrefix(strings.ToLower(value), "www.") || !strings.Contains(value, "://") {
		value = "https://" + value
	}
	parsed, err := url.Parse(value)
	if err != nil || parsed.Scheme == "" {
		return "text"
	}
	return "links"
}

func decode(raw json.RawMessage, target any) error {
	if len(raw) == 0 {
		raw = []byte("{}")
	}
	if err := json.Unmarshal(raw, target); err != nil {
		return errors.New("invalid request parameters")
	}
	return nil
}

func friendlyError(err error) string {
	if errors.Is(err, context.DeadlineExceeded) {
		return "The local operation did not finish before the request timed out."
	}
	return err.Error()
}

func write(value response) {
	responseWriteMu.Lock()
	defer responseWriteMu.Unlock()
	data, _ := json.Marshal(value)
	fmt.Println(string(data))
}

// writeEvent sends one unsolicited event to the graphical application. Events carry no id so
// they cannot be mistaken for a reply to a request.
func writeEvent(value map[string]any) {
	responseWriteMu.Lock()
	defer responseWriteMu.Unlock()
	data, err := json.Marshal(value)
	if err != nil {
		return
	}
	fmt.Println(string(data))
}
