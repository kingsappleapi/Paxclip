package filetransfer

import (
	"context"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"math/big"
	"strings"
	"time"
)

// Pairing proof roles and label are part of the wire protocol shared with the desktop client.
const (
	PairClientRole = "c2s"
	PairServerRole = "s2c"
	pairingLabel   = "clipman-pair/1"
)

// PairRequest is what the other person is asked to approve.
type PairRequest struct {
	DeviceID       string `json:"device_id"`
	DeviceName     string `json:"device_name"`
	Address        string `json:"address"`
	CertificatePin string `json:"certificate_pin"`
}

// PairingResult reports the outcome of either side of a pairing exchange.
type PairingResult struct {
	Succeeded      bool
	AlreadyPaired  bool
	Reason         string
	Message        string
	DeviceID       string
	DeviceName     string
	CertificatePin string
	PeerPort       int
}

type pairingKey struct {
	private *ecdh.PrivateKey
}

func newPairingKey() (*pairingKey, error) {
	private, err := ecdh.P256().GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	return &pairingKey{private: private}, nil
}

func (k *pairingKey) publicPoint() []byte {
	return k.private.PublicKey().Bytes()
}

func (k *pairingKey) derive(peerPoint []byte) ([]byte, error) {
	public, err := ecdh.P256().NewPublicKey(peerPoint)
	if err != nil {
		return nil, errors.New("pairing_key_invalid")
	}
	shared, err := k.private.ECDH(public)
	if err != nil {
		return nil, errors.New("pairing_key_invalid")
	}
	return shared, nil
}

