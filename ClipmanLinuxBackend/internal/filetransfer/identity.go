package filetransfer

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/OnjLouis/Clipman/ClipmanLinuxBackend/internal/platform"
)

// Identity is the local file-transfer identity: one self-signed ECDSA P-256 certificate whose
// private key never leaves this machine. The desktop client stores the same idea in identity.bin;
// this implementation keeps a plain PKCS#8 key guarded by 0600 permissions because Linux has no
// DPAPI. Pairings are to the certificate, not to a name, so the storage difference never matters.
type Identity struct {
	DeviceID   string
	Pin        string
	Name       string
	Cert       tls.Certificate
	Certificate *x509.Certificate
	dir        string
}

const (
	identityKeyFile    = "key.pem"
	identityKeyRefFile = "key.ref"
	identityCertFile   = "certificate.pem"
	identityMetaFile   = "identity.json"
)

var errProtectedKeyUnavailable = errors.New("protected file-transfer private key could not be unlocked")

// saveIdentityKey stores the PKCS#8 private key via platform.Protect (desktop keyring / DPAPI)
// when available, falling back to a 0600 PEM file only when no keyring service is reachable.
func saveIdentityKey(directory string, keyPEM []byte) error {
	if protected, err := platform.Protect(keyPEM); err == nil && protected != "" {
		if roundTrip, verifyErr := platform.Unprotect(protected); verifyErr == nil && len(roundTrip) > 0 {
			if err := writePrivate(filepath.Join(directory, identityKeyRefFile), []byte(protected)); err == nil {
				_ = os.Remove(filepath.Join(directory, identityKeyFile))
				return nil
			}
		}
	}
	return writePrivate(filepath.Join(directory, identityKeyFile), keyPEM)
}

func loadIdentityKey(directory string) ([]byte, error) {
	refPath := filepath.Join(directory, identityKeyRefFile)
	if refBytes, err := os.ReadFile(refPath); err == nil {
		keyPEM, unprotectErr := platform.Unprotect(strings.TrimSpace(string(refBytes)))
		if unprotectErr != nil {
			return nil, fmt.Errorf("%w: %v", errProtectedKeyUnavailable, unprotectErr)
		}
		return keyPEM, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	keyPath := filepath.Join(directory, identityKeyFile)
	keyPEM, err := os.ReadFile(keyPath)
	if err != nil {
		return nil, err
	}
	_ = os.Chmod(keyPath, 0600)
	// Best-effort migration of legacy plaintext key.pem into platform protection.
	_ = saveIdentityKey(directory, keyPEM)
	return keyPEM, nil
}

// LoadOrCreateIdentity loads the identity in directory, creating it on first use or when the
// stored files are damaged. A replaced identity simply needs pairing again.
func LoadOrCreateIdentity(directory, deviceName string) (*Identity, error) {
	if strings.TrimSpace(directory) == "" {
		return nil, errors.New("an identity folder is required")
	}
	absolute, err := filepath.Abs(directory)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(absolute, 0700); err != nil {
		return nil, err
	}
	identity, loadErr := loadIdentity(absolute)
	if loadErr == nil {
		if strings.TrimSpace(deviceName) != "" && identity.Name != strings.TrimSpace(deviceName) {
			identity.Name = strings.TrimSpace(deviceName)
			identity.saveMetadata()
		}
		return identity, nil
	}
	if errors.Is(loadErr, errProtectedKeyUnavailable) {
		return nil, loadErr
	}
	created, err := createIdentity(absolute, deviceName)
	if err != nil {
		return nil, err
	}
	if loadErr != nil && !errors.Is(loadErr, os.ErrNotExist) {
		// A damaged identity is replaced; old pairings will not verify and must be redone.
		fmt.Fprintf(os.Stderr, "file-transfer identity was recreated: %v\n", loadErr)
	}
	return created, nil
}

func loadIdentity(directory string) (*Identity, error) {
	keyPEM, err := loadIdentityKey(directory)
	if err != nil {
		return nil, err
	}
	certPEM, err := os.ReadFile(filepath.Join(directory, identityCertFile))
	if err != nil {
		return nil, err
	}
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return nil, err
	}
	leaf, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return nil, err
	}
	pair.Leaf = leaf
	identity := &Identity{Cert: pair, Certificate: leaf, dir: directory}
	identity.Pin = PinOfCertificate(leaf)
	identity.DeviceID = DeviceIDFor(identity.Pin)
	identity.Name = "Paxclip"
	if data, err := os.ReadFile(filepath.Join(directory, identityMetaFile)); err == nil {
		var meta struct {
			Name string `json:"name"`
		}
		if json.Unmarshal(data, &meta) == nil && strings.TrimSpace(meta.Name) != "" {
			identity.Name = strings.TrimSpace(meta.Name)
		}
	}
	_ = os.Chmod(filepath.Join(directory, identityKeyFile), 0600)
	return identity, nil
}

