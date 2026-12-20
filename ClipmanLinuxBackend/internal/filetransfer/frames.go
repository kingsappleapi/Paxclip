package filetransfer

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
)

func sha256Sum(data []byte) [32]byte {
	return sha256.Sum256(data)
}

// Frame types. They mirror src/FileTransferFrames.cs and ClipmanMac/FileTransferFrames.swift;
// the numbers are part of the wire protocol and docs/file-transfer/01-protocol.md §4 is the table
// of record. An earlier revision of this package numbered the chunk and pairing frames one lower,
// which made a Linux peer unable to talk to a Windows or macOS one; TestFrameNumbersMatchContract
// now pins every value.
const (
	FrameHello          byte = 1
	FrameHelloAck       byte = 2
	FrameManifest       byte = 3
	FrameManifestResult byte = 4
	FrameChunkRequest   byte = 5
	FrameChunkData      byte = 6
	FrameChunkResult    byte = 7
	FrameEntryComplete  byte = 8
	FrameTaskState      byte = 9
	FrameCancel         byte = 10
	FrameError          byte = 11
	FramePing           byte = 12
	FramePong           byte = 13
	FramePairProof      byte = 14
	FramePairResult     byte = 15
	FramePairAccepted   byte = 16
)

// file-transfer/2 frames (ADR-013). 16–20 already carry v1 pairing meaning, so the direct-send
// frames start at 21 and are never reused.
const (
	FrameOffer             byte = 21
	FrameOfferResult       byte = 22
	FrameManifestPart      byte = 23
	FrameManifestWindowAck byte = 24
	FrameManifestEnd       byte = 25
)

// Frame is one length-prefixed message: a big-endian length that includes the type byte.
type Frame struct {
	Type    byte
	Payload []byte
}

// ErrFrameTooLarge is returned instead of allocating an unbelievable frame.
var ErrFrameTooLarge = errors.New("frame exceeds the protocol limit")

// ReadFrame reads one frame. A clean end of stream returns io.EOF.
func ReadFrame(reader io.Reader) (Frame, error) {
	var header [4]byte
	if _, err := io.ReadFull(reader, header[:]); err != nil {
		return Frame{}, err
	}
	length := binary.BigEndian.Uint32(header[:])
	if length == 0 || int(length) > MaximumFrameBytes {
		return Frame{}, ErrFrameTooLarge
	}
	var typeByte [1]byte
	if _, err := io.ReadFull(reader, typeByte[:]); err != nil {
		return Frame{}, err
	}
	frameType := typeByte[0]
	payloadLen := int(length) - 1
	if frameType != FrameChunkData && payloadLen > MaximumControlBytes {
		return Frame{}, ErrFrameTooLarge
	}
	payload := make([]byte, payloadLen)
	if payloadLen > 0 {
		if _, err := io.ReadFull(reader, payload); err != nil {
			return Frame{}, err
		}
	}
	return Frame{Type: frameType, Payload: payload}, nil
}

// WriteFrame writes one frame with its length prefix.
func WriteFrame(writer io.Writer, frame Frame) error {
	if len(frame.Payload)+1 > MaximumFrameBytes {
		return ErrFrameTooLarge
	}
	var header [5]byte
	binary.BigEndian.PutUint32(header[:4], uint32(len(frame.Payload)+1))
	header[4] = frame.Type
	if _, err := writer.Write(header[:]); err != nil {
		return err
	}
	_, err := writer.Write(frame.Payload)
	return err
}

// WriteJSONFrame encodes value as a compact JSON control payload.
func WriteJSONFrame(writer io.Writer, frameType byte, value any) error {
	payload, err := json.Marshal(value)
	if err != nil {
		return err
	}
	if len(payload) > MaximumControlBytes {
		return ErrFrameTooLarge
	}
	return WriteFrame(writer, Frame{Type: frameType, Payload: payload})
}

// DecodeControl parses a JSON control frame body into out.
func DecodeControl(frame Frame, out any) error {
	if len(frame.Payload) == 0 {
		return errors.New("empty control frame")
	}
	return json.Unmarshal(frame.Payload, out)
}

// Hello is the first message of every transfer and pairing connection.
type Hello struct {
	Protocol   string `json:"protocol"`
	Mode       string `json:"mode"`
	DeviceID   string `json:"device_id"`
	DeviceName string `json:"device_name"`
	TransferID string `json:"transfer_id,omitempty"`
	Ephemeral  string `json:"eph,omitempty"`
	ListenPort int    `json:"listen_port,omitempty"`
}

// HelloAck answers a HELLO. The sender validates the peer by device id, never by address.
type HelloAck struct {
	Protocol      string `json:"protocol"`
	OK            bool   `json:"ok"`
	Reason        string `json:"reason,omitempty"`
	Message       string `json:"message,omitempty"`
	DeviceID      string `json:"device_id"`
	DeviceName    string `json:"device_name"`
	Mode          string `json:"mode"`
	Ephemeral     string `json:"eph,omitempty"`
	AlreadyPaired bool   `json:"already_paired,omitempty"`
	State         string `json:"state,omitempty"`
	// Capabilities is v2-only: it tells the sender whether this side understands an OFFER.
	Capabilities []string `json:"capabilities,omitempty"`
}

