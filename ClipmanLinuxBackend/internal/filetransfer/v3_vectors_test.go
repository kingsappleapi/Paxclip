package filetransfer

import (
	"bytes"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"os"
	"strconv"
	"strings"
	"testing"
)

// These tests read the same vectors the Windows client and the frozen contract use, so a Go client
// cannot quietly drift from docs/file-transfer/12-file-transfer-3-contract-freeze.md.

func readVectorFile(t *testing.T, name string) map[string]interface{} {
	t.Helper()
	path := vectorFile(t, name)
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("could not read %s: %v", name, err)
	}
	var doc map[string]interface{}
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatalf("%s is not valid JSON: %v", name, err)
	}
	return doc
}

func asMap(t *testing.T, value interface{}, what string) map[string]interface{} {
	t.Helper()
	mapped, ok := value.(map[string]interface{})
	if !ok {
		t.Fatalf("%s must be an object", what)
	}
	return mapped
}

func asSlice(t *testing.T, value interface{}, what string) []interface{} {
	t.Helper()
	items, ok := value.([]interface{})
	if !ok {
		t.Fatalf("%s must be an array", what)
	}
	return items
}

func asString(t *testing.T, value interface{}, what string) string {
	t.Helper()
	text, ok := value.(string)
	if !ok {
		t.Fatalf("%s must be a string", what)
	}
	return text
}

func hexBytes(t *testing.T, value string) []byte {
	t.Helper()
	raw, err := hex.DecodeString(value)
	if err != nil {
		t.Fatalf("not hexadecimal: %v", err)
	}
	return raw
}

func ecdhKey(t *testing.T, entry map[string]interface{}) *ecdh.PrivateKey {
	t.Helper()
	scalar := hexBytes(t, asString(t, entry["d"], "d"))
	private, err := ecdh.P256().NewPrivateKey(scalar)
	if err != nil {
		t.Fatalf("the pinned private key is not valid: %v", err)
	}
	x := asString(t, entry["x"], "x")
	y := asString(t, entry["y"], "y")
	pub := private.PublicKey().Bytes()
	if hex.EncodeToString(pub[1:33]) != x || hex.EncodeToString(pub[33:]) != y {
		t.Fatalf("the pinned public coordinates do not match the private scalar")
	}
	return private
}

// TestV3MetaVectors checks the announced metadata rules both clients share: field ranges, the
// canonical digest and the refusal reasons.
func TestV3MetaVectors(t *testing.T) {
	doc := readVectorFile(t, "v3-meta-cases.json")
	now := int64(0)
	switch value := doc["now_unix_ms"].(type) {
	case float64:
		now = int64(value)
	case json.Number:
		parsed, err := value.Int64()
		if err != nil {
			t.Fatalf("now_unix_ms is not a number: %v", err)
		}
		now = parsed
	}
	digestNode := asMap(t, doc["digest"], "digest")
	lineFormat := asString(t, digestNode["line"], "digest line")
	if !strings.Contains(lineFormat, "relative_name") {
		t.Fatalf("the digest line format must name relative_name: %s", lineFormat)
	}
	for _, raw := range asSlice(t, doc["cases"], "cases") {
		item := asMap(t, raw, "case")
		meta := asMap(t, item["meta"], "meta")
		expect := asMap(t, item["expect"], "expect")
		name := asString(t, item["name"], "name")

		computed := v3MetaDigest(t, meta)
		announced := asString(t, meta["meta_digest"], "meta_digest")
		wantOK := expect["ok"].(bool)
		wantReason := asString(t, expect["reason"], "reason")
		if !wantOK && wantReason == "meta_digest_mismatch" {
			if computed == announced {
				t.Fatalf("%s: the tampered digest was recomputed to the same value", name)
			}
			continue
		}
		if computed != announced {
			t.Fatalf("%s: the digest line format disagrees (got %s, vector says %s)", name, computed, announced)
		}
		reason := v3MetaReason(t, meta, now)
		if wantOK && reason != "" {
			t.Fatalf("%s: the vector expects acceptance but got %s", name, reason)
		}
		if !wantOK && reason != wantReason {
			t.Fatalf("%s: expected %s but got %s", name, wantReason, reason)
		}
	}
}

// v3MetaDigest builds the canonical line table exactly as the contract describes it.
func v3MetaDigest(t *testing.T, meta map[string]interface{}) string {
	t.Helper()
	files := asSlice(t, meta["files"], "files")
	lines := make([]string, 0, len(files))
	for index, raw := range files {
		file := asMap(t, raw, "file")
		lines = append(lines, strings.Join([]string{
			strconv.Itoa(index),
			asString(t, file["relative_name"], "relative_name"),
			asString(t, file["extension"], "extension"),
			asString(t, file["mime_type"], "mime_type"),
			formatInt(file["size"]),
			formatInt(file["modified_unix_ms"]),
			asString(t, file["sha256"], "sha256"),
		}, "\u001f"))
	}
	sum := sha256.Sum256([]byte(strings.Join(lines, "\n")))
	return hex.EncodeToString(sum[:])
}

