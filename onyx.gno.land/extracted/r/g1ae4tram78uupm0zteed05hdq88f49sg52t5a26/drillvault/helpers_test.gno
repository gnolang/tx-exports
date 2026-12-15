package drillvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/keccak256"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/vaultcore"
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

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func realmAddr() address { return chain.PackageAddress(realmPath) }

func chainCoins(denom string, amt int64) chain.Coins { return chain.Coins{{denom, amt}} }

// Callers. testing.SetRealm only affects the frame that calls it, so every
// test also calls testing.SetRealm(testing.NewUserRealm(who)) itself; as()
// sets the tx-level origin and -send. The harness does not move -send coins,
// so payable calls also issue the coins to the realm.
// The harness gives every Test* function a fresh context (mock bank, block
// height) while realm state persists. begin/end carry the realm's own bank
// balance and the height from one test to the next, as a chain would.
var (
	bankModel   int64
	heightModel int64
)

func begin() {
	if heightModel > 0 {
		testing.SetHeight(heightModel)
	}
	if bankModel > 0 {
		testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", bankModel}})
	}
}

func end() {
	bankModel = bal(realmAddr())
	heightModel = runtime.ChainHeight()
}

func as(who address) {
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
}

func asPaying(who address, amount int64) {
	as(who)
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", amount}})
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

func commitHex(addr address, rootHex, saltHex, pubHex, chainHex string) string {
	return hx(vaultcore.CommitHash(addr, unhex(rootHex), unhex(saltHex), vaultcore.XpubDigest(unhex(pubHex), unhex(chainHex))))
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

func (s *lsigner) RootHex() string { return hx(vaultcore.LamportRoot(s.rootSha, s.rootKec)) }

func (s *lsigner) Sign(msg string, leaf int) vaultcore.LamportProof {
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
	return vaultcore.LamportProof{
		SigHex: hx(sig), OtherHex: hx(other), PathShaHex: hx(ps), PathKecHex: hx(pk),
		RootShaHex: hx(s.rootSha), RootKecHex: hx(s.rootKec),
	}
}
