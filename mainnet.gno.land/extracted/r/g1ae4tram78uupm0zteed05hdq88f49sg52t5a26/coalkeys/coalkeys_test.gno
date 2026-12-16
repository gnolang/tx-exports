package coalkeys

import (
	"strings"
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// Tests run in source order and share realm state. owner = tvAddr00 (seal with sg), other = tvAddr01 (sg1).
var (
	sg    = newSigner("keys-owner", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24)
	sg1   = newSigner("keys-other", 0, 1)
	owner = tvAddr00
	other = tvAddr01
)

func TestSetupSeals(cur realm, t *testing.T) {
	begin()
	defer end()
	as(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	a, b := roots(sg)
	coalseal.SealWithKey(cross(cur), a, b)
	as(other)
	testing.SetRealm(testing.NewUserRealm(other))
	a, b = roots(sg1)
	coalseal.SealWithKey(cross(cur), a, b)
	// provisional seal: refused
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	e := keyEntry(900)
	mustAbort(t, "provisional", func() { Register(cross(cur), other, 0, e, signFor(sg1, other, 0, RegisterPayload(1, e))) })
	if BatchCount(other) != 0 {
		t.Fatal("nothing registered")
	}
	testing.SkipHeights(40) // the key seals are final
}

func TestRegisterOneKey(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer) // anyone may submit
	e := keyEntry(1)
	if n := Register(cross(cur), owner, 0, e, signFor(sg, owner, 0, RegisterPayload(1, e))); n != 1 {
		t.Fatal("first batch is 1")
	}
	if BatchCount(owner) != 1 || KeyCount(owner) != 1 || !coalseal.LeafUsed(owner, 0) {
		t.Fatal("counters")
	}
	got, h, ep, rev := Batch(owner, 1)
	if got != e || h == 0 || ep != 0 || rev {
		t.Fatal("Batch")
	}
	if !IsRegistered(owner, "ed25519", rawKey(1)) || IsRegistered(owner, "ed25519", rawKey(2)) {
		t.Fatal("IsRegistered")
	}
	if Render("")[:1] != "#" || !strings.Contains(Render("ai"), "\"live_keys\":1") {
		t.Fatal("render")
	}
}

func TestRegister128Keys(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	e := batchOf(100, 128)
	if n := Register(cross(cur), owner, 1, e, signFor(sg, owner, 1, RegisterPayload(2, e))); n != 2 {
		t.Fatal("second batch is 2")
	}
	if KeyCount(owner) != 129 || !IsRegistered(owner, "ed25519", rawKey(100)) || !IsRegistered(owner, "ed25519", rawKey(227)) || IsRegistered(owner, "ed25519", rawKey(228)) {
		t.Fatal("128 keys")
	}
	page := Render("account/" + string(owner) + "/batch/2")
	if n := strings.Count(page, "\n"); n > 140 || !strings.Contains(page, "ed25519, 32 bytes") {
		t.Fatal("batch page is bounded: " + itoa(int64(n)))
	}
}

func TestRegisterRefusals(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	e := batchOf(300, 2)
	good := signFor(sg, owner, 2, RegisterPayload(3, e))
	// wrong leaf: the proof is for leaf 2
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 3, e, good) })
	mustAbort(t, "leaf must be", func() { Register(cross(cur), owner, 64, e, good) })
	// a signature for another batch number is useless here (the payload carries n)
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 2, e, signFor(sg, owner, 2, RegisterPayload(4, e))) })
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 2, e, signFor(sg, owner, 2, RegisterPayload(2, e))) })
	// altered entry (one hex digit), same proof
	alt := strings.Replace(e, ":", ":", 1)
	alt = alt[:strings.Index(alt, "\n")-1] + "0" + alt[strings.Index(alt, "\n"):]
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 2, alt, good) })
	// another account's proof, and an unsealed account
	mustAbort(t, "rejected", func() { Register(cross(cur), other, 2, e, good) })
	mustAbort(t, "not sealed", func() { Register(cross(cur), tvAddr10, 2, e, good) })
	// truncated or empty proof
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 2, e, good[:100]) })
	mustAbort(t, "rejected", func() { Register(cross(cur), owner, 2, e, nil) })
	// coins attached to a direct call
	testing.SetOriginSend(chainCoins("ugnot", 5))
	mustAbort(t, "takes no coins", func() { Register(cross(cur), owner, 2, e, good) })
	mustAbort(t, "takes no coins", func() { Revoke(cross(cur), owner, 2, 1, good) })
	testing.SetOriginSend(nil)
	if BatchCount(owner) != 2 || coalseal.LeafUsed(owner, 2) {
		t.Fatal("a refused call must change nothing and burn no leaf")
	}
	// the untouched proof still works once; replaying it fails
	if Register(cross(cur), owner, 2, e, good) != 3 {
		t.Fatal("batch 3")
	}
	mustAbort(t, "", func() { Register(cross(cur), owner, 2, e, good) })
	if BatchCount(owner) != 3 {
		t.Fatal("replay must not add a batch")
	}
}

