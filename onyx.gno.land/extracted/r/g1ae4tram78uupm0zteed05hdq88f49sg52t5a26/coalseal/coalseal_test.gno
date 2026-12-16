package coalseal

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
)

// Tests run in source order and share realm state. TestGas* functions do one
// realm call each (plus negligible setup).

const consumer = "gno.land/r/test/consumer"

var (
	// thief: has the leaked key of tvAddr00. owner: has the seed (and the same key).
	sgThief = newSigner("thief", 0, 1)
	sgOwner = newSigner("owner", 0, 1, 2, 3, 63)
	sgNext  = newSigner("owner-next", 0, 1, 63)
	sgPlain = newSigner("plain", 0, 1)
	sgOwner10 = newSigner("owner-10", 0, 1, 2, 3, 63) // the owner's second account (tvAddr10) has roots of its own (R11)

	ownerSalt = fill32(0x51)
	thiefSalt = fill32(0x52)

	proofSpend []byte
	proofRot   []byte
)

var heightModel int64

func begin() {
	if heightModel > 0 {
		testing.SetHeight(heightModel)
	}
}

func end() { heightModel = runtime.ChainHeight() }

func as(who address) {
	testing.SetOriginCaller(who)
}



func roots(s *tsigner) (string, string) { return hx(s.rootSha), hx(s.rootKec) }

func msgFor(consumerPath string, addr address, rootSha string, epoch, leaf int, payload string) []byte {
	cs, ck := Roots(addr) // the registry's current roots of the account
	if rootSha != cs {
		panic("msgFor: roots out of step with the registry")
	}
	return []byte(sealcore.AuthMessage("dev", realmPath, consumerPath, addr, cs, ck, epoch, leaf, payload))
}

func TestParams(cur realm, t *testing.T) {
	begin()
	defer end()
	if k, d2, n := Windows(); k != 40 || d2 != 20 || n != 5 || network() != "LOCAL/TEST (dev)" {
		t.Fatal("test chain gets testnet windows")
	}
	if p := sealcore.ChainParams("gnoland-1"); p.K != 21600 || p.D2 != 1200 || p.W != 1200 {
		t.Fatal("mainnet params")
	}
	if !strings.Contains(Render(""), "What can go wrong") || !strings.Contains(Render(""), "Escalate") {
		t.Fatal("home must explain the risks")
	}
}

func TestMalformedInputEveryEntry(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	sha, kec := roots(sgOwner)
	good := fill32(0x33)
	for _, bad := range []string{"", "00", good[:62], good + "00", "zz" + good[2:], "0x" + good[:62]} {
		b := bad
		mustAbort(t, "", func() { SealWithKey(cross(cur), b, kec) })
		mustAbort(t, "", func() { SealWithKey(cross(cur), sha, b) })
		mustAbort(t, "", func() { Commit(cross(cur), b) })
		mustAbort(t, "", func() { SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, b, kec, ownerSalt) })
		mustAbort(t, "", func() { SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, b) })
		mustAbort(t, "", func() { Escalate(cross(cur), tvAddr00, b, tvCCoin, 0, 0, sha, kec, ownerSalt) })
		mustAbort(t, "", func() { Escalate(cross(cur), tvAddr00, tvKCoin, b, 0, 0, sha, kec, ownerSalt) })
	}
	mustAbort(t, "must be in 0..2147483647", func() { SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, -1, sha, kec, ownerSalt) })
	mustAbort(t, "must be in 0..2147483647", func() { SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 2147483648, sha, kec, ownerSalt) })
	mustAbort(t, "must be in 0..2147483647", func() { Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, -1, 0, sha, kec, ownerSalt) })
	mustAbort(t, "must be in 0..2147483647", func() { Escalate(cross(cur), tvAddr00, tvKCoin, tvCCoin, 0, 2147483648, sha, kec, ownerSalt) })
	mustAbort(t, "leaf must be", func() { Rotate(cross(cur), tvAddr00, sha, kec, -1, nil) })
	mustAbort(t, "leaf must be", func() { Rotate(cross(cur), tvAddr00, sha, kec, 64, nil) })
	mustAbort(t, "leaf 63", func() { Rotate(cross(cur), tvAddr00, sha, kec, 5, nil) })
	mustAbort(t, "not sealed", func() { Rotate(cross(cur), tvAddr00, sha, kec, 63, nil) })
	// Authorize: a user may not call it; as a realm, bad leaves and unsealed accounts abort
	mustAbort(t, "must be called by a realm", func() { Authorize(cross(cur), tvAddr00, 0, "x", nil) })
	testing.SetRealm(testing.NewCodeRealm(consumer))
	mustAbort(t, "leaf must be", func() { Authorize(cross(cur), tvAddr00, -1, "x", nil) })
	mustAbort(t, "leaf must be", func() { Authorize(cross(cur), tvAddr00, 64, "x", nil) })
	mustAbort(t, "reserved", func() { Authorize(cross(cur), tvAddr00, 63, "x", nil) })
	mustAbort(t, "not sealed", func() { Authorize(cross(cur), tvAddr00, 0, "x", nil) })
	mustAbort(t, "payload too long", func() { Authorize(cross(cur), tvAddr00, 0, strings.Repeat("x", 1025), nil) })
	// reads on an unknown account never panic
	if IsBound(tvAddr00) || IsSealed(tvAddr00) || NextLeaf(tvAddr00) != -1 || LeafMask(tvAddr00) != 0 || LeafUsed(tvAddr00, 70) || Epoch(tvAddr00) != 0 {
		t.Fatal("reads on an unbound account")
	}
	if k, h, f, fin := SealInfo(tvAddr00); k != "" || h != 0 || f != 0 || fin {
		t.Fatal("SealInfo on an unbound account")
	}
	if s, c := Roots(tvAddr00); s != "" || c != "" {
		t.Fatal("Roots on an unbound account")
	}
}

