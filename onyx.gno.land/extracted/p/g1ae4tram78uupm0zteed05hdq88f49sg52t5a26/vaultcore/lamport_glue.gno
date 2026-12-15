package vaultcore

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport"
)

// LamportProof is a dual-root Lamport signature in the byte format of
// gno.land/p/.../lamport (README.md), hex encoded.
type LamportProof struct {
	SigHex     string // 256*32 bytes: revealed preimages
	OtherHex   string // 256*32 bytes: unrevealed public elements
	PathShaHex string // 6*32 bytes
	PathKecHex string // 6*32 bytes
	RootShaHex string // 32 bytes
	RootKecHex string // 32 bytes
}

// LamportRoot is the 32-byte root bound by Claim/Escalate:
// sha256(rootSha || rootKec) of the dual-root Lamport key set.
func LamportRoot(rootSha, rootKec []byte) []byte {
	buf := make([]byte, 0, 64)
	buf = append(buf, rootSha...)
	buf = append(buf, rootKec...)
	s := sha256.Sum256(buf)
	return s[:]
}

// verifyLamport checks that the proof's roots hash to the bound root and that
// the signature over msg verifies at leaf under both roots.
func verifyLamport(rootHex string, leaf int, msg []byte, p LamportProof) error {
	rs, err := decodeHexN(p.RootShaHex, lamport.HashLen, "rootSha")
	if err != nil {
		return err
	}
	rk, err := decodeHexN(p.RootKecHex, lamport.HashLen, "rootKec")
	if err != nil {
		return err
	}
	want, err := hex.DecodeString(rootHex)
	if err != nil || !bytes.Equal(LamportRoot(rs, rk), want) {
		return errors.New("sha256(rootSha||rootKec) is not the bound root")
	}
	sig, err := decodeHexN(p.SigHex, lamport.SigLen, "sig")
	if err != nil {
		return err
	}
	other, err := decodeHexN(p.OtherHex, lamport.OtherLen, "other")
	if err != nil {
		return err
	}
	ps, err := decodeHexN(p.PathShaHex, lamport.PathLen, "pathSha")
	if err != nil {
		return err
	}
	pk, err := decodeHexN(p.PathKecHex, lamport.PathLen, "pathKec")
	if err != nil {
		return err
	}
	if leaf < 0 || leaf >= lamport.Leaves {
		return errors.New("leaf out of range")
	}
	return lamport.Check(msg, uint8(leaf), sig, other, ps, pk, rs, rk)
}