func formatInt(value interface{}) string {
	switch typed := value.(type) {
	case float64:
		return strconv.FormatInt(int64(typed), 10)
	case json.Number:
		return typed.String()
	}
	return "0"
}

// v3MetaReason returns the first refusal reason in the frozen validation order, or "" when the
// announcement is acceptable.
func v3MetaReason(t *testing.T, meta map[string]interface{}, nowUnixMs int64) string {
	t.Helper()
	if asString(t, meta["protocol"], "protocol") != "file-transfer/3" {
		return "wrong_protocol"
	}
	clipID := asString(t, meta["clip_id"], "clip_id")
	if len(clipID) != 32 {
		return "clip_id_invalid"
	}
	mode := asString(t, meta["transfer_mode"], "transfer_mode")
	if mode != "auto_cache" && mode != "on_demand" && mode != "manual" {
		return "mode_unknown"
	}
	expires := int64(meta["expires_unix_ms"].(float64))
	if expires > 0 && nowUnixMs >= expires {
		return "clip_expired"
	}
	files := asSlice(t, meta["files"], "files")
	if len(files) == 0 {
		return "files_empty"
	}
	if len(files) > 20000 {
		return "too_many_files"
	}
	if int(meta["total_files"].(float64)) != len(files) {
		return "files_mismatch"
	}
	totalBytes := int64(meta["total_bytes"].(float64))
	if totalBytes < 0 {
		return "bytes_invalid"
	}
	if int64(meta["chunk_size"].(float64)) < MinimumChunkSize || int64(meta["chunk_size"].(float64)) > MaximumChunkSize {
		return "chunk_size_invalid"
	}
	sum := int64(0)
	for index, raw := range files {
		file := asMap(t, raw, "file")
		if int(file["entry_index"].(float64)) != index {
			return "duplicate_entry_index"
		}
		name := asString(t, file["relative_name"], "relative_name")
		if strings.ContainsAny(name, "/\\:") {
			return "name_not_flat"
		}
		if strings.TrimSpace(name) != name || strings.HasSuffix(name, ".") || reservedWindowsName(name) {
			return "reserved_name"
		}
		extension := asString(t, file["extension"], "extension")
		if extension != extensionOf(name) {
			return "extension_mismatch"
		}
		size := int64(file["size"].(float64))
		if size < 0 {
			return "size_invalid"
		}
		digest := asString(t, file["sha256"], "sha256")
		if digest != "" && len(digest) != 64 {
			return "sha_invalid"
		}
		if mode == "auto_cache" && digest == "" {
			return "sha_missing"
		}
		sum += size
	}
	if sum != totalBytes {
		return "bytes_mismatch"
	}
	return ""
}

func extensionOf(name string) string {
	dot := strings.LastIndex(name, ".")
	if dot <= 0 || dot == len(name)-1 {
		return ""
	}
	return strings.ToLower(name[dot:])
}

func reservedWindowsName(name string) bool {
	base := strings.ToUpper(strings.TrimSuffix(name, extensionOf(name)))
	switch base {
	case "CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9":
		return true
	}
	return false
}

// TestFilterVectors checks the pre-transfer filter order and the size policy.
func TestFilterVectors(t *testing.T) {
	doc := readVectorFile(t, "filter-cases.json")
	defaults := asMap(t, doc["defaults"], "defaults")
	for _, rawGroup := range asSlice(t, doc["cases"], "cases") {
		group := asMap(t, rawGroup, "group")
		mode := asString(t, group["rules"], "rules")
		policyMode := asString(t, defaults["auto_cache_mode"], "auto_cache_mode")
		if mode == "types" {
			policyMode = "types"
		}
		if mode == "off" {
			policyMode = "off"
		}
		for _, rawCase := range asSlice(t, group["cases"], "group cases") {
			item := asMap(t, rawCase, "case")
			probe := asMap(t, item["input"], "input")
			expect := asMap(t, item["expect"], "expect")
			name := asString(t, item["name"], "name")
			skipped, decision := filterDecision(t, defaults, policyMode, probe)
			if skipped != expect["skipped"].(bool) {
				t.Fatalf("%s: the skip decision disagrees with the vector", name)
			}
			if decision != asString(t, expect["reason"], "reason") {
				t.Fatalf("%s: expected %s but got %s", name, asString(t, expect["reason"], "reason"), decision)
			}
		}
	}
}