func createIdentity(directory, deviceName string) (*Identity, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	serialLimit := new(big.Int).Lsh(big.NewInt(1), 128)
	serial, err := rand.Int(rand.Reader, serialLimit)
	if err != nil {
		return nil, err
	}
	name := strings.TrimSpace(deviceName)
	if name == "" {
		host, _ := os.Hostname()
		name = host
	}
	if name == "" {
		name = "Paxclip"
	}
	template := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: safeCommonName(name)},
		NotBefore:             time.Now().Add(-24 * time.Hour),
		NotAfter:              time.Now().AddDate(10, 0, 0),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth, x509.ExtKeyUsageClientAuth},
		BasicConstraintsValid: true,
		IsCA:                  false,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return nil, err
	}
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER})
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := saveIdentityKey(directory, keyPEM); err != nil {
		return nil, err
	}
	if err := writePrivate(filepath.Join(directory, identityCertFile), certPEM); err != nil {
		return nil, err
	}
	pair, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return nil, err
	}
	pair.Leaf = leaf
	identity := &Identity{Cert: pair, Certificate: leaf, dir: directory, Name: name}
	identity.Pin = PinOfCertificate(leaf)
	identity.DeviceID = DeviceIDFor(identity.Pin)
	if err := identity.saveMetadata(); err != nil {
		return nil, err
	}
	return identity, nil
}

func (i *Identity) saveMetadata() error {
	meta := map[string]any{
		"version":          1,
		"name":             i.Name,
		"device_id":        i.DeviceID,
		"certificate_pin":  i.Pin,
		"created_unix_ms":  NowUnixMs(),
	}
	data, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	return writePrivate(filepath.Join(i.dir, identityMetaFile), data)
}

// UpdateName stores a new display name. The device id and pin never change.
func (i *Identity) UpdateName(name string) error {
	name = strings.TrimSpace(name)
	if name == "" || name == i.Name {
		return nil
	}
	i.Name = name
	return i.saveMetadata()
}

// PinOfCertificate is the lowercase SHA-256 of the whole certificate.
func PinOfCertificate(certificate *x509.Certificate) string {
	if certificate == nil {
		return ""
	}
	sum := sha256.Sum256(certificate.Raw)
	return hex.EncodeToString(sum[:])
}

// DeviceIDFor derives the stable id both sides use to recognise a paired certificate.
func DeviceIDFor(certificatePin string) string {
	if certificatePin == "" {
		return ""
	}
	short := certificatePin
	if len(short) > 32 {
		short = short[:32]
	}
	return "did:clipman:cert:" + short
}

func safeCommonName(name string) string {
	replacer := strings.NewReplacer(",", " ", "=", " ", "+", " ", ";", " ", "<", " ", ">", " ", "\"", " ", "#", " ")
	value := strings.TrimSpace(replacer.Replace(name))
	if value == "" {
		value = "Paxclip"
	}
	runes := []rune(value)
	if len(runes) > 48 {
		value = string(runes[:48])
	}
	if value == "" {
		value = "Paxclip"
	}
	return value
}

func writePrivate(path string, data []byte) error {
	directory := filepath.Dir(path)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return err
	}
	temp, err := os.CreateTemp(directory, ".clipvault-*.tmp")
	if err != nil {
		return err
	}
	tempName := temp.Name()
	defer os.Remove(tempName)
	if err := temp.Chmod(0600); err != nil {
		temp.Close()
		return err
	}
	if _, err := temp.Write(data); err != nil {
		temp.Close()
		return err
	}
	if err := temp.Sync(); err != nil {
		temp.Close()
		return err
	}
	if err := temp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tempName, path); err != nil {
		return err
	}
	return os.Chmod(path, 0600)
}

// PairedDevice is one trusted certificate plus where it was last reachable.
type PairedDevice struct {
	DeviceID         string `json:"device_id"`
	Name             string `json:"name"`
	CertificatePin   string `json:"certificate_pin"`
	Address          string `json:"address"`
	Port             int    `json:"port"`
	PairedUnixMs     int64  `json:"paired_unix_ms"`
	LastSeenUnixMs   int64  `json:"last_seen_unix_ms"`
	Preferred        bool   `json:"preferred"`
}

// TrustStore is paired-devices.json. Only a pinned certificate is ever trusted.
type TrustStore struct {
	path    string
	devices []PairedDevice
}

// LoadTrustStore reads the store; a damaged file behaves like an empty list.
func LoadTrustStore(directory string) *TrustStore {
	store := &TrustStore{path: filepath.Join(directory, "paired-devices.json")}
	store.Load()
	return store
}

