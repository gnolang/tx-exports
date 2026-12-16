package sealcore

import (
	"encoding/hex"
	"strings"
	"testing"
)

const testInstance = "gno.land/r/test/coalseal"
const testConsumer = "gno.land/r/test/consumer"

const (
	alice = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
)

func newRChain(t *testing.T, chainID string) *Registry {
	r, err := New(Config{Instance: testInstance, ChainID: chainID, N: 5, K: 40, D2: 20})
	if err != nil {
		t.Fatal(err.Error())
	}
	return r
}

func newR(t *testing.T) *Registry { return newRChain(t, tvChainID) }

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

func mustErrHas(t *testing.T, err error, substr, what string) {
	if err == nil {
		t.Fatal(what + ": expected an error containing: " + substr)
	}
	if !strings.Contains(err.Error(), substr) {
		t.Fatal(what + ": error " + err.Error() + " does not contain: " + substr)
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

// commitHex is the commit of an xpub (pub/chain) reveal; an ancestor reveal of
// the same account uses the same digest.
func commitHex(addr address, shaHex, kecHex, saltHex, pubHex, chainHex string) string {
	return hx(CommitHashXpub(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), XpubDigest(unhex(pubHex), unhex(chainHex))))
}

// ancCommitHex is the commit of an ancestor (Escalate) reveal: it binds the address, roots, salt, k and c.
func ancCommitHex(addr address, shaHex, kecHex, saltHex, kHex, cHex string) string {
	return hx(CommitHashAncestor(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), unhex(kHex), unhex(cHex)))
}

// ownerCommit commits the owner's roots (xpub account 0) at height h.
func (r *Registry) ownerCommit(t *testing.T, who address, sha, kec, salt string, h int64) {
	_, _, err := r.Commit(who, commitHex(tvAddr00, sha, kec, salt, tvAcct0Pub, tvAcct0Chain), h)
	mustOK(t, err, "commit xpub")
	r.ancCommit(t, who, sha, kec, salt, h)
}

// xpubOnlyCommit commits only the xpub reveal of roots at height h. This is what an attacker can
// honestly pre-date: the ancestor secret does not exist for them before the owner's reveal.
func (r *Registry) xpubOnlyCommit(t *testing.T, who address, sha, kec, salt string, h int64) {
	_, _, err := r.Commit(who, commitHex(tvAddr00, sha, kec, salt, tvAcct0Pub, tvAcct0Chain), h)
	mustOK(t, err, "commit xpub only")
}

// ancCommit commits the ancestor (Escalate) reveal of the owner's account 0, index 0.
func (r *Registry) ancCommit(t *testing.T, who address, sha, kec, salt string, h int64) {
	_, _, err := r.Commit(who, ancCommitHex(tvAddr00, sha, kec, salt, tvKCoin, tvCCoin), h)
	mustOK(t, err, "commit ancestor")
}

func xpubIn(caller address, sha, kec, salt string) XpubInput {
	return XpubInput{Caller: caller, Addr: tvAddr00, PubHex: tvAcct0Pub, ChainHex: tvAcct0Chain, Index: 0, RootShaHex: sha, RootKecHex: kec, SaltHex: salt}
}

func escIn(caller address, sha, kec, salt string) EscalateInput {
	return EscalateInput{Caller: caller, Addr: tvAddr00, KHex: tvKCoin, CHex: tvCCoin, Account: 0, Index: 0, RootShaHex: sha, RootKecHex: kec, SaltHex: salt}
}

func keyIn(caller address, sha, kec string) KeyInput {
	return KeyInput{Caller: caller, RootShaHex: sha, RootKecHex: kec}
}

// signAuth signs payload for consumer with leaf under the registry's CURRENT binding of addr.
func signAuth(t *testing.T, r *Registry, s *tsigner, addr address, consumer string, leaf int, payload string, now int64) []byte {
	b := r.Binding(addr, now)
	if !b.Bound {
		t.Fatal("signAuth: no binding")
	}
	msg := AuthMessage(r.Config().ChainID, r.Config().Instance, consumer, addr, b.RootShaHex, b.RootKecHex, b.Epoch, leaf, payload)
	return s.Sign([]byte(msg), leaf)
}