func filterDecision(t *testing.T, defaults map[string]interface{}, mode string, probe map[string]interface{}) (bool, string) {
	t.Helper()
	if probe["is_directory"].(bool) {
		return true, "skip_folder"
	}
	if probe["reparse_point"].(bool) {
		return true, "skip_reparse"
	}
	if probe["device_file"].(bool) {
		return true, "skip_special"
	}
	if defaults["skip_hidden"].(bool) && probe["hidden"].(bool) {
		return true, "skip_hidden"
	}
	if defaults["skip_system"].(bool) && probe["system"].(bool) {
		return true, "skip_system"
	}
	full := asString(t, probe["full_path"], "full_path")
	for _, raw := range asSlice(t, defaults["excluded_directories"], "excluded_directories") {
		folder := strings.TrimRight(asString(t, raw, "folder"), "\\/")
		if strings.EqualFold(full, folder) || strings.HasPrefix(strings.ToLower(full), strings.ToLower(folder)+"\\") {
			return true, "skip_excluded_directory"
		}
	}
	application := strings.TrimSuffix(strings.ToLower(asString(t, probe["application"], "application")), ".exe")
	for _, raw := range asSlice(t, defaults["excluded_applications"], "excluded_applications") {
		candidate := strings.TrimSuffix(strings.ToLower(asString(t, raw, "app")), ".exe")
		if candidate == application {
			return true, "skip_source_app"
		}
	}
	extension := extensionOf(asString(t, probe["name"], "name"))
	for _, raw := range asSlice(t, defaults["blocked_extensions"], "blocked_extensions") {
		if strings.EqualFold(asString(t, raw, "extension"), extension) {
			return true, "skip_extension"
		}
	}
	threshold := int64(defaults["auto_cache_max_bytes"].(float64))
	size := int64(probe["size"].(float64))
	if mode == "off" {
		return false, "on_demand_policy_off"
	}
	if size > threshold {
		return false, "on_demand_large"
	}
	if mode == "types" {
		allowed := false
		kind := fileKind(extension)
		for _, raw := range asSlice(t, defaults["auto_cache_kinds"], "auto_cache_kinds") {
			if asString(t, raw, "kind") == kind {
				allowed = true
			}
		}
		if !allowed {
			return false, "on_demand_type"
		}
		return false, "auto_cache_type"
	}
	return false, "auto_cache_small"
}

func fileKind(extension string) string {
	switch extension {
	case ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".md", ".rtf":
		return "document"
	case ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".heic", ".svg":
		return "image"
	case ".mp3", ".wav", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wma":
		return "audio"
	}
	return "other"
}

// TestPairProofVectors checks the pairing ECDH + HMAC-SHA256 proof contract against pair-proof-cases.json.
func TestPairProofVectors(t *testing.T) {
	doc := readVectorFile(t, "pair-proof-cases.json")
	domain := asString(t, doc["domain"], "domain")
	keys := asMap(t, doc["keys"], "keys")
	client := ecdhKey(t, asMap(t, keys["client"], "client key"))
	server := ecdhKey(t, asMap(t, keys["server"], "server key"))

	rawZClient, err := client.ECDH(server.PublicKey())
	if err != nil {
		t.Fatalf("client ECDH failed: %v", err)
	}
	rawZServer, err := server.ECDH(client.PublicKey())
	if err != nil {
		t.Fatalf("server ECDH failed: %v", err)
	}
	if !bytes.Equal(rawZClient, rawZServer) {
		t.Fatal("both sides of pairing ECDH must compute the same raw secret")
	}
	if hex.EncodeToString(rawZClient) != asString(t, doc["raw_z_hex"], "raw_z_hex") {
		t.Fatalf("raw_z_hex disagrees with ECDH output: %x", rawZClient)
	}

	keyMaterial := append(append([]byte{}, rawZClient...), []byte(domain)...)
	pairingKey := sha256.Sum256(keyMaterial)
	if hex.EncodeToString(pairingKey[:]) != asString(t, doc["pairing_key_hex"], "pairing_key_hex") {
		t.Fatalf("pairing_key_hex disagrees with SHA256(rawZ || domain): %x", pairingKey)
	}

	cases := asSlice(t, doc["cases"], "cases")
	if len(cases) != 4 {
		t.Fatalf("expected 4 pairing proof cases, got %d", len(cases))
	}
	for _, raw := range cases {
		item := asMap(t, raw, "case")
		name := asString(t, item["name"], "name")
		role := asString(t, item["role"], "role")
		code := asString(t, item["code"], "code")
		clientPin := asString(t, item["client_pin"], "client_pin")
		serverPin := asString(t, item["server_pin"], "server_pin")
		expected := asString(t, item["proof"], "proof")

		binding := domain + "|" + role + "|" + code + "|" + clientPin + "|" + serverPin
		mac := hmac.New(sha256.New, pairingKey[:])
		mac.Write([]byte(binding))
		computed := base64.StdEncoding.EncodeToString(mac.Sum(nil))
		if computed != expected {
			t.Fatalf("%s: HMAC proof disagrees (got %s, want %s)", name, computed, expected)
		}

		fromPkg := DerivePairingProof(role, code, clientPin, serverPin, rawZClient)
		if fromPkg != expected {
			t.Fatalf("%s: DerivePairingProof disagrees (got %s, want %s)", name, fromPkg, expected)
		}
		if !VerifyPairingProof(expected, fromPkg) {
			t.Fatalf("%s: VerifyPairingProof must accept exact match", name)
		}
		tampered := "A" + expected[1:]
		if expected[0] == 'A' {
			tampered = "B" + expected[1:]
		}
		if VerifyPairingProof(expected, tampered) {
			t.Fatalf("%s: VerifyPairingProof must reject tampered proof", name)
		}
	}
}