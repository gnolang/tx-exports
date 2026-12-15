package vaultcore

import (
	"crypto/keccak256"
	"crypto/sha256"
	"encoding/hex"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport"
)

const testInstance = "gno.land/r/test/vault"

func testCfg() Config {
	return Config{Instance: testInstance, Label: "TEST", W: 30, N: 5, D2: 20, MaxPending: 8}
}

func newV(t *testing.T) *Vault {
	v, err := New(testCfg())
	if err != nil {
		t.Fatal(err.Error())
	}
	return v
}

func mustOK(t *testing.T, err error, what string) {
	if err != nil {
		t.Fatal(what + ": unexpected error: " + err.Error())
	}
}

func mustErr(t *testing.T, err error, what string) {
	if err == nil {
		t.Fatal(what + ": expected an error")
	}
}

func mustInv(t *testing.T, v *Vault) {
	if err := v.CheckInvariants(); err != nil {
		t.Fatal("invariant: " + err.Error())
	}
}

func hx(b []byte) string { return hex.EncodeToString(b) }

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func fill32(c byte) string {
	b := make([]byte, 32)
	for i := range b {
		b[i] = c
	}
	return hx(b)
}

// commitHex computes the commit for an xpub (pub/chain) reveal.
func commitHex(addr address, rootHex, saltHex, pubHex, chainHex string) string {
	return hx(CommitHash(addr, unhex(rootHex), unhex(saltHex), XpubDigest(unhex(pubHex), unhex(chainHex))))
}

// ---- test-only Lamport SIGNER (format of gno/p/lamport README). Verification
// in the code under test is the real lamport package. Only leaves 0..3 are
// real one-time keys; the other leaves are fixed filler hashes, which keeps
// signer gas low while giving a consistent root.

type lsigner struct {
	seed    []byte
	leafSha [][]byte
	leafKec [][]byte
	rootSha []byte
	rootKec []byte
	treeSha [][][]byte
	treeKec [][][]byte
}

const realLeaves = 4

func lsk(seed []byte, leaf, j int) []byte {
	b := append([]byte("coalmine/lamport/sk"), seed...)
	b = append(b, byte(leaf), byte(j>>8), byte(j))
	s := sha256.Sum256(b)
	return s[:]
}

func lshaS(b []byte) []byte { s := sha256.Sum256(b); return s[:] }
func lkec(b []byte) []byte  { s := keccak256.Sum256(b); return s[:] }

func lpk(seed []byte, leaf int) []byte {
	var pk []byte
	for j := 0; j < 512; j++ {
		pk = append(pk, lamport.Element(lsk(seed, leaf, j))...)
	}
	return pk
}

func buildTree(h func([]byte) []byte, leaves [][]byte) [][][]byte {
	levels := [][][]byte{leaves}
	cur := leaves
	for len(cur) > 1 {
		var next [][]byte
		for i := 0; i < len(cur); i += 2 {
			b := append([]byte{1}, cur[i]...)
			b = append(b, cur[i+1]...)
			next = append(next, h(b))
		}
		levels = append(levels, next)
		cur = next
	}
	return levels
}

func newSigner(tag string) *lsigner {
	s := &lsigner{seed: lshaS([]byte(tag))}
	for i := 0; i < lamport.Leaves; i++ {
		if i < realLeaves {
			pk := lpk(s.seed, i)
			s.leafSha = append(s.leafSha, lshaS(append([]byte{0}, pk...)))
			s.leafKec = append(s.leafKec, lkec(append([]byte{0}, pk...)))
		} else {
			f := append([]byte("filler"), s.seed...)
			f = append(f, byte(i))
			s.leafSha = append(s.leafSha, lshaS(f))
			s.leafKec = append(s.leafKec, lkec(f))
		}
	}
	s.treeSha = buildTree(lshaS, s.leafSha)
	s.treeKec = buildTree(lkec, s.leafKec)
	s.rootSha = s.treeSha[len(s.treeSha)-1][0]
	s.rootKec = s.treeKec[len(s.treeKec)-1][0]
	return s
}

// RootHex is the 32-byte root bound by Claim/Escalate.
func (s *lsigner) RootHex() string { return hx(LamportRoot(s.rootSha, s.rootKec)) }

func (s *lsigner) Sign(msg string, leaf int) LamportProof {
	if leaf >= realLeaves {
		panic("test signer: leaf not real")
	}
	d := lamport.Digest([]byte(msg))
	var sig, other []byte
	for i := 0; i < 256; i++ {
		b := int(d[i/8]>>(7-uint(i%8))) & 1
		sig = append(sig, lsk(s.seed, leaf, 2*i+b)...)
		other = append(other, lamport.Element(lsk(s.seed, leaf, 2*i+1-b))...)
	}
	var ps, pk []byte
	pos := leaf
	for l := 0; l < lamport.Depth; l++ {
		ps = append(ps, s.treeSha[l][pos^1]...)
		pk = append(pk, s.treeKec[l][pos^1]...)
		pos >>= 1
	}
	return LamportProof{
		SigHex: hx(sig), OtherHex: hx(other), PathShaHex: hx(ps), PathKecHex: hx(pk),
		RootShaHex: hx(s.rootSha), RootKecHex: hx(s.rootKec),
	}
}