// Load refreshes the in-memory list from disk.
func (s *TrustStore) Load() {
	s.devices = nil
	data, err := os.ReadFile(s.path)
	if err != nil {
		return
	}
	var root struct {
		Version int            `json:"version"`
		Devices []PairedDevice `json:"devices"`
	}
	if json.Unmarshal(data, &root) != nil {
		return
	}
	for _, device := range root.Devices {
		if len(device.CertificatePin) != 64 || device.DeviceID == "" {
			continue
		}
		if device.Address != "" && !IsLocalNetworkAddress(device.Address) {
			device.Address = ""
			device.Port = 0
		}
		s.devices = append(s.devices, device)
	}
}

// Snapshot returns a copy safe to hand to another goroutine.
func (s *TrustStore) Snapshot() []PairedDevice {
	return append([]PairedDevice(nil), s.devices...)
}

// Find looks a device up by id.
func (s *TrustStore) Find(deviceID string) (PairedDevice, bool) {
	for _, device := range s.devices {
		if device.DeviceID == deviceID {
			return device, true
		}
	}
	return PairedDevice{}, false
}

// Upsert pairs or refreshes a device. The first paired device becomes the preferred default.
func (s *TrustStore) Upsert(device PairedDevice) error {
	if len(device.CertificatePin) != 64 || device.DeviceID == "" {
		return errors.New("a paired device needs a certificate pin and device id")
	}
	if device.Address != "" && !IsLocalNetworkAddress(device.Address) {
		device.Address = ""
		device.Port = 0
	}
	now := NowUnixMs()
	device.LastSeenUnixMs = now
	replaced := false
	for index := range s.devices {
		if s.devices[index].DeviceID != device.DeviceID {
			continue
		}
		if device.PairedUnixMs == 0 {
			device.PairedUnixMs = s.devices[index].PairedUnixMs
		}
		if device.Address == "" {
			device.Address = s.devices[index].Address
		}
		if device.Port == 0 {
			device.Port = s.devices[index].Port
		}
		device.Preferred = device.Preferred || s.devices[index].Preferred
		s.devices[index] = device
		replaced = true
		break
	}
	if !replaced {
		if device.PairedUnixMs == 0 {
			device.PairedUnixMs = now
		}
		s.devices = append(s.devices, device)
	}
	if len(s.devices) == 1 {
		s.devices[0].Preferred = true
	}
	return s.save()
}

// Remove unpairs a device and promotes another one when the preferred device leaves.
func (s *TrustStore) Remove(deviceID string) error {
	kept := make([]PairedDevice, 0, len(s.devices))
	wasPreferred := false
	for _, device := range s.devices {
		if device.DeviceID == deviceID {
			wasPreferred = wasPreferred || device.Preferred
			continue
		}
		kept = append(kept, device)
	}
	s.devices = kept
	if wasPreferred && len(s.devices) > 0 {
		for index := range s.devices {
			s.devices[index].Preferred = false
		}
		s.devices[0].Preferred = true
	}
	return s.save()
}

// Prefer marks one device as the default send target.
func (s *TrustStore) Prefer(deviceID string) error {
	found := false
	for index := range s.devices {
		s.devices[index].Preferred = s.devices[index].DeviceID == deviceID
		found = found || s.devices[index].Preferred
	}
	if !found && len(s.devices) > 0 {
		return errors.New("device_not_paired")
	}
	return s.save()
}

// Touch records that a device was reachable at address:port.
func (s *TrustStore) Touch(deviceID, address string, port int) {
	touched := false
	for index := range s.devices {
		if s.devices[index].DeviceID != deviceID {
			continue
		}
		s.devices[index].LastSeenUnixMs = NowUnixMs()
		if address != "" && IsLocalNetworkAddress(address) {
			s.devices[index].Address = address
			if port > 0 {
				s.devices[index].Port = port
			}
		} else if address == "" && port > 0 && s.devices[index].Address != "" {
			s.devices[index].Port = port
		}
		touched = true
	}
	if touched {
		_ = s.save()
	}
}

func (s *TrustStore) save() error {
	root := map[string]any{"version": 1, "devices": s.devices}
	data, err := json.Marshal(root)
	if err != nil {
		return err
	}
	directory := filepath.Dir(s.path)
	if err := os.MkdirAll(directory, 0700); err != nil {
		return err
	}
	temp, err := os.CreateTemp(directory, ".clipvault-trust-*.tmp")
	if err != nil {
		return err
	}
	tempName := temp.Name()
	defer os.Remove(tempName)
	if err := temp.Chmod(0600); err != nil {
		temp.Close()
		return err
	}
	if _, err := temp.Write(data); err != nil {
		temp.Close()
		return err
	}
	if err := temp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tempName, s.path); err != nil {
		return err
	}
	return os.Chmod(s.path, 0600)
}
