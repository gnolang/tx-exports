package ibc

import (
	"crypto/sha256"
	"encoding/binary"
)

// ICS24 v2 key prefixes (ibc-go 24-host/v2).
const (
	PacketCommitmentBasePrefix      = byte(1)
	PacketReceiptBasePrefix         = byte(2)
	PacketAcknowledgementBasePrefix = byte(3)
)

// ReceiptValue is the value ibc-go v10 stores for a packet receipt.
var ReceiptValue = []byte{2}

// ErrorAcknowledgement is sha256("UNIVERSAL_ERROR_ACKNOWLEDGEMENT"), the app
// acknowledgement written when a receive fails.
func ErrorAcknowledgement() []byte {
	h := sha256.Sum256([]byte("UNIVERSAL_ERROR_ACKNOWLEDGEMENT"))
	return h[:]
}

func packetKey(clientID string, prefix byte, sequence uint64) []byte {
	k := make([]byte, len(clientID)+9)
	copy(k, clientID)
	k[len(clientID)] = prefix
	binary.BigEndian.PutUint64(k[len(clientID)+1:], sequence)
	return k
}

// PacketCommitmentKey is clientID ‖ 0x01 ‖ u64be(sequence).
func PacketCommitmentKey(clientID string, sequence uint64) []byte {
	return packetKey(clientID, PacketCommitmentBasePrefix, sequence)
}

// PacketReceiptKey is clientID ‖ 0x02 ‖ u64be(sequence).
func PacketReceiptKey(clientID string, sequence uint64) []byte {
	return packetKey(clientID, PacketReceiptBasePrefix, sequence)
}

// PacketAcknowledgementKey is clientID ‖ 0x03 ‖ u64be(sequence).
func PacketAcknowledgementKey(clientID string, sequence uint64) []byte {
	return packetKey(clientID, PacketAcknowledgementBasePrefix, sequence)
}

func sum(b []byte) []byte {
	h := sha256.Sum256(b)
	return h[:]
}

// CommitPacket is ibc-go v10's v2 packet commitment:
// sha256(0x02 ‖ sha256(destClient) ‖ sha256(u64be(timeout)) ‖ sha256(hashPayload…)).
func CommitPacket(p Packet) []byte {
	var timeout [8]byte
	binary.BigEndian.PutUint64(timeout[:], p.TimeoutTimestamp)
	var app []byte
	for _, pd := range p.Payloads {
		app = append(app, hashPayload(pd)...)
	}
	buf := []byte{2}
	buf = append(buf, sum([]byte(p.DestinationClient))...)
	buf = append(buf, sum(timeout[:])...)
	buf = append(buf, sum(app)...)
	return sum(buf)
}

func hashPayload(p Payload) []byte {
	var buf []byte
	buf = append(buf, sum([]byte(p.SourcePort))...)
	buf = append(buf, sum([]byte(p.DestinationPort))...)
	buf = append(buf, sum([]byte(p.Version))...)
	buf = append(buf, sum([]byte(p.Encoding))...)
	buf = append(buf, sum(p.Value)...)
	return sum(buf)
}

// CommitAcknowledgement is ibc-go v10's v2 acknowledgement commitment:
// sha256(0x02 ‖ sha256(ack1) ‖ sha256(ack2) …).
func CommitAcknowledgement(a Acknowledgement) []byte {
	buf := []byte{2}
	for _, ack := range a.AppAcknowledgements {
		buf = append(buf, sum(ack)...)
	}
	return sum(buf)
}
