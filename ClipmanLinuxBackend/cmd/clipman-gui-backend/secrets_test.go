package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/config"
)

func TestSecretsStayEncryptedAndRequireHistoryPasswordForListing(t *testing.T) {
	directory := t.TempDir()
	s := &session{
		configPath: filepath.Join(directory, "settings.json"),
		cfg:        config.Config{Machine: "Fedora Test"},
		password:   "history-secret",
	}
	put, _ := json.Marshal(map[string]string{"name": "Router", "value": "not-for-history"})
	value, err := s.putSecret(put)
	if err != nil {
		t.Fatal(err)
	}
	id := value.(map[string]any)["id"].(string)
	blob, err := os.ReadFile(s.secretPath())
	if err != nil || !bytes.HasPrefix(blob, []byte("CLIPDB3")) || bytes.Contains(blob, []byte("not-for-history")) {
		t.Fatalf("secret file was not encrypted safely: %v", err)
	}
	wrong, _ := json.Marshal(map[string]string{"password": "wrong"})
	if _, err := s.listSecrets(wrong); err == nil {
		t.Fatal("secret names were listed with the wrong history password")
	}
	correct, _ := json.Marshal(map[string]string{"password": "history-secret"})
	listed, err := s.listSecrets(correct)
	if err != nil || len(listed.(map[string]any)["secrets"].([]secretJSON)) != 1 {
		t.Fatalf("secret list failed: %v %#v", err, listed)
	}
	get, _ := json.Marshal(map[string]string{"id": id})
	secret, err := s.getSecret(get)
	if err != nil || secret.(map[string]string)["value"] != "not-for-history" {
		t.Fatalf("secret retrieval failed: %v %#v", err, secret)
	}
	wrongGet, _ := json.Marshal(map[string]string{"id": id, "password": "wrong"})
	if _, err := s.getSecret(wrongGet); err == nil {
		t.Fatal("secret retrieval accepted a wrong password")
	}
}

func TestSecretsRejectEmptyHistoryPassword(t *testing.T) {
	directory := t.TempDir()
	s := &session{
		configPath: filepath.Join(directory, "settings.json"),
		cfg:        config.Config{Machine: "Fedora Test"},
		password:   "",
	}
	put, _ := json.Marshal(map[string]string{"name": "Router", "value": "must-not-be-plaintext"})
	if _, err := s.putSecret(put); err == nil {
		t.Fatal("putSecret allowed saving a secret without a history password")
	}
	if _, err := os.Stat(s.secretPath()); !os.IsNotExist(err) {
		t.Fatalf("secret file must not be created without a password, err=%v", err)
	}
	if _, err := s.listSecrets(json.RawMessage(`{"password":""}`)); err == nil {
		t.Fatal("listSecrets allowed empty history password")
	}
	if _, err := s.getSecret(json.RawMessage(`{"id":"any"}`)); err == nil {
		t.Fatal("getSecret allowed empty history password")
	}
	if _, err := s.deleteSecret(json.RawMessage(`{"id":"any"}`)); err == nil {
		t.Fatal("deleteSecret allowed empty history password")
	}
}