// DerivePairingProof is HMAC-SHA256 over the label, role, code and both certificate pins, keyed by
// a hash of the fresh ECDH secret. The code itself never crosses the wire.
func DerivePairingProof(role, code, clientPin, serverPin string, shared []byte) string {
	material := make([]byte, 0, len(shared)+len(pairingLabel))
	material = append(material, shared...)
	material = append(material, []byte(pairingLabel)...)
	key := sha256.Sum256(material)
	mac := hmac.New(sha256.New, key[:])
	binding := pairingLabel + "|" + role + "|" + code + "|" + clientPin + "|" + serverPin
	mac.Write([]byte(binding))
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

// VerifyPairingProof compares two base64 proofs in constant time.
func VerifyPairingProof(expected, supplied string) bool {
	if expected == "" || supplied == "" {
		return false
	}
	left, err := base64.StdEncoding.DecodeString(expected)
	if err != nil {
		return false
	}
	right, err := base64.StdEncoding.DecodeString(supplied)
	if err != nil {
		return false
	}
	return hmac.Equal(left, right)
}

// NewPairingCode returns the six-digit code shown on the receiving device.
func NewPairingCode() (string, error) {
	limit := big.NewInt(1000000)
	value, err := rand.Int(rand.Reader, limit)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%06d", value.Int64()), nil
}

// NormalizePairingCode strips spaces and hyphens that people add while typing.
func NormalizePairingCode(value string) (string, bool) {
	var digits strings.Builder
	for _, character := range strings.TrimSpace(value) {
		switch {
		case character >= '0' && character <= '9':
			digits.WriteRune(character)
		case character == ' ' || character == '-' || character == '\t' || character == '\u00a0':
			continue
		default:
			return "", false
		}
	}
	code := digits.String()
	if len(code) < 4 || len(code) > 12 {
		return "", false
	}
	return code, true
}

// PairWithCode runs the client side of the typed-code pairing. The address is the device that is
// showing a code.
func PairWithCode(identity *Identity, address string, port int, rawCode string) PairingResult {
	result := PairingResult{}
	code, ok := NormalizePairingCode(rawCode)
	if !ok {
		result.Reason = "code_required"
		result.Message = "Enter the pairing code shown on the other device."
		return result
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conn, peer, err := DialTLS(ctx, address, port, identity, "")
	if err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	defer conn.Close()
	if peer == nil {
		result.Reason = "server_certificate_missing"
		result.Message = "The other device did not present a usable certificate."
		return result
	}
	serverPin := PinOfCertificate(peer)
	SetDeadline(conn, 30*time.Second)

	local, err := newPairingKey()
	if err != nil {
		return pairingTransportFailure(err, "pairing_key_invalid")
	}
	hello := Hello{
		Protocol:   ProtocolID,
		Mode:       ModePair,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		Ephemeral:  b64(local.publicPoint()),
	}
	if err := WriteControl(conn, FrameHello, hello); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	var ack HelloAck
	if err := ReadControl(conn, FrameHelloAck, &ack); err != nil {
		return pairingTransportFailure(err, "pairing_refused")
	}
	if !ack.OK {
		result.Reason = defaultString(ack.Reason, "pairing_refused")
		result.Message = defaultString(ack.Message, "The other device is not accepting pairing right now.")
		return result
	}
	peerPoint, err := base64.StdEncoding.DecodeString(ack.Ephemeral)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	shared, err := local.derive(peerPoint)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	proof := DerivePairingProof(PairClientRole, code, identity.Pin, serverPin, shared)
	if err := WriteControl(conn, FramePairProof, PairProof{Proof: proof}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	var serverProof PairProof
	if err := ReadControl(conn, FramePairProof, &serverProof); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "Pairing did not complete. Check that the code matches."
		return result
	}
	expected := DerivePairingProof(PairServerRole, code, identity.Pin, serverPin, shared)
	if !VerifyPairingProof(expected, serverProof.Proof) {
		result.Reason = "pairing_code_mismatch"
		result.Message = "The pairing code did not match the other device."
		return result
	}
	var final PairResult
	if err := ReadControl(conn, FramePairResult, &final); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "Pairing did not complete."
		return result
	}
	if !final.OK {
		result.Reason = defaultString(final.Reason, "pairing_failed")
		result.Message = defaultString(final.Message, "Pairing did not complete.")
		return result
	}
	result.Succeeded = true
	result.CertificatePin = serverPin
	result.DeviceID = DeviceIDFor(serverPin)
	result.DeviceName = defaultString(ack.DeviceName, "Paxclip device")
	result.PeerPort = port
	return result
}

// RequestPairing asks the other device to prompt its person for approval. Nothing is typed.
func RequestPairing(identity *Identity, address string, port int, expectedDeviceID, expectedPin string, listenPort int, status func(string)) PairingResult {
	result := PairingResult{}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conn, peer, err := DialTLS(ctx, address, port, identity, strings.TrimSpace(expectedPin))
	if err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	defer conn.Close()
	if peer == nil {
		result.Reason = "server_certificate_missing"
		result.Message = "The other device did not present a usable certificate."
		return result
	}
	serverPin := PinOfCertificate(peer)
	local, err := newPairingKey()
	if err != nil {
		return pairingTransportFailure(err, "pairing_key_invalid")
	}
	hello := Hello{
		Protocol:   ProtocolID,
		Mode:       ModePairRequest,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		Ephemeral:  b64(local.publicPoint()),
		ListenPort: listenPort,
	}
	SetDeadline(conn, 30*time.Second)
	if err := WriteControl(conn, FrameHello, hello); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	var ack HelloAck
	if err := ReadControl(conn, FrameHelloAck, &ack); err != nil {
		return pairingTransportFailure(err, "pairing_refused")
	}
	if !ack.OK {
		result.Reason = defaultString(ack.Reason, "pairing_refused")
		result.Message = defaultString(ack.Message, "The other device refused the pairing request.")
		return result
	}
	if ack.Mode != ModePairRequest {
		result.Reason = "pairing_unsupported"
		result.Message = "The other device does not support pairing requests. Update Paxclip on both devices."
		return result
	}
	derived := DeviceIDFor(serverPin)
	ackID := ack.DeviceID
	if ackID == "" {
		ackID = derived
	} else if !equalFold(ackID, derived) {
		result.Reason = "device_mismatch"
		result.Message = "The other device claimed an identity that does not match its certificate."
		return result
	}
	if expectedDeviceID != "" && !equalFold(ackID, expectedDeviceID) {
		result.Reason = "device_mismatch"
		result.Message = "The device that answered is not the one you selected. Look for it again and retry."
		return result
	}
	result.DeviceID = ackID
	result.DeviceName = defaultString(ack.DeviceName, "Paxclip device")
	result.CertificatePin = serverPin
	if ack.AlreadyPaired {
		result.Succeeded = true
		result.AlreadyPaired = true
		result.PeerPort = port
		return result
	}
	peerPoint, err := base64.StdEncoding.DecodeString(ack.Ephemeral)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	if status != nil {
		status("prompting")
	}
	// The other person may take a while to answer; wait longer than a normal handshake.
	SetDeadline(conn, 2*time.Minute)
	decision, err := ReadFrame(conn)
	if err != nil {
		result.Reason = "pairing_cancelled"
		result.Message = "The other device closed the pairing request."
		return result
	}
	if decision.Type == FramePairResult {
		var refused PairResult
		_ = DecodeControl(decision, &refused)
		result.Reason = defaultString(refused.Reason, "pairing_declined")
		result.Message = defaultString(refused.Message, "The other device did not approve the pairing request.")
		return result
	}
	if decision.Type != FramePairAccepted {
		result.Reason = "pairing_failed"
		result.Message = "Pairing did not complete."
		return result
	}
	shared, err := local.derive(peerPoint)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	proof := DerivePairingProof(PairClientRole, "", identity.Pin, serverPin, shared)
	if err := WriteControl(conn, FramePairProof, PairProof{Proof: proof}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	SetDeadline(conn, 30*time.Second)
	var serverProof PairProof
	if err := ReadControl(conn, FramePairProof, &serverProof); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "Pairing did not complete."
		return result
	}
	if !VerifyPairingProof(DerivePairingProof(PairServerRole, "", identity.Pin, serverPin, shared), serverProof.Proof) {
		result.Reason = "pairing_proof_mismatch"
		result.Message = "The other device could not prove it holds its certificate. Try again."
		return result
	}
	var final PairResult
	if err := ReadControl(conn, FramePairResult, &final); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "Pairing did not complete."
		return result
	}
	if !final.OK {
		result.Reason = defaultString(final.Reason, "pairing_failed")
		result.Message = defaultString(final.Message, "Pairing did not complete.")
		return result
	}
	result.Succeeded = true
	result.PeerPort = port
	return result
}