// ManifestResult accepts or refuses a manifest and reports the chunks already present.
type ManifestResult struct {
	Accepted   bool           `json:"accepted"`
	TransferID string         `json:"transfer_id"`
	Protocol   string         `json:"protocol"`
	Reason     string         `json:"reason,omitempty"`
	Message    string         `json:"message,omitempty"`
	Received   []ReceivedItem `json:"received"`
}

// ReceivedItem is one entry's resume state inside a MANIFEST_RESULT.
type ReceivedItem struct {
	Entry  int     `json:"entry"`
	Chunks []int64 `json:"chunks"`
}

// ChunkResult acknowledges one chunk.
type ChunkResult struct {
	Entry   int    `json:"entry"`
	Chunk   int    `json:"chunk"`
	OK      bool   `json:"ok"`
	Reason  string `json:"reason,omitempty"`
	Message string `json:"message,omitempty"`
}

// EntryResult acknowledges a whole file after its last chunk.
type EntryResult struct {
	Entry   int    `json:"entry"`
	OK      bool   `json:"ok"`
	Reason  string `json:"reason,omitempty"`
	Message string `json:"message,omitempty"`
}

// TaskState reports coarse progress for the receiving side.
type TaskState struct {
	TransferID    string `json:"transfer_id"`
	State         string `json:"state"`
	BytesReceived int64  `json:"bytes_received"`
	Reason        string `json:"reason,omitempty"`
	Message       string `json:"message,omitempty"`
}

// Failure is the generic ERROR frame and the PAIR_RESULT body.
type Failure struct {
	Reason  string `json:"reason,omitempty"`
	Message string `json:"message,omitempty"`
}

// PairProof proves knowledge of the eight-digit code without sending it.
type PairProof struct {
	Proof string `json:"proof"`
}

// PairResult is returned over the pairing connection.
type PairResult struct {
	OK         bool   `json:"ok"`
	DeviceID   string `json:"device_id,omitempty"`
	DeviceName string `json:"device_name,omitempty"`
	Reason     string `json:"reason,omitempty"`
	Message    string `json:"message,omitempty"`
}

// PairMode selects which side of the pairing exchange a connection carries.
const (
	ModeSend        = "send"
	ModeReceive     = "receive"
	ModePair        = "pair"
	ModePairRequest = "pair_request"
	ModePairCheck   = "pair-check"
)

// ChunkHeader is the fixed prefix before chunk bytes:
// entry index, chunk index, byte length, SHA-256 of the chunk.
const ChunkHeaderBytes = 4 + 4 + 4 + 32

// WriteChunkFrame writes a chunk with its binary header.
func WriteChunkFrame(writer io.Writer, entry, chunk int, data []byte) error {
	length := ChunkHeaderBytes + len(data)
	if length > MaximumFrameBytes {
		return ErrFrameTooLarge
	}
	header := make([]byte, 5+ChunkHeaderBytes)
	binary.BigEndian.PutUint32(header[:4], uint32(length+1))
	header[4] = FrameChunkData
	binary.BigEndian.PutUint32(header[5:9], uint32(entry))
	binary.BigEndian.PutUint32(header[9:13], uint32(chunk))
	binary.BigEndian.PutUint32(header[13:17], uint32(len(data)))
	sum := sha256Sum(data)
	copy(header[17:], sum[:])
	if _, err := writer.Write(header); err != nil {
		return err
	}
	_, err := writer.Write(data)
	return err
}

// ParseChunkFrame validates the binary chunk header and returns the chunk body.
func ParseChunkFrame(frame Frame) (entry int, chunk int, data []byte, err error) {
	if frame.Type != FrameChunkData {
		return 0, 0, nil, fmt.Errorf("unexpected frame type %d", frame.Type)
	}
	payload := frame.Payload
	if len(payload) < ChunkHeaderBytes {
		return 0, 0, nil, errors.New("chunk frame is too short")
	}
	entry = int(binary.BigEndian.Uint32(payload[0:4]))
	chunk = int(binary.BigEndian.Uint32(payload[4:8]))
	length := int(binary.BigEndian.Uint32(payload[8:12]))
	if length != len(payload)-ChunkHeaderBytes {
		return 0, 0, nil, errors.New("chunk length does not match the frame")
	}
	if length > MaximumChunkSize {
		return 0, 0, nil, ErrFrameTooLarge
	}
	data = payload[ChunkHeaderBytes:]
	sum := sha256Sum(data)
	for index := 0; index < 32; index++ {
		if sum[index] != payload[12+index] {
			return 0, 0, nil, errors.New("chunk checksum did not match")
		}
	}
	return entry, chunk, data, nil
}
