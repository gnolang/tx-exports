package coalvault

import (
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport2"
	"crypto/sha256"
)

// Test-only signer. Secrets come from a plain SHA-256 derivation: the verifier
// does not care how secrets are made, and the real HMAC-SHA512 derivation is
// checked against the Go tool in vectors_test.gno. lamport2.Leaves in `real` are true
// keys; every other leaf is a filler hash (it only fills the Merkle tree).

type tsigner struct {
	seed             []byte
	real             []int
	treeSha, treeKec [][][]byte
	rootSha, rootKec []byte
}

func tsum(b []byte) []byte { s := sha256.Sum256(b); return s[:] }

func tsk(seed []byte, kec bool, leaf, j int) []byte {
	t := byte(0)
	if kec {
		t = 1
	}
	b := append([]byte("lamport2/test-secret"), seed...)
	b = append(b, t, byte(leaf), byte(j>>8), byte(j))
	return tsum(b)
}

func tbuild(kec bool, leaves [][]byte) [][][]byte {
	levels := [][][]byte{leaves}
	level := leaves
	for len(level) > 1 {
		var next [][]byte
		for i := 0; i < len(level); i += 2 {
			b := append([]byte{1}, level[i]...)
			b = append(b, level[i+1]...)
			next = append(next, lamport2.Hash(kec, b))
		}
		levels = append(levels, next)
		level = next
	}
	return levels
}

func tpk(seed []byte, kec bool, leaf int) []byte {
	pk := []byte{0}
	for j := 0; j < 512; j++ {
		pk = append(pk, lamport2.Hash(kec, tsk(seed, kec, leaf, j))...)
	}
	return pk
}

func newSigner(tag string, real ...int) *tsigner {
	s := &tsigner{seed: tsum([]byte(tag)), real: real}
	for k := 0; k < 2; k++ {
		kec := k == 1
		var ls [][]byte
		for i := 0; i < lamport2.Leaves; i++ {
			isReal := false
			for _, r := range real {
				if r == i {
					isReal = true
				}
			}
			if isReal {
				ls = append(ls, lamport2.Hash(kec, tpk(s.seed, kec, i)))
			} else {
				ls = append(ls, lamport2.Hash(kec, append(append([]byte("filler"), s.seed...), byte(i))))
			}
		}
		if kec {
			s.treeKec = tbuild(true, ls)
			s.rootKec = s.treeKec[6][0]
		} else {
			s.treeSha = tbuild(false, ls)
			s.rootSha = s.treeSha[6][0]
		}
	}
	return s
}

// Sign returns the proof bytes of msg signed by `leaf` (a real leaf).
func (s *tsigner) Sign(msg []byte, leaf int) []byte {
	ok := false
	for _, r := range s.real {
		if r == leaf {
			ok = true
		}
	}
	if !ok {
		panic("test signer: leaf is not a real key")
	}
	var proof []byte
	for k := 0; k < 2; k++ {
		kec := k == 1
		d := lamport2.Hash(kec, msg)
		var sig, other, path []byte
		for i := 0; i < lamport2.Bits; i++ {
			b := int(d[i>>3]>>(7-uint(i&7))) & 1
			sig = append(sig, tsk(s.seed, kec, leaf, 2*i+b)...)
			other = append(other, lamport2.Hash(kec, tsk(s.seed, kec, leaf, 2*i+1-b))...)
		}
		tree := s.treeSha
		if kec {
			tree = s.treeKec
		}
		pos := leaf
		for l := 0; l < lamport2.Depth; l++ {
			path = append(path, tree[l][pos^1]...)
			pos >>= 1
		}
		proof = append(proof, sig...)
		proof = append(proof, other...)
		proof = append(proof, path...)
	}
	return proof
}