// Threat 1 and 2 through the real realm: a thief with the leaked key seals first
// (one transaction), the owner proves the seed and overturns it.
func TestGas01SealWithKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr00) // the thief signs with the leaked key
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	sha, kec := roots(sgThief)
	SealWithKey(cross(cur), sha, kec)
}

func TestKeySealState(cur realm, t *testing.T) {
	begin()
	defer end()
	if !IsBound(tvAddr00) || IsSealed(tvAddr00) {
		t.Fatal("bound but provisional")
	}
	kind, bh, fh, final := SealInfo(tvAddr00)
	if kind != "key" || bh != runtime.ChainHeight() || fh != bh+40 || final {
		t.Fatal("SealInfo")
	}
	// R1: a second key seal never replaces
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	s2, k2 := roots(sgOwner)
	mustAbort(t, "never replaces", func() { SealWithKey(cross(cur), s2, k2) })
	// a session-less relayer cannot seal someone else's account: SealWithKey seals the CALLER
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	if IsBound(bob) {
		t.Fatal("bob not bound yet")
	}
}

func TestGas02Commit(cur realm, t *testing.T) {
	begin()
	defer end()
	as(bob) // the owner commits from any wallet
	testing.SetRealm(testing.NewUserRealm(bob))
	s2, k2 := roots(sgOwner)
	h := Commit(cross(cur), commitHex(tvAddr00, s2, k2, ownerSalt, tvAcct0Pub, tvAcct0Chain))
	if h != runtime.ChainHeight() {
		t.Fatal("commit height")
	}
	ch := commitHex(tvAddr00, s2, k2, ownerSalt, tvAcct0Pub, tvAcct0Chain)
	found, rec, ready, now := CommitInfo(ch)
	if !found || rec != h || ready != h+5 || now != h {
		t.Fatal("CommitInfo right after the commit")
	}
	if f, _, _, _ := CommitInfo(fill32(0x77)); f {
		t.Fatal("CommitInfo of an unknown hash")
	}
	testing.SkipHeights(5)
	if _, _, ready2, now2 := CommitInfo(ch); now2 < ready2 {
		t.Fatal("CommitInfo: the commit must be old enough after 5 blocks")
	}
}

func TestXpubRefusedForRelayer(cur realm, t *testing.T) {
	begin()
	defer end()
	sha, kec := roots(sgOwner)
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "must be sent by the account itself", func() {
		SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, ownerSalt)
	})
}

func TestGas03SealWithXpub(cur realm, t *testing.T) {
	begin()
	defer end()
	sha, kec := roots(sgOwner)
	as(tvAddr00)
	testing.SetRealm(testing.NewUserRealm(tvAddr00))
	SealWithXpub(cross(cur), tvAddr00, tvAcct0Pub, tvAcct0Chain, 0, sha, kec, ownerSalt)
}

func TestXpubOverturnedTheThief(cur realm, t *testing.T) {
	begin()
	defer end()
	sha, kec := roots(sgOwner)
	kind, _, _, final := SealInfo(tvAddr00)
	rs, rk := Roots(tvAddr00)
	if kind != "xpub" || final || rs != sha || rk != kec {
		t.Fatal("the owner overturned the thief")
	}
	// neither the thief's keys nor the owner's can be used while provisional
	testing.SetRealm(testing.NewCodeRealm(consumer))
	pr := sgOwner.Sign(msgFor(consumer, tvAddr00, sha, 0, 0, "x"), 0)
	mustAbort(t, "provisional", func() { Authorize(cross(cur), tvAddr00, 0, "x", pr) })
	testing.SkipHeights(20)
	if !IsSealed(tvAddr00) {
		t.Fatal("final after D2")
	}
	proofSpend = sgOwner.Sign(msgFor(consumer, tvAddr00, sha, 0, 0, "spend:x:5"), 0)
}

