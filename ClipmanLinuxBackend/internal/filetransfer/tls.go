package filetransfer

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"time"
)

// DefaultTimeoutMilliseconds matches the desktop client's connect timeout.
const DefaultTimeoutMilliseconds = 15000

// DialTLS opens a pinned TLS connection. expectedPin may be empty only while pairing, where the
// certificate is pinned by the code instead.
func DialTLS(ctx context.Context, address string, port int, identity *Identity, expectedPin string) (*tls.Conn, *x509.Certificate, error) {
	if identity == nil {
		return nil, nil, errors.New("a local identity is required")
	}
	targetIP, err := ResolveLocalNetworkHost(ctx, address)
	if err != nil {
		return nil, nil, err
	}
	dialer := net.Dialer{Timeout: DefaultTimeoutMilliseconds * time.Millisecond}
	raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(targetIP.String(), strconv.Itoa(port)))
	if err != nil {
		return nil, nil, err
	}
	var peer *x509.Certificate
	config := &tls.Config{
		Certificates:       []tls.Certificate{identity.Cert},
		InsecureSkipVerify: true, // verification is by certificate pin, not by PKI
		MinVersion:         tls.VersionTLS12,
		ServerName:         address,
		VerifyPeerCertificate: func(rawCerts [][]byte, _ [][]*x509.Certificate) error {
			if len(rawCerts) == 0 {
				return errors.New("server_certificate_missing")
			}
			leaf, parseErr := x509.ParseCertificate(rawCerts[0])
			if parseErr != nil {
				return parseErr
			}
			pin := PinOfCertificate(leaf)
			if len(pin) != 64 {
				return errors.New("server_certificate_missing")
			}
			if expectedPin != "" && !equalFold(pin, expectedPin) {
				return errors.New("server_certificate_mismatch")
			}
			peer = leaf
			return nil
		},
	}
	conn := tls.Client(raw, config)
	handshakeCtx, cancel := context.WithTimeout(ctx, DefaultTimeoutMilliseconds*time.Millisecond)
	defer cancel()
	if err := conn.HandshakeContext(handshakeCtx); err != nil {
		raw.Close()
		return nil, nil, err
	}
	return conn, peer, nil
}

// ServerTLS accepts any client certificate at the TLS layer; the HELLO handler then enforces the
// trust store or the pairing window. This mirrors the desktop client.
func ServerTLS(identity *Identity) *tls.Config {
	return &tls.Config{
		Certificates: []tls.Certificate{identity.Cert},
		ClientAuth:   tls.RequireAnyClientCert,
		MinVersion:   tls.VersionTLS12,
	}
}

// PeerCertificate returns the leaf certificate a completed TLS connection presented.
func PeerCertificate(conn *tls.Conn) *x509.Certificate {
	state := conn.ConnectionState()
	if len(state.PeerCertificates) == 0 {
		return nil
	}
	return state.PeerCertificates[0]
}

// SetDeadline bounds one request/response exchange without closing the connection.
func SetDeadline(conn net.Conn, timeout time.Duration) {
	if timeout <= 0 {
		return
	}
	_ = conn.SetDeadline(time.Now().Add(timeout))
}

// WriteControl is a small helper so callers do not repeat the frame error handling.
func WriteControl(writer io.Writer, frameType byte, value any) error {
	return WriteJSONFrame(writer, frameType, value)
}

// ReadControl reads one frame and decodes it into out.
func ReadControl(reader io.Reader, expected byte, out any) error {
	frame, err := ReadFrame(reader)
	if err != nil {
		return err
	}
	if frame.Type == FrameError {
		var failure Failure
		_ = DecodeControl(frame, &failure)
		return fmt.Errorf("%s: %s", defaultString(failure.Reason, "remote_error"), failure.Message)
	}
	if frame.Type != expected {
		return fmt.Errorf("unexpected frame %d, wanted %d", frame.Type, expected)
	}
	if out == nil {
		return nil
	}
	return DecodeControl(frame, out)
}

func defaultString(value, fallback string) string {
	if value == "" {
		return fallback
	}
	return value
}

func equalFold(left, right string) bool {
	if len(left) != len(right) {
		return false
	}
	for index := 0; index < len(left); index++ {
		a, b := left[index], right[index]
		if a >= 'A' && a <= 'Z' {
			a += 'a' - 'A'
		}
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		if a != b {
			return false
		}
	}
	return true
}

// b64 encodes the ephemeral point exactly as the desktop client does.
func b64(data []byte) string {
	return base64.StdEncoding.EncodeToString(data)
}