// AcceptPairingCode is the server side of the typed-code exchange. The endpoint calls it only while
// its pairing window is open.
func AcceptPairingCode(conn *tls.Conn, hello Hello, identity *Identity, expectedCode string, peerCertificate *x509.Certificate) PairingResult {
	result := PairingResult{}
	if hello.Mode != ModePair {
		result.Reason = "not_pairing"
		result.Message = "This device is not pairing."
		return result
	}
	if expectedCode == "" || peerCertificate == nil {
		result.Reason = "pairing_closed"
		result.Message = "The pairing window on this device has closed."
		return result
	}
	serverPin := identity.Pin
	clientPin := PinOfCertificate(peerCertificate)
	if len(clientPin) != 64 {
		result.Reason = "client_certificate_missing"
		result.Message = "The other device did not present a usable certificate."
		return result
	}
	local, err := newPairingKey()
	if err != nil {
		return pairingTransportFailure(err, "pairing_key_invalid")
	}
	ack := HelloAck{
		Protocol:   ProtocolID,
		OK:         true,
		Mode:       ModePair,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		Ephemeral:  b64(local.publicPoint()),
	}
	if err := WriteControl(conn, FrameHelloAck, ack); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	peerPoint, err := base64.StdEncoding.DecodeString(hello.Ephemeral)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	shared, err := local.derive(peerPoint)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	var supplied PairProof
	if err := ReadControl(conn, FramePairProof, &supplied); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "The other device did not prove the pairing code."
		return result
	}
	if !VerifyPairingProof(DerivePairingProof(PairClientRole, expectedCode, clientPin, serverPin, shared), supplied.Proof) {
		result.Reason = "pairing_code_mismatch"
		result.Message = "The pairing code the other device entered is wrong."
		_ = WriteControl(conn, FramePairResult, PairResult{OK: false, Reason: result.Reason, Message: result.Message})
		return result
	}
	serverProof := DerivePairingProof(PairServerRole, expectedCode, clientPin, serverPin, shared)
	if err := WriteControl(conn, FramePairProof, PairProof{Proof: serverProof}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	final := PairResult{OK: true, DeviceID: identity.DeviceID, DeviceName: identity.Name}
	if err := WriteControl(conn, FramePairResult, final); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	result.Succeeded = true
	result.CertificatePin = clientPin
	result.DeviceID = DeviceIDFor(clientPin)
	result.DeviceName = certificateName(peerCertificate)
	if result.DeviceName == "" {
		result.DeviceName = defaultString(hello.DeviceName, "Paxclip device")
	}
	result.PeerPort = hello.ListenPort
	return result
}

