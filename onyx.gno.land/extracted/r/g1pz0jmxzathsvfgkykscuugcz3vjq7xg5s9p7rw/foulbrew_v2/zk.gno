package foulbrew_v2

import (
	"encoding/binary"
	"encoding/hex"

	"gno.land/p/g1pz0jmxzathsvfgkykscuugcz3vjq7xg5s9p7rw/foulbrew/groth16"
	hr "gno.land/p/g1pz0jmxzathsvfgkykscuugcz3vjq7xg5s9p7rw/foulbrew/hiddenrole"
)

// u256 writes a small value as a 32-byte field element.
func u256(v uint64) []byte {
	b := make([]byte, 32)
	binary.BigEndian.PutUint64(b[24:], v)
	return b
}

// field80 writes an 80-bit value (10 bytes) as a 32-byte field element.
func field80(v []byte) []byte {
	b := make([]byte, 32)
	copy(b[22:], v)
	return b
}

func decodeHex(s string, n int, what string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != n {
		panic("bad " + what)
	}
	return b
}

// checkTicket verifies a ticket proof against the table's seat commitments.
// It returns the ticket's 80-bit commitment (10 bytes).
func checkTicket(tableID uint64, seats [][]byte, nullifier []byte, commitHex string, proofHex string) []byte {
	commit := decodeHex(commitHex, 10, "ticket commitment")
	proof, ok := groth16.ParseProof(proofHex)
	if !ok {
		panic("bad proof encoding")
	}
	pub := [][]byte{nullifier, field80(commit), hr.Ctx(tableID, 0, hr.ModeTicket, nil)}
	pub = append(pub, hr.Pack80(seats)...)
	if !groth16.Verify(ticketKey, proof, pub) {
		panic("invalid ticket proof")
	}
	return commit
}

// checkMove verifies a night or reveal proof against the table state the realm holds.
func checkMove(tableID uint64, round uint16, mode uint8, roles []uint8, seats, tickets [][]byte, nullifier []byte, action uint64, proofHex string) {
	proof, ok := groth16.ParseProof(proofHex)
	if !ok {
		panic("bad proof encoding")
	}
	pub := [][]byte{nullifier, u256(action), hr.Ctx(tableID, round, mode, roles)}
	pub = append(pub, hr.Pack80(seats)...)
	pub = append(pub, hr.Pack80(tickets)...)
	if !groth16.Verify(moveKey, proof, pub) {
		panic("invalid move proof")
	}
}