func TestGas04Authorize(cur realm, t *testing.T) {
	begin()
	defer end()
	testing.SetRealm(testing.NewCodeRealm(consumer))
	Authorize(cross(cur), tvAddr00, 0, "spend:x:5", proofSpend)
}

func TestAuthorizeAccounting(cur realm, t *testing.T) {
	begin()
	defer end()
	if !LeafUsed(tvAddr00, 0) || LeafUsed(tvAddr00, 1) || NextLeaf(tvAddr00) != 1 || LeafMask(tvAddr00) != 1 {
		t.Fatal("leaf accounting")
	}
}

func TestAuthorizeRefusals(cur realm, t *testing.T) {
	begin()
	defer end()
	testing.SetRealm(testing.NewCodeRealm(consumer))
	mustAbort(t, "already used", func() { Authorize(cross(cur), tvAddr00, 0, "spend:x:5", proofSpend) })
	// another consumer realm cannot use the signature, nor another payload, nor another leaf
	sha, _ := roots(sgOwner)
	p1 := sgOwner.Sign(msgFor(consumer, tvAddr00, sha, 0, 1, "spend:x:6"), 1)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/evil"))
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 1, "spend:x:6", p1) })
	testing.SetRealm(testing.NewCodeRealm(consumer))
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 1, "spend:x:7", p1) })
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 2, "spend:x:6", p1) })
	mustAbort(t, "not sealed", func() { Authorize(cross(cur), tvAddr01, 1, "spend:x:6", p1) })
	// malformed proofs: wrong lengths, flipped byte
	for _, n := range []int{0, 1, 33151, 33153} {
		bad := make([]byte, n)
		mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 1, "spend:x:6", bad) })
	}
	flip := append([]byte(nil), p1...)
	flip[4000] ^= 1
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 1, "spend:x:6", flip) })
	if LeafUsed(tvAddr00, 1) {
		t.Fatal("a refused Authorize must not burn the leaf")
	}
	Authorize(cross(cur), tvAddr00, 1, "spend:x:6", p1) // the untouched proof still works once
	if LeafMask(tvAddr00) != 3 {
		t.Fatal("mask")
	}
	// an owner-signed message is not valid when only the realm path differs by a suffix
	p2 := sgOwner.Sign(msgFor(consumer+"x", tvAddr00, sha, 0, 2, "p"), 2)
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 2, "p", p2) })
}

func TestRotateRefusals(cur realm, t *testing.T) {
	begin()
	defer end()
	sha, _ := roots(sgOwner)
	nsha, nkec := roots(sgNext)
	proofRot = sgOwner.Sign(msgFor(realmPath, tvAddr00, sha, 0, 63, sealcore.RotatePayload(nsha, nkec)), 63)
	// same roots, swapped roots, wrong leaf are refused
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	osha, _ := roots(sgOwner)
	mustAbort(t, "already used", func() { Rotate(cross(cur), tvAddr00, osha, nkec, 63, proofRot) })
	mustAbort(t, "rejected", func() { Rotate(cross(cur), tvAddr00, nsha, fill32(0x99), 63, proofRot) })
	mustAbort(t, "leaf 63", func() { Rotate(cross(cur), tvAddr00, nsha, nkec, 3, proofRot) })
	if Epoch(tvAddr00) != 0 || LeafUsed(tvAddr00, 63) {
		t.Fatal("refused rotations must change nothing")
	}
}

func TestGas05Rotate(cur realm, t *testing.T) {
	begin()
	defer end()
	nsha, nkec := roots(sgNext)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Rotate(cross(cur), tvAddr00, nsha, nkec, 63, proofRot) // anyone may relay
}

func TestRotateEffects(cur realm, t *testing.T) {
	begin()
	defer end()
	nsha, nkec := roots(sgNext)
	rs, rk := Roots(tvAddr00)
	if rs != nsha || rk != nkec || Epoch(tvAddr00) != 1 || LeafMask(tvAddr00) != 0 || !IsSealed(tvAddr00) {
		t.Fatal("rotated")
	}
	k, _, _, final := SealInfo(tvAddr00)
	if k != "xpub" || !final {
		t.Fatal("tier is kept, seal stays final")
	}
	// the old signature and the rotation proof are dead
	testing.SetRealm(testing.NewCodeRealm(consumer))
	mustAbort(t, "rejected", func() { Authorize(cross(cur), tvAddr00, 0, "spend:x:5", proofSpend) })
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "", func() { Rotate(cross(cur), tvAddr00, nsha, nkec, 63, proofRot) })
	// new roots work at once
	testing.SetRealm(testing.NewCodeRealm(consumer))
	p := sgNext.Sign(msgFor(consumer, tvAddr00, nsha, 1, 0, "spend:y:1"), 0)
	Authorize(cross(cur), tvAddr00, 0, "spend:y:1", p)
	if LeafMask(tvAddr00) != 1 {
		t.Fatal("mask after rotation")
	}
}

