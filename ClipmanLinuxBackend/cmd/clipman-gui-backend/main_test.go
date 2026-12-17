package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/clipdb"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/config"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/localstore"
	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/model"
)

func TestSectionClassification(t *testing.T) {
	tests := map[string]string{
		"https://example.com/a-b":        "links",
		"clipman://server.example:54321": "links",
		"www.example.com":                "links",
		"example.org/path":               "links",
		"See https://example.com":        "text",
		"two words":                      "text",
		"https://example.com/" + strings.Repeat("a", maxLinkURLRunes): "text",
	}
	for input, want := range tests {
		if got := section(input); got != want {
			t.Errorf("section(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestExportEntryUsesNameThenFirstLine(t *testing.T) {
	named := exportEntry(model.Entry{Name: "Useful", Text: "ignored"})
	if named.Display != "Useful" {
		t.Fatalf("display = %q", named.Display)
	}
	unnamed := exportEntry(model.Entry{Text: "first\nsecond"})
	if unnamed.Display != "first" {
		t.Fatalf("display = %q", unnamed.Display)
	}
}

func TestCanonicalLabelsCollapseCaseVariants(t *testing.T) {
	entries := []model.Entry{
		{Group: "Kobo", ModifiedUnixMs: 10},
		{Group: "Kobo", ModifiedUnixMs: 20},
		{Group: "KObo", ModifiedUnixMs: 30},
		{Group: "GitHub", ModifiedUnixMs: 40},
		{Group: "Github", ModifiedUnixMs: 50},
	}

	got := canonicalLabels(entries, func(entry model.Entry) string { return entry.Group })
	if len(got) != 2 || got[0] != "Github" || got[1] != "Kobo" {
		t.Fatalf("canonical labels = %#v, want [Github Kobo]", got)
	}
	if normalized := canonicalLabelFor(entries, func(entry model.Entry) string { return entry.Group }, "kObO"); normalized != "Kobo" {
		t.Fatalf("canonical label = %q, want Kobo", normalized)
	}
}

func TestRichTextExportBoundsAndClear(t *testing.T) {
	value := normalizeRichText(&richTextJSON{
		HTMLFragment:    "<b>formatted</b>",
		RTFBase64:       "e1xccnRmMVxcYiBmb3JtYXR0ZWR9",
		PreferredFormat: "html",
	})
	if value == nil || value.PreferredFormat != "Html" {
		t.Fatalf("valid rich text was rejected: %#v", value)
	}
	entry := model.Entry{ID: "rich", Text: "formatted"}
	setRichText(&entry, value, 123)
	exported := exportEntry(entry)
	if exported.RichText == nil || exported.RichText.HTMLFragment != "<b>formatted</b>" || exported.RichTextUpdatedUnixMs != 123 {
		t.Fatalf("rich text did not round trip: %#v", exported)
	}
	clearRichText(&entry, 456)
	exported = exportEntry(entry)
	if exported.RichText != nil || exported.RichTextUpdatedUnixMs != 0 {
		t.Fatalf("cleared rich text remained visible: %#v", exported)
	}
	var updated int64
	if err := json.Unmarshal(entry.Extra["RichTextUpdatedUnixMs"], &updated); err != nil || updated != 456 {
		t.Fatalf("clear timestamp was not retained: %d, %v", updated, err)
	}
	tooLarge := normalizeRichText(&richTextJSON{HTMLFragment: strings.Repeat("x", maxRichHTMLBytes+1)})
	if tooLarge != nil {
		t.Fatal("oversized rich text was accepted")
	}
}

func newTestSession(t *testing.T, dir string) *session {
	t.Helper()
	return &session{
		configPath:      filepath.Join(dir, "config.toml"),
		legacyCachePath: filepath.Join(dir, "gui-cache.clipdb"),
		localDBPath:     filepath.Join(dir, "local", localstore.CanonicalFileName),
		cfg:             config.Default(),
	}
}

func TestConfiguredSessionMutationRoundTrip(t *testing.T) {
	dir := t.TempDir()
	s := newTestSession(t, dir)

	configured, err := s.configure(json.RawMessage(`{"storage_mode":"local","password":"history-pass","machine":"Linux test","remember":true}`))
	if err != nil {
		t.Fatalf("configure: %v", err)
	}
	if configured == nil || s.store == nil {
		t.Fatal("configured session was not activated")
	}
	reconfigured, err := s.configure(json.RawMessage(`{"storage_mode":"local","password":"","machine":"Saved Linux device","remember":true}`))
	if err != nil {
		t.Fatalf("reconfigure retaining password: %v", err)
	}
	if reconfigured == nil || s.cfg.Machine != "Saved Linux device" {
		t.Fatalf("saved device name was not retained: %#v", reconfigured)
	}
	if password, ok, passwordErr := s.cfg.ResolvedPassword(); passwordErr != nil || !ok || password != "history-pass" {
		t.Fatalf("saved password was not retained: password=%q ok=%v err=%v", password, ok, passwordErr)
	}

	created, err := s.put(json.RawMessage(`{"text":"private text","name":"Example","group":"Tests","pinned":false,"is_template":true,"duplicate":"move","rich_text":{"html_fragment":"<b>private text</b>","rtf_base64":"e1xccnRmMSBwcml2YXRlIHRleHR9","preferred_format":"Html"}}`))
	if err != nil {
		t.Fatalf("put: %v", err)
	}
	blob, err := os.ReadFile(s.localDBPath)
	if err != nil {
		t.Fatalf("read local db: %v", err)
	}
	if bytes.Contains(blob, []byte("private text")) {
		t.Fatal("encrypted local db contains plaintext")
	}
	if len(s.database.Entries) != 1 || !s.database.Entries[0].IsTemplate {
		t.Fatalf("entry was not stored as template: %#v", created)
	}
	if rich, _ := richTextFromEntry(s.database.Entries[0]); rich == nil || rich.HTMLFragment != "<b>private text</b>" {
		t.Fatalf("rich text was not stored: %#v", rich)
	}
	refreshed, err := s.refresh(false)
	if err != nil {
		t.Fatalf("refresh unchanged revision: %v", err)
	}
	if refreshed.(map[string]any)["offline"].(bool) {
		t.Fatal("local refresh reported offline=true")
	}
	id := s.database.Entries[0].ID

	_, err = s.update(json.RawMessage(`{"id":"` + id + `","text":"changed","name":"Renamed","group":"Tests","pinned":true,"is_template":false}`))
	if err != nil {
		t.Fatalf("update: %v", err)
	}
	if s.database.Entries[0].Name != "Renamed" || !s.database.Entries[0].Pinned {
		t.Fatal("entry update did not persist")
	}
	if rich, updated := richTextFromEntry(s.database.Entries[0]); rich != nil || updated != 0 {
		t.Fatalf("edited text retained stale formatting: rich=%#v updated=%d", rich, updated)
	}
	var richClearedAt int64
	if err := json.Unmarshal(s.database.Entries[0].Extra["RichTextUpdatedUnixMs"], &richClearedAt); err != nil || richClearedAt == 0 {
		t.Fatalf("edited text did not retain a rich-text clear timestamp: %d, %v", richClearedAt, err)
	}
	if _, err = s.delete(json.RawMessage(`{"id":"` + id + `"}`)); err == nil {
		t.Fatal("pinned deletion was allowed")
	}
	if _, err = s.pin(json.RawMessage(`{"id":"` + id + `","pinned":false}`)); err != nil {
		t.Fatalf("unpin: %v", err)
	}
	if _, err = s.delete(json.RawMessage(`{"id":"` + id + `"}`)); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if len(s.database.Entries) != 0 || len(s.database.Deleted) != 1 {
		t.Fatal("deletion tombstone was not persisted")
	}

	if _, err = s.put(json.RawMessage(`{"text":"bulk one","name":"One","group":"","pinned":false,"is_template":false,"duplicate":"move"}`)); err != nil {
		t.Fatalf("put first bulk entry: %v", err)
	}
	if _, err = s.put(json.RawMessage(`{"text":"bulk two","name":"Two","group":"","pinned":false,"is_template":false,"duplicate":"move"}`)); err != nil {
		t.Fatalf("put second bulk entry: %v", err)
	}
	if len(s.database.Entries) != 2 {
		t.Fatalf("bulk entries = %d", len(s.database.Entries))
	}
	firstID, secondID := s.database.Entries[0].ID, s.database.Entries[1].ID
	updates, _ := json.Marshal(map[string]any{"entries": []map[string]any{
		{"id": firstID, "text": "bulk one changed", "name": "One", "group": "Bulk", "pinned": false, "is_template": false},
		{"id": secondID, "text": "bulk two changed", "name": "Two", "group": "Bulk", "pinned": false, "is_template": true},
	}})
	if _, err = s.updateMany(updates); err != nil {
		t.Fatalf("update many: %v", err)
	}
	if s.database.Entries[0].Group != "Bulk" || s.database.Entries[1].Group != "Bulk" || !s.database.Entries[1].IsTemplate {
		t.Fatalf("bulk update did not persist: %#v", s.database.Entries)
	}
	ids, _ := json.Marshal(map[string]any{"ids": []string{firstID, secondID}, "pinned": true})
	if _, err = s.pinMany(ids); err != nil {
		t.Fatalf("pin many: %v", err)
	}
	deleteIDs, _ := json.Marshal(map[string]any{"ids": []string{firstID, secondID}})
	if _, err = s.deleteMany(deleteIDs); err == nil {
		t.Fatal("bulk deletion allowed pinned entries")
	}
	unpinIDs, _ := json.Marshal(map[string]any{"ids": []string{firstID, secondID}, "pinned": false})
	if _, err = s.pinMany(unpinIDs); err != nil {
		t.Fatalf("unpin many: %v", err)
	}
	if _, err = s.touchMany(deleteIDs); err != nil {
		t.Fatalf("touch many: %v", err)
	}
	if _, err = s.deleteMany(deleteIDs); err != nil {
		t.Fatalf("delete many: %v", err)
	}
	if len(s.database.Entries) != 0 || len(s.database.Deleted) != 3 {
		t.Fatalf("bulk deletion result: entries=%d tombstones=%d", len(s.database.Entries), len(s.database.Deleted))
	}

	if _, err = s.put(json.RawMessage(`{"text":"Alpha","name":"","group":"","pinned":false,"is_template":false,"duplicate":"keep"}`)); err != nil {
		t.Fatalf("put ClipMerge base: %v", err)
	}
	baseID := s.database.Entries[0].ID
	if _, err = s.put(json.RawMessage(`{"text":"Beta","name":"","group":"","pinned":false,"is_template":false,"duplicate":"keep"}`)); err != nil {
		t.Fatalf("put ClipMerge partial: %v", err)
	}
	mergeRequest, _ := json.Marshal(map[string]string{
		"base_id": baseID, "base_text": "Alpha", "first_id": "", "first_text": "Beta", "text": "Alpha\nBeta",
	})
	if _, err = s.mergeCapture(mergeRequest); err != nil {
		t.Fatalf("merge capture with pending partial ID: %v", err)
	}
	if len(s.database.Entries) != 1 || s.database.Entries[0].Text != "Alpha\nBeta" {
		t.Fatalf("ClipMerge result = %#v", s.database.Entries)
	}
}

func TestLocalPasswordlessSessionDefaultsAndRekey(t *testing.T) {
	dir := t.TempDir()
	s := newTestSession(t, dir)
	s.loadConfiguration()
	if s.store == nil {
		t.Fatal("fresh installation should activate in passwordless local mode without requiring configure")
	}
	if _, err := s.put(json.RawMessage(`{"text":"passwordless item","duplicate":"move"}`)); err != nil {
		t.Fatalf("passwordless put: %v", err)
	}

	// Rekey from passwordless -> passworded -> passwordless.
	if _, err := s.configure(json.RawMessage(`{"storage_mode":"local","password":"secret","remember":false}`)); err != nil {
		t.Fatalf("set password: %v", err)
	}
	encryptedBlob, err := os.ReadFile(s.localDBPath)
	if err != nil {
		t.Fatalf("read encrypted db: %v", err)
	}
	if !clipdb.IsEncrypted(encryptedBlob) {
		t.Fatal("database should be encrypted after setting password")
	}

	reloaded := newTestSession(t, dir)
	reloaded.loadConfiguration()
	if reloaded.store != nil {
		t.Fatal("passworded session with remember=false should wait for unlock")
	}
	if _, err := reloaded.handle("unlock", json.RawMessage(`{"password":"secret","remember":false}`)); err != nil {
		t.Fatalf("unlock: %v", err)
	}
	if len(reloaded.database.Entries) != 1 || reloaded.database.Entries[0].Text != "passwordless item" {
		t.Fatalf("unexpected entries after unlock: %#v", reloaded.database.Entries)
	}

	if _, err := reloaded.configure(json.RawMessage(`{"storage_mode":"local","clear_password":true}`)); err != nil {
		t.Fatalf("clear password: %v", err)
	}
	plainBlob, err := os.ReadFile(s.localDBPath)
	if err != nil {
		t.Fatalf("read cleared db: %v", err)
	}
	if clipdb.IsEncrypted(plainBlob) {
		t.Fatal("database should be unencrypted after clear_password=true")
	}
}

func TestSharedFolderConcurrentMutationMerge(t *testing.T) {
	dir := t.TempDir()
	sharedDir := filepath.Join(dir, "shared")
	if err := os.MkdirAll(sharedDir, 0o700); err != nil {
		t.Fatalf("mkdir shared: %v", err)
	}

	s1 := newTestSession(t, filepath.Join(dir, "pc1"))
	s2 := newTestSession(t, filepath.Join(dir, "pc2"))
	cfgPayload, _ := json.Marshal(map[string]any{
		"storage_mode":  "shared_folder",
		"shared_folder": sharedDir,
		"password":      "lan-pass",
		"machine":       "pc1",
		"remember":      true,
	})
	if _, err := s1.configure(cfgPayload); err != nil {
		t.Fatalf("s1 configure: %v", err)
	}
	cfgPayload2, _ := json.Marshal(map[string]any{
		"storage_mode":  "shared_folder",
		"shared_folder": sharedDir,
		"password":      "lan-pass",
		"machine":       "pc2",
		"remember":      true,
	})
	if _, err := s2.configure(cfgPayload2); err != nil {
		t.Fatalf("s2 configure: %v", err)
	}

	if _, err := s1.put(json.RawMessage(`{"text":"from pc1","duplicate":"move"}`)); err != nil {
		t.Fatalf("s1 put: %v", err)
	}
	if _, err := s2.put(json.RawMessage(`{"text":"from pc2","duplicate":"move"}`)); err != nil {
		t.Fatalf("s2 put: %v", err)
	}
	if len(s2.database.Entries) != 2 {
		t.Fatalf("s2 should keep s1 entry via disk reload+merge, got %#v", s2.database.Entries)
	}
}

func TestLegacyServerConfigAndGuiCacheMigration(t *testing.T) {
	dir := t.TempDir()
	s := newTestSession(t, dir)

	protected, err := config.ProtectForConfig("legacy-pass")
	if err != nil {
		t.Fatalf("protect legacy password: %v", err)
	}
	legacyTOML := fmt.Sprintf(`storage_mode = "server"
server = "https://clipman.example.com"
token = "legacy-secret-token"
machine = "Old Desktop"
password_mode = "config"
password_protected = %q
`, protected)
	if err := os.WriteFile(s.configPath, []byte(legacyTOML), 0o600); err != nil {
		t.Fatalf("write legacy config: %v", err)
	}
	db := model.NewDatabase(time.Now().UnixMilli())
	db.Entries = append(db.Entries, model.Entry{
		ID:            "legacy-1",
		Text:          "preserved server history entry",
		SourceMachine: "Old Desktop",
		CreatedUnixMs: 1000,
	})
	cacheBlob, err := clipdb.Encode(db, "legacy-pass", nil)
	if err != nil {
		t.Fatalf("encode legacy gui cache: %v", err)
	}
	if err := os.WriteFile(s.legacyCachePath, cacheBlob, 0o600); err != nil {
		t.Fatalf("write legacy gui cache: %v", err)
	}

	s.loadConfiguration()
	if !s.migratedFromServer {
		t.Fatal("expected migratedFromServer=true")
	}
	if s.store == nil {
		t.Fatal("expected downgraded session to unlock legacy gui-cache with saved password")
	}
	if len(s.database.Entries) != 1 || s.database.Entries[0].Text != "preserved server history entry" {
		t.Fatalf("legacy cache entries lost during migration: %#v", s.database.Entries)
	}
	if _, err := os.Stat(s.legacyCachePath); err != nil {
		t.Fatalf("legacy gui-cache.clipdb must not be deleted during migration: %v", err)
	}
	rewrittenConfig, err := os.ReadFile(s.configPath)
	if err != nil {
		t.Fatalf("read migrated config: %v", err)
	}
	if strings.Contains(string(rewrittenConfig), "token") || strings.Contains(string(rewrittenConfig), "clipman.example.com") {
		t.Fatalf("migrated config should strip legacy server fields: %s", string(rewrittenConfig))
	}
}
