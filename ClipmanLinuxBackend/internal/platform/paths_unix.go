//go:build !windows

package platform

import (
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

const keyringPrefix = "keyring:v1:"

func defaultConfigDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".clipvault"), nil
}

func defaultDataDir() (string, error) {
	if value := os.Getenv("XDG_DATA_HOME"); value != "" {
		abs, err := filepath.Abs(value)
		if err != nil {
			return "", err
		}
		return filepath.Join(abs, "paxclip"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".local", "share", "paxclip"), nil
}
func hardenDirectory(path string) error {
	if err := validateOwner(path, true); err != nil {
		return err
	}
	return os.Chmod(path, 0700)
}
func hardenFile(path string) error               { return os.Chmod(path, 0600) }
func validatePrivateDirectory(path string) error { return validateOwner(path, true) }
func validatePrivate(path string) error {
	if err := validateOwner(filepath.Dir(path), true); err != nil {
		return err
	}
	if err := validateOwner(path, false); err != nil {
		return err
	}
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("refusing symlinked protected file %s", path)
	}
	if info.Mode().Perm()&0077 != 0 {
		return fmt.Errorf("protected file %s is accessible by other users; run chmod 600", path)
	}
	return nil
}

func validateOwner(path string, directory bool) error {
	abs, err := filepath.Abs(path)
	if err != nil {
		return err
	}
	if err := rejectUnsafeSymlinkComponents(abs); err != nil {
		return err
	}
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if info.Mode()&os.ModeSymlink != 0 {
		return fmt.Errorf("refusing symlinked protected path %s", path)
	}
	if directory && !info.IsDir() {
		return fmt.Errorf("protected directory path is not a directory: %s", path)
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok || int(stat.Uid) != os.Geteuid() {
		return fmt.Errorf("protected path is not owned by the current user: %s", path)
	}
	return nil
}

func rejectUnsafeSymlinkComponents(path string) error {
	volume := filepath.VolumeName(path)
	current := volume + string(os.PathSeparator)
	relative := strings.TrimPrefix(path, current)
	parts := strings.Split(relative, string(os.PathSeparator))
	for index, part := range parts {
		if part == "" {
			continue
		}
		parent := current
		current = filepath.Join(current, part)
		info, err := os.Lstat(current)
		if err != nil {
			return err
		}
		if info.Mode()&os.ModeSymlink == 0 {
			continue
		}
		if index == len(parts)-1 || !trustedSystemSymlinkParent(parent) {
			return fmt.Errorf("refusing protected path containing an untrusted symlink: %s", path)
		}
	}
	return nil
}

func trustedSystemSymlinkParent(path string) bool {
	info, err := os.Stat(path)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0022 != 0 {
		return false
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == 0
}
func replaceFile(temp, path string) error { return os.Rename(temp, path) }

// Protect stores secrets in the Freedesktop Secret Service keyring via secret-tool
// and returns an opaque reference instead of persisting plaintext in config files.
func Protect(value []byte) (string, error) {
	tool, err := exec.LookPath("secret-tool")
	if err != nil {
		return "", errors.New("saving the history password on Linux requires secret-tool (libsecret) and a desktop keyring")
	}
	idBytes := make([]byte, 16)
	if _, err := rand.Read(idBytes); err != nil {
		return "", fmt.Errorf("failed to generate keyring identifier: %w", err)
	}
	keyID := hex.EncodeToString(idBytes)
	cmd := exec.Command(tool, "store", "--label=Paxclip history password", "application", "paxclip", "kind", "history-password", "key", keyID)
	cmd.Stdin = bytes.NewReader(value)
	if out, err := cmd.CombinedOutput(); err != nil {
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			return "", fmt.Errorf("could not save password to the desktop keyring: %w", err)
		}
		return "", fmt.Errorf("could not save password to the desktop keyring: %s", msg)
	}
	return keyringPrefix + keyID, nil
}

// Unprotect resolves a keyring reference written by Protect. Non-prefixed values
// are treated as legacy plaintext entries for backward-compatible migration reads.
func Unprotect(value string) ([]byte, error) {
	if !strings.HasPrefix(value, keyringPrefix) {
		return []byte(value), nil
	}
	keyID := strings.TrimPrefix(value, keyringPrefix)
	if keyID == "" {
		return nil, errors.New("invalid keyring reference")
	}
	tool, err := exec.LookPath("secret-tool")
	if err != nil {
		return nil, errors.New("reading the saved history password requires secret-tool (libsecret) and a desktop keyring")
	}
	cmd := exec.Command(tool, "lookup", "application", "paxclip", "kind", "history-password", "key", keyID)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			return nil, fmt.Errorf("could not read password from the desktop keyring: %w", err)
		}
		return nil, fmt.Errorf("could not read password from the desktop keyring: %s", msg)
	}
	// secret-tool lookup emits a trailing newline for interactive display.
	return bytes.TrimSuffix(stdout.Bytes(), []byte("\n")), nil
}