// A plain key seal, never overturned, becomes final and works: the one-click path.
func TestPlainKeySealFlow(cur realm, t *testing.T) {
	begin()
	defer end()
	as(tvAddr01)
	testing.SetRealm(testing.NewUserRealm(tvAddr01))
	sha, kec := roots(sgPlain)
	SealWithKey(cross(cur), sha, kec)
	testing.SetRealm(testing.NewCodeRealm(consumer))
	p := sgPlain.Sign(msgFor(consumer, tvAddr01, sha, 0, 0, "spend:z:1"), 0)
	mustAbort(t, "provisional", func() { Authorize(cross(cur), tvAddr01, 0, "spend:z:1", p) })
	testing.SkipHeights(39)
	mustAbort(t, "provisional", func() { Authorize(cross(cur), tvAddr01, 0, "spend:z:1", p) })
	testing.SkipHeights(1)
	Authorize(cross(cur), tvAddr01, 0, "spend:z:1", p)
	// a final key seal cannot be overturned even with the seed (R5)
	as(bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	nsha, nkec := roots(sgNext)
	Commit(cross(cur), commitHex(tvAddr01, nsha, nkec, ownerSalt, tvAcct0Pub, tvAcct0Chain))
	testing.SkipHeights(5)
	mustAbort(t, "final", func() { Escalate(cross(cur), tvAddr01, tvKCoin, tvCCoin, 0, 1, nsha, nkec, ownerSalt) })
	as(tvAddr01)
	testing.SetRealm(testing.NewUserRealm(tvAddr01))
	mustAbort(t, "final", func() { SealWithXpub(cross(cur), tvAddr01, tvAcct0Pub, tvAcct0Chain, 1, nsha, nkec, ownerSalt) })
}

func TestEscalatePrepare(cur realm, t *testing.T) {
	begin()
	defer end()
	// a fresh account (tvAddr10 is m/44'/118'/1'/0/0) sealed hostile by key, answered by Escalate from a relayer
	as(tvAddr10)
	testing.SetRealm(testing.NewUserRealm(tvAddr10))
	// the thief's roots of tvAddr00 are bound to that address for good (R11): this one needs roots of its own
	tsha, tkec := roots(newSigner("thief-10", 0, 1))
	SealWithKey(cross(cur), tsha, tkec)
	osha, okec := roots(sgOwner10)
	as(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), ancCommitHex(tvAddr10, osha, okec, ownerSalt, tvKCoin, tvCCoin)) // the ancestor commit binds the address, roots, salt, k and c
	testing.SkipHeights(5)
}

func TestGas06Escalate(cur realm, t *testing.T) {
	begin()
	defer end()
	osha, okec := roots(sgOwner10)
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Escalate(cross(cur), tvAddr10, tvKCoin, tvCCoin, 1, 0, osha, okec, ownerSalt)
}

func TestEscalateEffects(cur realm, t *testing.T) {
	begin()
	defer end()
	osha, _ := roots(sgOwner10)
	kind, _, _, final := SealInfo(tvAddr10)
	rs, _ := Roots(tvAddr10)
	if kind != "ancestor" || final || rs != osha {
		t.Fatal("ancestor overturn")
	}
}

func TestRenderPaths(cur realm, t *testing.T) {
	begin()
	defer end()
	checks := map[string]string{
		"":                            "Seal your account against a quantum break",
		"import":                      "coalseal.Authorize(cross(cur)",
		"account/" + string(tvAddr00): "xpub proof, FINAL since block",
		"account/" + string(tvAddr10): "ancestor proof, provisional",
		"account/" + string(bob):      "Not sealed",
		"sealed":                      "| xpub | final |",
		"events":                      "rotate",
		"events/3":                    "None yet",
		"commit/" + fill32(0xee):      "No commit",
		"ai":                          "\"proof_bytes\":33152",
		"nope":                        "Not found",
		"sealed/x":                    "Not found",
		"sealed/0":                    "Not found",
	}
	for p, want := range checks {
		if !strings.Contains(Render(p), want) {
			t.Fatal("Render(" + p + ") missing " + want + " :: " + Render(p))
		}
	}
	ai := Render("ai")
	for _, want := range []string{"\"K\":40", "\"D2\":20", "\"W\":30", "\"rotations\":1", "\"leaves_used\":"} {
		if !strings.Contains(ai, want) {
			t.Fatal("ai json missing " + want + " :: " + ai)
		}
	}
	if !strings.HasPrefix(ai, "{") || !strings.HasSuffix(ai, "}") || strings.Count(ai, "{") != strings.Count(ai, "}") {
		t.Fatal("ai json shape")
	}
}
