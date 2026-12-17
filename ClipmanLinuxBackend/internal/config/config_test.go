package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/clipdb"
)

func TestLoadRejectsMalformedQuotedString(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	if err := os.WriteFile(path, []byte("storage_mode = not-quoted\n"), 0600); err != nil {
		t.Fatal(err)
	}
	_, err := Load(path)
	if err == nil || !strings.Contains(err.Error(), "strings must be quoted") {
		t.Fatalf("Load error = %v", err)
	}
}

func TestSaveLoadRoundTrip(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	want := Default()
	want.StorageMode = StorageModeSharedFolder
	want.SharedFolder = "/mnt/nas/paxclip"
	want.Machine = "Terminal"
	want.PinnedFirst = true
	want.PasswordMode = "prompt"
	if err := Save(path, want); err != nil {
		t.Fatal(err)
	}
	got, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	if got.StorageMode != want.StorageMode || got.SharedFolder != want.SharedFolder || got.Machine != want.Machine || !got.PinnedFirst || got.PasswordMode != want.PasswordMode {
		t.Fatalf("round trip mismatch: %#v", got)
	}
}

func TestLoadDowngradesLegacyServerConfigToLocalWithoutError(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	content := strings.Join([]string{
		`server = "https://legacy.example.com:54321"`,
		`token = "legacy-secret-token"`,
		`ca_cert_pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----"`,
		`ca_host = "legacy.example.com"`,
		`machine = "Workstation"`,
		`renderer = "line"`,
		`default_kind = "history"`,
		`password_mode = "prompt"`,
	}, "\n") + "\n"
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	got, err := Load(path)
	if err != nil {
		t.Fatalf("legacy config should load cleanly, got error: %v", err)
	}
	if !got.MigratedFromServer {
		t.Fatal("expected MigratedFromServer = true for legacy server config")
	}
	if got.StorageMode != StorageModeLocal {
		t.Fatalf("StorageMode = %q, want %q", got.StorageMode, StorageModeLocal)
	}
	if got.Machine != "Workstation" || got.PasswordMode != "prompt" {
		t.Fatalf("preserved fields mismatch: %#v", got)
	}

	if err := Save(path, got); err != nil {
		t.Fatal(err)
	}
	savedBytes, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	saved := string(savedBytes)
	for _, legacyKey := range []string{"server =", "token =", "ca_cert_pem", "ca_host"} {
		if strings.Contains(saved, legacyKey) {
			t.Fatalf("saved config should not retain legacy key %q:\n%s", legacyKey, saved)
		}
	}
}

func TestLoadRejectsUnsafeLimit(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	content := "renderer = \"line\"\ndefault_kind = \"history\"\npassword_mode = \"none\"\n[limits]\nmax_blob_bytes = -1\n"
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	_, err := Load(path)
	if err == nil || !strings.Contains(err.Error(), "max_blob_bytes") {
		t.Fatalf("Load error = %v", err)
	}
}

func TestLoadMigratesLegacyClientContainerLimit(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config.toml")
	content := "renderer = \"line\"\ndefault_kind = \"history\"\npassword_mode = \"none\"\n[limits]\nmax_blob_bytes = 67108864\n"
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	value, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	if value.Limits.MaxBlobBytes != clipdb.DefaultMaxBlobBytes {
		t.Fatalf("legacy client limit was not migrated: %d", value.Limits.MaxBlobBytes)
	}
}

func TestLoadRejectsUnknownKeyAndSection(t *testing.T) {
	for name, content := range map[string]string{
		"key":     "renderer = \"line\"\ndefault_kind = \"history\"\npassword_mode = \"none\"\nunknown = \"value\"\n",
		"section": "renderer = \"line\"\ndefault_kind = \"history\"\npassword_mode = \"none\"\n[future]\nvalue = 1\n",
	} {
		t.Run(name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "config.toml")
			if err := os.WriteFile(path, []byte(content), 0600); err != nil {
				t.Fatal(err)
			}
			if _, err := Load(path); err == nil {
				t.Fatal("expected unknown configuration data to be rejected")
			}
		})
	}
}

func TestValidateAcceptsPasswordlessNoneAndRejectsInvalidModes(t *testing.T) {
	noneCfg := Default()
	if err := Validate(noneCfg); err != nil {
		t.Fatalf("default passwordless local config rejected: %v", err)
	}

	for name, mutate := range map[string]func(*Config){
		"tui":              func(value *Config) { value.Renderer = "tui" },
		"keyring":          func(value *Config) { value.PasswordMode = "keyring" },
		"bad storage mode": func(value *Config) { value.StorageMode = "server" },
		"missing folder":   func(value *Config) { value.StorageMode = StorageModeSharedFolder; value.SharedFolder = "" },
		"ambiguous password": func(value *Config) {
			value.PasswordMode = "config"
			value.Password = "one"
			value.PasswordProtected = "two"
		},
	} {
		t.Run(name, func(t *testing.T) {
			value := Default()
			mutate(&value)
			if err := Validate(value); err == nil {
				t.Fatal("expected invalid configuration to be rejected")
			}
		})
	}
}
