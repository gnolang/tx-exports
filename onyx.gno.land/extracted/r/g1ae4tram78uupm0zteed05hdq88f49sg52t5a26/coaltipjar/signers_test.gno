package coaltipjar

import (
	"crypto/keccak256"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/qrc"
)

// Test addresses with no key relation to the vectors (bech32 of "name____...").
const (
	alice   = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob     = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	carol   = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94")
	relayer = address("g1wfjkcctev4e97h6lta047h6lta047h6lyh98u9")
	fresh   = address("g1veex2umgta047h6lta047h6lta047h6lthkk3k")
)

func abortMsg(r any) string {
	switch x := r.(type) {
	case string:
		return x
	case error:
		return x.Error()
	}
	return "?"
}

func mustAbort(t *testing.T, substr string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatal("expected abort containing: " + substr)
	}
	if !strings.Contains(abortMsg(r), substr) {
		t.Fatal("abort: " + abortMsg(r) + " | want: " + substr)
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

func commitHex(addr address, shaHex, kecHex, saltHex, pubHex, chainHex string) string {
	return hx(qrc.CommitHash(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), qrc.XpubDigest(unhex(pubHex), unhex(chainHex))))
}

// ---- test-only Lamport SIGNER (format of gno/p/lamport README); leaves 0..3
// are real one-time keys, the rest filler. Verification is the real package.

type lsigner struct {
	seed             []byte
	treeSha, treeKec [][][]byte
	rootSha, rootKec []byte
}

func lsk(seed []byte, leaf, j int) []byte {
	b := append([]byte("coalmine/lamport/sk"), seed...)
	b = append(b, byte(leaf), byte(j>>8), byte(j))
	s := sha256.Sum256(b)
	return s[:]
}

func lsha(b []byte) []byte { s := sha256.Sum256(b); return s[:] }
func lkec(b []byte) []byte { s := keccak256.Sum256(b); return s[:] }

func buildTree(h func([]byte) []byte, leaves [][]byte) [][][]byte {
	levels := [][][]byte{leaves}
	level := leaves
	for len(level) > 1 {
		var next [][]byte
		for i := 0; i < len(level); i += 2 {
			b := append([]byte{1}, level[i]...)
			b = append(b, level[i+1]...)
			next = append(next, h(b))
		}
		levels = append(levels, next)
		level = next
	}
	return levels
}

func newSigner(tag string) *lsigner {
	s := &lsigner{seed: lsha([]byte(tag))}
	var ls, lk [][]byte
	for i := 0; i < lamport.Leaves; i++ {
		if i < 4 {
			var pk []byte
			for j := 0; j < 512; j++ {
				pk = append(pk, lamport.Element(lsk(s.seed, i, j))...)
			}
			ls = append(ls, lsha(append([]byte{0}, pk...)))
			lk = append(lk, lkec(append([]byte{0}, pk...)))
		} else {
			f := append(append([]byte("filler"), s.seed...), byte(i))
			ls = append(ls, lsha(f))
			lk = append(lk, lkec(f))
		}
	}
	s.treeSha, s.treeKec = buildTree(lsha, ls), buildTree(lkec, lk)
	s.rootSha, s.rootKec = s.treeSha[6][0], s.treeKec[6][0]
	return s
}

func (s *lsigner) Sha() string { return hx(s.rootSha) }
func (s *lsigner) Kec() string { return hx(s.rootKec) }

func (s *lsigner) Sign(msg string, leaf int) qrc.Proof {
	d := lamport.Digest([]byte(msg))
	var sig, other, ps, pk []byte
	for i := 0; i < 256; i++ {
		b := int(d[i/8]>>(7-uint(i%8))) & 1
		sig = append(sig, lsk(s.seed, leaf, 2*i+b)...)
		other = append(other, lamport.Element(lsk(s.seed, leaf, 2*i+1-b))...)
	}
	pos := leaf
	for l := 0; l < lamport.Depth; l++ {
		ps = append(ps, s.treeSha[l][pos^1]...)
		pk = append(pk, s.treeKec[l][pos^1]...)
		pos >>= 1
	}
	return qrc.Proof{SigHex: hx(sig), OtherHex: hx(other), PathShaHex: hx(ps), PathKecHex: hx(pk)}
}