func TestEntryValidation(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	k := keyEntry(1)
	p := strings.Split(k, ":")
	sha, kc := p[2], p[3]
	bad := map[string]string{
		"empty":            "",
		"trailing newline": k + "\n",
		"leading newline":  "\n" + k,
		"empty line":       k + "\n\n" + keyEntry(2),
		"crlf":             k + "\r\n" + keyEntry(2),
		"duplicate":        k + "\n" + k,
		"duplicate apart":  k + "\n" + keyEntry(2) + "\n" + keyEntry(3) + "\n" + k,
		"out of order":     reversed(k, keyEntry(2)),
		"duplicate first":  keyEntry(2) + "\n" + k + "\n" + keyEntry(2),
		"129 entries":      batchOf(0, 129),
		"uppercase sha":    "ed25519:32:" + strings.ToUpper(sha) + ":" + kc,
		"uppercase kec":    "ed25519:32:" + sha + ":" + strings.ToUpper(kc),
		"short digest":     "ed25519:32:" + sha[1:] + ":" + kc,
		"non-hex digest":   "ed25519:32:" + "g" + sha[1:] + ":" + kc,
		"leading zero":     "ed25519:032:" + sha + ":" + kc,
		"zero length":      "ed25519:0:" + sha + ":" + kc,
		"length too big":   "ed25519:1000001:" + sha + ":" + kc,
		"huge length":      "ed25519:99999999999999999999:" + sha + ":" + kc,
		"negative length":  "ed25519:-5:" + sha + ":" + kc,
		"plus length":      "ed25519:+5:" + sha + ":" + kc,
		"empty length":     "ed25519::" + sha + ":" + kc,
		"empty algo":       ":32:" + sha + ":" + kc,
		"algo 33 chars":    strings.Repeat("a", 33) + ":32:" + sha + ":" + kc,
		"uppercase algo":   "Ed25519:32:" + sha + ":" + kc,
		"non-ascii algo":   "ed2551é:32:" + sha + ":" + kc,
		"space in algo":    "ed 25519:32:" + sha + ":" + kc,
		"missing field":    "ed25519:32:" + sha,
		"extra field":      k + ":x",
		"huge input":       strings.Repeat("a", 1000000),
		"many newlines":    strings.Repeat("\n", 5000),
	}
	for name, e := range bad {
		e := e
		mustAbort(t, "entries:", func() { Register(cross(cur), owner, 3, e, nil) })
		_ = name
	}
	// valid edges: algo of 32 chars with digits and hyphens, the largest length
	ok := strings.Repeat("a", 31) + "-:1000000:" + sha + ":" + kc
	if !validEntry(ok) || !validEntry("0-9:1:"+sha+":"+kc) {
		t.Fatal("valid edges")
	}
	if BatchCount(owner) != 3 {
		t.Fatal("nothing registered")
	}
}

func TestIsRegistered(cur realm, t *testing.T) {
	begin()
	defer end()
	k := rawKey(1)
	if !IsRegistered(owner, "ed25519", k) || !IsRegisteredDigest(owner, "ed25519", 32, sha(k), kec(k)) {
		t.Fatal("registered")
	}
	flip := append([]byte(nil), k...)
	flip[5] ^= 1
	for name, ok := range map[string]bool{
		"other algo":    IsRegistered(owner, "ed448", k),
		"other account": IsRegistered(other, "ed25519", k),
		"flipped key":   IsRegistered(owner, "ed25519", flip),
		"empty key":     IsRegistered(owner, "ed25519", nil),
		"huge key":      IsRegistered(owner, "ed25519", make([]byte, 1000001)),
		"bad algo":      IsRegistered(owner, "ED", k),
		"bad address":   IsRegistered(address("nope"), "ed25519", k),
		"wrong length":  IsRegisteredDigest(owner, "ed25519", 33, sha(k), kec(k)),
		"zero length":   IsRegisteredDigest(owner, "ed25519", 0, sha(k), kec(k)),
		"upper digest":  IsRegisteredDigest(owner, "ed25519", 32, strings.ToUpper(sha(k)), kec(k)),
		"swapped":       IsRegisteredDigest(owner, "ed25519", 32, kec(k), sha(k)),
		"garbage":       IsRegisteredDigest(owner, "a:b", 32, "x|y", "\n"),
	} {
		if ok {
			t.Fatal("must be false: " + name)
		}
	}
}