// AcceptPairRequest is the server side of a prompted request. approve may block while the person
// decides; the returned result is sent over the same connection.
func AcceptPairRequest(conn *tls.Conn, hello Hello, identity *Identity, peerCertificate *x509.Certificate, peerAddress string, approve func(PairRequest) bool) PairingResult {
	result := PairingResult{}
	if hello.Mode != ModePairRequest {
		result.Reason = "not_pairing"
		result.Message = "This device is not accepting pairing requests."
		return result
	}
	if peerCertificate == nil {
		result.Reason = "client_certificate_missing"
		result.Message = "The other device did not present a usable certificate."
		return result
	}
	clientPin := PinOfCertificate(peerCertificate)
	if len(clientPin) != 64 {
		result.Reason = "client_certificate_missing"
		result.Message = "The other device did not present a usable certificate."
		return result
	}
	deviceID := DeviceIDFor(clientPin)
	if hello.DeviceID != "" && !equalFold(hello.DeviceID, deviceID) {
		result.Reason = "device_mismatch"
		result.Message = "The device identified itself with an identity that does not match its certificate."
		return result
	}
	deviceName := certificateName(peerCertificate)
	if deviceName == "" {
		deviceName = defaultString(hello.DeviceName, "Paxclip device")
	}
	if len([]rune(deviceName)) > 64 {
		deviceName = string([]rune(deviceName)[:64])
	}
	local, err := newPairingKey()
	if err != nil {
		return pairingTransportFailure(err, "pairing_key_invalid")
	}
	ack := HelloAck{
		Protocol:   ProtocolID,
		OK:         true,
		Mode:       ModePairRequest,
		DeviceID:   identity.DeviceID,
		DeviceName: identity.Name,
		Ephemeral:  b64(local.publicPoint()),
		State:      "prompting",
	}
	if err := WriteControl(conn, FrameHelloAck, ack); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	request := PairRequest{DeviceID: deviceID, DeviceName: deviceName, Address: peerAddress, CertificatePin: clientPin}
	approved := approve != nil && approve(request)
	if !approved {
		result.Reason = "pairing_declined"
		result.Message = "The other device did not approve the pairing request."
		_ = WriteControl(conn, FramePairResult, PairResult{OK: false, Reason: result.Reason, Message: result.Message})
		return result
	}
	if err := WriteControl(conn, FramePairAccepted, struct{}{}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	peerPoint, err := base64.StdEncoding.DecodeString(hello.Ephemeral)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	shared, err := local.derive(peerPoint)
	if err != nil {
		result.Reason = "pairing_key_invalid"
		result.Message = "The other device sent an unusable pairing key."
		return result
	}
	var supplied PairProof
	if err := ReadControl(conn, FramePairProof, &supplied); err != nil {
		result.Reason = "pairing_failed"
		result.Message = "The other device did not complete the pairing proof."
		return result
	}
	if !VerifyPairingProof(DerivePairingProof(PairClientRole, "", clientPin, identity.Pin, shared), supplied.Proof) {
		result.Reason = "pairing_proof_mismatch"
		result.Message = "The other device could not prove it holds its certificate."
		_ = WriteControl(conn, FramePairResult, PairResult{OK: false, Reason: result.Reason, Message: result.Message})
		return result
	}
	serverProof := DerivePairingProof(PairServerRole, "", clientPin, identity.Pin, shared)
	if err := WriteControl(conn, FramePairProof, PairProof{Proof: serverProof}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	if err := WriteControl(conn, FramePairResult, PairResult{OK: true, DeviceID: identity.DeviceID, DeviceName: identity.Name}); err != nil {
		return pairingTransportFailure(err, "pairing_connection_failed")
	}
	result.Succeeded = true
	result.CertificatePin = clientPin
	result.DeviceID = deviceID
	result.DeviceName = deviceName
	result.PeerPort = hello.ListenPort
	return result
}

func certificateName(certificate *x509.Certificate) string {
	if certificate == nil {
		return ""
	}
	return strings.TrimSpace(certificate.Subject.CommonName)
}

func pairingTransportFailure(err error, reason string) PairingResult {
	message := "Paxclip could not reach the other device. Check the address and that both devices are on the same network."
	if reason == "pairing_refused" {
		message = "The other device is not accepting pairing right now."
	}
	if err != nil && !errors.Is(err, context.DeadlineExceeded) {
		message = message + " (" + err.Error() + ")"
	}
	return PairingResult{Reason: reason, Message: message}
}