func TestRevoke(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	// batch 4 holds key 1 again (also in batch 1) and key 400
	e := joined(keyEntry(1), keyEntry(400))
	if Register(cross(cur), owner, 3, e, signFor(sg, owner, 3, RegisterPayload(4, e))) != 4 {
		t.Fatal("batch 4")
	}
	if KeyCount(owner) != 133 { // entries in live batches: 1 + 128 + 2 (batch 3) + 2 (batch 4)
		t.Fatal("live entries: " + itoa(KeyCount(owner)))
	}
	rv := signFor(sg, owner, 4, revokePayload(1))
	mustAbort(t, "no such batch", func() { Revoke(cross(cur), owner, 4, 0, rv) })
	mustAbort(t, "no such batch", func() { Revoke(cross(cur), owner, 4, 5, rv) })
	mustAbort(t, "no such batch", func() { Revoke(cross(cur), owner, 4, -1, rv) })
	mustAbort(t, "no such batch", func() { Revoke(cross(cur), tvAddr10, 4, 1, rv) })
	mustAbort(t, "rejected", func() { Revoke(cross(cur), owner, 4, 2, rv) }) // the proof is for batch 1
	mustAbort(t, "rejected", func() { Revoke(cross(cur), owner, 5, 1, rv) }) // and for leaf 4
	mustAbort(t, "no such batch", func() { Revoke(cross(cur), other, 4, 1, rv) })
	mustAbort(t, "rejected", func() { Revoke(cross(cur), owner, 4, 1, signFor(sg, owner, 4, "revoke:01")) })
	Revoke(cross(cur), owner, 4, 1, rv)
	// key 1 is still live through batch 4
	if !IsRegistered(owner, "ed25519", rawKey(1)) || KeyCount(owner) != 132 {
		t.Fatal("a key in two live batches survives revoking one")
	}
	_, _, _, rev := Batch(owner, 1)
	if !rev {
		t.Fatal("revoked flag")
	}
	// revoked twice: refused before the signature is looked at, and no leaf is burned
	mustAbort(t, "already revoked", func() { Revoke(cross(cur), owner, 5, 1, signFor(sg, owner, 5, revokePayload(1))) })
	if coalseal.LeafUsed(owner, 5) {
		t.Fatal("no leaf burned")
	}
	Revoke(cross(cur), owner, 5, 4, signFor(sg, owner, 5, revokePayload(4)))
	if IsRegistered(owner, "ed25519", rawKey(1)) || IsRegistered(owner, "ed25519", rawKey(400)) || KeyCount(owner) != 128+2 {
		t.Fatal("revoked keys: " + itoa(KeyCount(owner)))
	}
	if !IsRegistered(owner, "ed25519", rawKey(100)) {
		t.Fatal("other batches are untouched")
	}
	// the revoked batch is still readable, and a revoke signature is not a register signature
	if e2, _, _, r2 := Batch(owner, 4); e2 != e || !r2 {
		t.Fatal("batch kept")
	}
	if g, _, _, _ := Batch(owner, 9); g != "" {
		t.Fatal("missing batch")
	}
}

func TestManyBatchesAndRenderPages(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	for j := 0; j < 12; j++ {
		leaf := 6 + j
		n := BatchCount(owner) + 1
		e := keyEntry(1000 + j)
		Register(cross(cur), owner, int64(leaf), e, signFor(sg, owner, leaf, RegisterPayload(n, e)))
	}
	p1 := Render("account/" + string(owner))
	p2 := Render("account/" + string(owner) + "/2")
	if strings.Count(p1, "- [batch") != 10 || !strings.Contains(p1, "[older]") || strings.Count(p2, "- [batch") != 6 || strings.Contains(p2, "[older]") {
		t.Fatal("pages of 10: " + p1 + "|" + p2)
	}
	if !strings.Contains(p1, "batch 16") || !strings.Contains(Render("account/"+string(owner)+"/batch/1"), "REVOKED") {
		t.Fatal("newest first, revoked flag")
	}
}

func TestSealedStateKeysSecond(cur realm, t *testing.T) {
	begin()
	defer end()
	// the other account works with its own signer; a leaf used there is not used on owner
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	e := keyEntry(7)
	if Register(cross(cur), other, 0, e, signFor(sg1, other, 0, RegisterPayload(1, e))) != 1 || BatchCount(other) != 1 {
		t.Fatal("other account, its own counter from 1")
	}
	if IsRegistered(owner, "ed25519", rawKey(7)) {
		t.Fatal("accounts are separate")
	}
}

func TestRealmCallerMayForwardCoins(cur realm, t *testing.T) {
	begin()
	defer end()
	testing.SetOriginCaller(relayer)
	testing.SetOriginSend(chainCoins("ugnot", 5))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	// the guard (rule C) does not apply to a realm caller: the call fails later, on its own check
	mustAbort(t, "entries:", func() { Register(cross(cur), owner, 0, "", nil) })
	testing.SetOriginSend(nil)
}

func TestOtherAccountsProofIsUselessForRevoke(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	mustAbort(t, "rejected", func() { Revoke(cross(cur), other, 1, 1, signFor(sg, owner, 20, revokePayload(1))) })
	mustAbort(t, "rejected", func() { Revoke(cross(cur), other, 20, 1, signFor(sg, owner, 20, revokePayload(1))) })
}
