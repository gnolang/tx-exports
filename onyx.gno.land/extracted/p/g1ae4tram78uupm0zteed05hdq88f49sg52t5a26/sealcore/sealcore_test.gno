package sealcore

import (
	"strings"
	"testing"
)

// Four independent root sets. Leaves 0..3 of each are real one-time keys.
var (
	sgA = newSigner("A", 0, 1, 2, 3, 63)
	sgB = newSigner("B", 0, 1, 2, 3, 63)
	sgC = newSigner("C", 0, 1, 2, 3, 63)
	sgD = newSigner("D", 0, 1, 2, 3, 63)
)

func roots(s *tsigner) (string, string) { return hx(s.rootSha), hx(s.rootKec) }

func salt(n byte) string { return fill32(0x40 + n) }

func TestChainParams(t *testing.T) {
	for _, id := range []string{"onyx-1", "dev", "test", "staging"} {
		if p := ChainParams(id); p.K != 40 || p.D2 != 20 || p.W != 30 || !IsTestnet(id) {
			t.Fatal("testnet params for " + id)
		}
	}
	// mainnet and ANY unknown id get the long windows: the safe failure mode
	for _, id := range []string{"gnoland-1", "gnoland1", "gnoland-2", "", "some-new-chain"} {
		if p := ChainParams(id); p.K != 21600 || p.D2 != 1200 || p.W != 1200 || IsTestnet(id) {
			t.Fatal("mainnet params for " + id)
		}
	}
}

func TestConfigValidation(t *testing.T) {
	for _, c := range []Config{
		{Instance: "x", ChainID: "dev", N: 0, K: 5, D2: 5}, {Instance: "x", ChainID: "dev", N: 5, K: 0, D2: 5},
		{Instance: "x", ChainID: "dev", N: 5, K: 5, D2: 0}, {Instance: "", ChainID: "dev", N: 5, K: 5, D2: 5},
		{Instance: "x", ChainID: "", N: 5, K: 5, D2: 5},
	} {
		if _, err := New(c); err == nil {
			t.Fatal("bad config accepted")
		}
	}
}

func TestCommitRules(t *testing.T) {
	r := newR(t)
	_, _, err := r.Commit(alice, "zz", 100)
	mustErr(t, err, "bad hex")
	_, _, err = r.Commit(alice, fill32(1)[:62], 100)
	mustErr(t, err, "short hash")
	_, _, err = r.Commit(alice, "0x"+fill32(1), 100)
	mustErr(t, err, "0x prefix is not accepted")
	_, _, err = r.Commit(alice, " "+fill32(1)[:62]+" ", 100)
	mustErr(t, err, "spaces are not accepted")
	c, created, err := r.Commit(alice, fill32(7), 100)
	mustOK(t, err, "commit")
	if !created || c.Height != 100 || c.Committer != alice {
		t.Fatal("commit record")
	}
	c, created, err = r.Commit(bob, strings.ToUpper(fill32(7)), 105)
	mustOK(t, err, "recommit, upper case")
	if created || c.Height != 100 || c.Committer != alice {
		t.Fatal("earliest commit must be kept")
	}
	if !r.GetCommit(fill32(7)).Found || r.GetCommit(fill32(8)).Found || r.GetCommit("nothex").Found {
		t.Fatal("GetCommit")
	}
}

// Every entry point refuses malformed input with an error, never a panic, and changes nothing.
func TestMalformedInputEveryEntry(t *testing.T) {
	r := newR(t)
	sha, kec := roots(sgA)
	good := fill32(0x33)
	for _, bad := range []string{"", "00", good[:62], good + "00", "zz" + good[2:], "0x" + good[:62], " " + good[:63]} {
		_, err := r.SealWithKey(keyIn(tvAddr00, bad, kec), 100)
		mustErr(t, err, "SealWithKey bad rootSha "+bad)
		_, err = r.SealWithKey(keyIn(tvAddr00, sha, bad), 100)
		mustErr(t, err, "SealWithKey bad rootKec "+bad)
		_, _, err = r.Commit(alice, bad, 100)
		mustErr(t, err, "Commit bad hash "+bad)
	}
	_, err := r.SealWithKey(keyIn(address(""), sha, kec), 100)
	mustErr(t, err, "SealWithKey empty caller")
	_, err = r.SealWithKey(keyIn(address("g1notanaddress"), sha, kec), 100)
	mustErr(t, err, "SealWithKey bad caller")

	r.ownerCommit(t, bob, sha, kec, salt(1), 100)
	okx := xpubIn(tvAddr00, sha, kec, salt(1))
	variants := []XpubInput{okx, okx, okx, okx, okx, okx, okx, okx, okx, okx}
	variants[0].PubHex = "02"
	variants[1].ChainHex = "xyz"
	variants[2].RootShaHex = ""
	variants[3].SaltHex = fill32(1) + "00"
	variants[4].Index = 0x80000000
	variants[5].Addr = address("g1notanaddress")
	variants[6].RootKecHex = "00"
	variants[7].Addr = address("")
	variants[8].PubHex = strings.Repeat("00", 33)
	variants[9].ChainHex = strings.Repeat("00", 31)
	for i, v := range variants {
		_, err = r.SealWithXpub(v, 200)
		mustErr(t, err, "SealWithXpub variant "+string(rune('0'+i)))
	}
	oke := escIn(tvAddr00, sha, kec, salt(1))
	ev := []EscalateInput{oke, oke, oke, oke, oke, oke, oke, oke}
	ev[0].KHex = "00"
	ev[1].CHex = "gg"
	ev[2].RootShaHex = ""
	ev[3].SaltHex = "01"
	ev[4].Account = 0x80000000
	ev[5].Index = 0x80000000
	ev[6].Addr = address("nope")
	ev[7].KHex = strings.Repeat("00", 32) // k = 0 is out of range
	for i, v := range ev {
		_, err = r.Escalate(v, 200)
		mustErr(t, err, "Escalate variant "+string(rune('0'+i)))
	}
	// Authorize and Rotate on an unbound account, and with garbage arguments
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, "x", nil, 200), "not sealed", "authorize unbound")
	mustErrHas(t, r.Authorize(tvAddr00, 63, testConsumer, "x", nil, 200), "reserved", "leaf 63 is reserved for Rotate")
	mustErrHas(t, r.Authorize(tvAddr00, -1, testConsumer, "x", nil, 200), "leaf must be", "authorize leaf -1")
	mustErrHas(t, r.Authorize(tvAddr00, 64, testConsumer, "x", nil, 200), "leaf must be", "authorize leaf 64")
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, strings.Repeat("x", MaxPayload+1), nil, 200), "payload too long", "payload cap")
	_, err = r.Rotate(RotateInput{Caller: alice, Addr: tvAddr00, NewShaHex: sha, NewKecHex: kec, Leaf: 63}, 200)
	mustErr(t, err, "rotate unbound")
	_, err = r.Rotate(RotateInput{Caller: alice, Addr: address("zz"), NewShaHex: sha, NewKecHex: kec}, 200)
	mustErr(t, err, "rotate bad address")
	_, err = r.Rotate(RotateInput{Caller: alice, Addr: tvAddr00, NewShaHex: "00", NewKecHex: kec}, 200)
	mustErr(t, err, "rotate bad roots")
	if r.Totals().Sealed != 0 || r.Totals().Events != 0 || r.Totals().Commits != 2 {
		t.Fatal("malformed input must change nothing")
	}
	if r.NextLeaf(tvAddr00) != -1 || r.LeafUsed(tvAddr00, 0) || r.LeafUsed(tvAddr00, 99) {
		t.Fatal("reads on an unbound account")
	}
}

// R1: SealWithKey works only when the account has no binding, and never replaces anything.
func TestR1KeySealOnlyWhenUnbound(t *testing.T) {
	r := newR(t)
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	// a session key is refused
	in := keyIn(tvAddr00, a, ak)
	in.IsSession = true
	_, err := r.SealWithKey(in, 100)
	mustErrHas(t, err, "session", "session key")
	if r.IsBound(tvAddr00) {
		t.Fatal("nothing may be bound")
	}
	v, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "first key seal")
	if !v.Bound || v.Final || v.Kind != KindKey || v.Tier != TierKey || v.BindHeight != 100 || v.FinalHeight != 140 || v.CommitHeight != 0 || v.Claimer != tvAddr00 {
		t.Fatal("binding view")
	}
	// provisional: refused, with other roots, with the same roots
	_, err = r.SealWithKey(keyIn(tvAddr00, b, bk), 101)
	mustErrHas(t, err, "never replaces", "second key seal, other roots")
	_, err = r.SealWithKey(keyIn(tvAddr00, a, ak), 101)
	mustErrHas(t, err, "never replaces", "second key seal, same roots")
	// final: refused
	_, err = r.SealWithKey(keyIn(tvAddr00, b, bk), 140)
	mustErrHas(t, err, "never replaces", "key seal on a final binding")
	if cur := r.Binding(tvAddr00, 140); cur.RootShaHex != a || !cur.Final {
		t.Fatal("binding must be unchanged")
	}
	// a seed-tier binding (provisional) also blocks a key seal: it never replaces anything
	r2 := newR(t)
	r2.ownerCommit(t, bob, b, bk, salt(1), 100)
	_, err = r2.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 110)
	mustOK(t, err, "xpub seal")
	_, err = r2.SealWithKey(keyIn(tvAddr00, a, ak), 111)
	mustErrHas(t, err, "never replaces", "key seal over xpub")
	if err := r.CheckInvariants(200); err != nil {
		t.Fatal(err.Error())
	}
}

// R2: a tier 1 or 2 proof replaces any lower tier while that binding is not final,
// whatever the commit order.
func TestR2HigherTierReplacesProvisional(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)

	// key -> xpub
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 95)
	v, err := r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 110)
	mustOK(t, err, "xpub over key")
	if v.Kind != KindXpub || v.RootShaHex != b || v.Overrides != 1 || v.BindHeight != 110 || v.FinalHeight != 130 || v.CommitHeight != 95 {
		t.Fatal("xpub over key view")
	}

	// key -> ancestor (any caller)
	r = newR(t)
	_, err = r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 100)
	v, err = r.Escalate(escIn(alice, b, bk, salt(1)), 110)
	mustOK(t, err, "ancestor over key, sent by a relayer")
	if v.Kind != KindAncestor || v.RootShaHex != b || v.Claimer != alice {
		t.Fatal("ancestor over key view")
	}

	// xpub (EARLY commit) -> ancestor (LATE commit): the higher tier wins whatever the commit order
	r = newR(t)
	r.xpubOnlyCommit(t, tvAddr00, a, ak, salt(1), 90) // thief committed long ago
	r.ownerCommit(t, bob, c, ck, salt(2), 100)     // owner commits later
	_, err = r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 106)
	mustOK(t, err, "thief xpub seal")
	v, err = r.Escalate(escIn(bob, c, ck, salt(2)), 110)
	mustOK(t, err, "ancestor with a later commit overturns an xpub seal")
	if v.Kind != KindAncestor || v.RootShaHex != c || v.CommitHeight != 100 {
		t.Fatal("ancestor over xpub view")
	}
}

// R3: within a tier the first binding stands; a lower or equal tier never replaces. Only a
// strictly higher tier does, so a seal is replaced at most twice.
func TestR3FirstBindingOfATierStands(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)

	// xpub vs xpub: even a strictly EARLIER commit does not replace
	r := newR(t)
	r.ownerCommit(t, alice, a, ak, salt(1), 100) // first commit
	r.ownerCommit(t, bob, b, bk, salt(2), 101)   // later commit
	_, err := r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(2)), 110)
	mustOK(t, err, "B seals first with the later commit")
	_, err = r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 111)
	mustErrHas(t, err, "higher tier", "an earlier commit does not replace the first xpub seal")
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(2)), 111)
	mustErrHas(t, err, "higher tier", "same roots again")
	if v := r.Binding(tvAddr00, 112); v.RootShaHex != b || v.BindHeight != 110 || v.Overrides != 0 {
		t.Fatal("the first xpub seal must stand untouched")
	}

	// ancestor vs ancestor: the first stands, an earlier commit changes nothing
	r = newR(t)
	r.ownerCommit(t, alice, a, ak, salt(1), 100)
	r.ownerCommit(t, bob, b, bk, salt(2), 101)
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 110)
	mustOK(t, err, "ancestor B")
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 111)
	mustErrHas(t, err, "higher tier", "same ancestor roots")
	// a strictly EARLIER ancestor commit (100 < 101) replaces it (R2); the window restarts
	_, err = r.Escalate(escIn(alice, a, ak, salt(1)), 112)
	mustOK(t, err, "an earlier ancestor commit replaces the ancestor seal")
	if v := r.Binding(tvAddr00, 113); v.RootShaHex != a || v.BindHeight != 112 || v.CommitHeight != 100 {
		t.Fatal("the earlier ancestor seal must now stand")
	}

	// no downgrade: an xpub proof never replaces an ancestor binding, a key seal neither
	r = newR(t)
	r.ownerCommit(t, alice, a, ak, salt(1), 90)
	r.ownerCommit(t, bob, b, bk, salt(2), 100)
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 110)
	mustOK(t, err, "ancestor")
	_, err = r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 111)
	mustErrHas(t, err, "higher tier", "xpub vs ancestor")
	_, err = r.SealWithKey(keyIn(tvAddr00, c, ck), 111)
	mustErr(t, err, "key vs ancestor")
	if r.Binding(tvAddr00, 111).RootShaHex != b {
		t.Fatal("ancestor binding must stay")
	}

	// a seal is replaced at most twice: key -> xpub -> ancestor, then nothing
	r = newR(t)
	r.ownerCommit(t, bob, a, ak, salt(1), 90)
	r.ownerCommit(t, bob, b, bk, salt(2), 90)
	r.ownerCommit(t, bob, c, ck, salt(3), 90)
	_, err = r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key")
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(2)), 101)
	mustOK(t, err, "xpub replaces key")
	_, err = r.Escalate(escIn(bob, c, ck, salt(3)), 102)
	mustOK(t, err, "ancestor replaces xpub")
	if v := r.Binding(tvAddr00, 103); v.Overrides != 2 || v.Tier != TierAncestor {
		t.Fatal("two replacements at most")
	}
	_, err = r.Escalate(escIn(bob, a, ak, salt(1)), 103)
	mustErr(t, err, "no third replacement")
}

// R4: every replacement restarts the window of the new tier.
func TestR4ReplacementRestartsWindow(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100) // final at 140
	mustOK(t, err, "key seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 100)
	r.ownerCommit(t, bob, c, ck, salt(2), 100)
	v, err := r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 135) // replaces just before the key window ends
	mustOK(t, err, "xpub seal")
	if v.BindHeight != 135 || v.FinalHeight != 155 || v.Final {
		t.Fatal("xpub window must restart at 135 and last D2")
	}
	if r.IsSealed(tvAddr00, 140) || r.IsSealed(tvAddr00, 154) || !r.IsSealed(tvAddr00, 155) {
		t.Fatal("the old key window must not make the xpub seal final")
	}
	v, err = r.Escalate(escIn(alice, c, ck, salt(2)), 154) // a higher tier still has D2 blocks
	mustOK(t, err, "ancestor at final-1")
	if v.BindHeight != 154 || v.FinalHeight != 174 {
		t.Fatal("ancestor window must restart")
	}
}

// R5 at the boundary heights: final minus one still replaces, final does not.
func TestR5BoundaryHeights(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)

	// tier 0, K = 40: bound at 100, final at 140
	for _, tc := range []struct {
		h  int64
		ok bool
	}{{139, true}, {140, false}} {
		r := newR(t)
		_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
		mustOK(t, err, "key seal")
		r.ownerCommit(t, bob, b, bk, salt(1), 100)
		_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), tc.h)
		if tc.ok {
			mustOK(t, err, "xpub at K-1")
		} else {
			mustErrHas(t, err, "final", "xpub at K")
			if !r.IsSealed(tvAddr00, tc.h) {
				t.Fatal("tier 0 is final at bind+K")
			}
		}
	}
	// tier 0 vs ancestor at the same boundaries
	for _, tc := range []struct {
		h  int64
		ok bool
	}{{139, true}, {140, false}} {
		r := newR(t)
		_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
		mustOK(t, err, "key seal")
		r.ownerCommit(t, bob, b, bk, salt(1), 100)
		_, err = r.Escalate(escIn(bob, b, bk, salt(1)), tc.h)
		if tc.ok {
			mustOK(t, err, "ancestor at K-1")
		} else {
			mustErrHas(t, err, "final", "ancestor at K")
		}
	}
	// tier 1, D2 = 20: bound at 110, final at 130
	for _, tc := range []struct {
		h  int64
		ok bool
	}{{129, true}, {130, false}} {
		r := newR(t)
		r.ownerCommit(t, bob, a, ak, salt(1), 100)
		r.ownerCommit(t, bob, b, bk, salt(2), 100)
		_, err := r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 110)
		mustOK(t, err, "xpub seal")
		_, err = r.Escalate(escIn(bob, b, bk, salt(2)), tc.h)
		if tc.ok {
			mustOK(t, err, "ancestor at D2-1")
		} else {
			mustErrHas(t, err, "final", "ancestor at D2")
		}
	}
	// tier 2, D2 = 20: bound at 110 (commit 100), final at 130. Until then only a strictly EARLIER
	// ancestor commit (90) replaces it (R2); at finality nothing does.
	for _, tc := range []struct {
		h  int64
		ok bool
	}{{129, true}, {130, false}} {
		r := newR(t)
		r.ownerCommit(t, bob, a, ak, salt(1), 90)
		r.ownerCommit(t, bob, c, ck, salt(2), 100)
		_, err := r.Escalate(escIn(bob, c, ck, salt(2)), 110)
		mustOK(t, err, "ancestor seal")
		_, err = r.Escalate(escIn(bob, a, ak, salt(1)), tc.h)
		if tc.ok {
			mustOK(t, err, "earlier ancestor commit before finality")
		} else {
			mustErrHas(t, err, "final", "earlier ancestor commit at finality")
		}
	}
}

// R7 (registry side): a provisional binding cannot be used to Authorize; a final one can.
func TestR7ProvisionalCannotAuthorize(t *testing.T) {
	a, ak := roots(sgA)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key seal")
	proof := signAuth(t, r, sgA, tvAddr00, testConsumer, 0, "pay", 100)
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, "pay", proof, 100), "provisional", "at bind")
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, "pay", proof, 139), "provisional", "at final-1")
	if r.LeafUsed(tvAddr00, 0) {
		t.Fatal("a refused Authorize must not burn the leaf")
	}
	mustOK(t, r.Authorize(tvAddr00, 0, testConsumer, "pay", proof, 140), "at final")
	if !r.LeafUsed(tvAddr00, 0) || r.LeafUsed(tvAddr00, 1) || r.NextLeaf(tvAddr00) != 1 {
		t.Fatal("leaf accounting")
	}
	v := r.Binding(tvAddr00, 140)
	if v.LeafMask != 1 || v.LeavesUsed != 1 || r.Totals().LeavesUsed != 1 {
		t.Fatal("mask accounting")
	}
}

// R8 and threat 4: a signature is useless for any other consumer, payload, leaf,
// chain, registry, account, and when replayed.
func TestR8ReplayMatrix(t *testing.T) {
	a, ak := roots(sgA)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key seal")
	h := int64(140)
	p := signAuth(t, r, sgA, tvAddr00, testConsumer, 1, "spend:to:5", h)
	for _, tc := range []struct {
		name     string
		consumer string
		leaf     int
		payload  string
	}{
		{"other consumer", "gno.land/r/test/evil", 1, "spend:to:5"},
		{"other payload", testConsumer, 1, "spend:to:6"},
		{"other leaf", testConsumer, 2, "spend:to:5"},
		{"payload suffix", testConsumer, 1, "spend:to:5x"},
		{"payload prefix", testConsumer, 1, "xspend:to:5"},
	} {
		mustErrHas(t, r.Authorize(tvAddr00, tc.leaf, tc.consumer, tc.payload, p, h), "rejected", tc.name)
	}
	// other chain: same state, registry configured for another chain id
	r2 := newRChain(t, "gnoland-1") // K, D2 are the test values: only the chain id matters here
	_, err = r2.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key seal, other chain")
	mustErrHas(t, r2.Authorize(tvAddr00, 1, testConsumer, "spend:to:5", p, h), "rejected", "other chain")
	// other registry path
	r3, _ := New(Config{Instance: "gno.land/r/test/otherregistry", ChainID: tvChainID, N: 5, K: 40, D2: 20})
	_, err = r3.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key seal, other registry")
	mustErrHas(t, r3.Authorize(tvAddr00, 1, testConsumer, "spend:to:5", p, h), "rejected", "other registry")
	// the same roots on another account are refused (R11): one root set belongs to one address, ever
	// (tvAddr00 is final from 140 on; a provisional holder would not block, see third_test.gno)
	_, err = r.SealWithKey(keyIn(tvAddr01, a, ak), h)
	mustErrHas(t, err, "already used by another account", "second account, same roots")
	// another account with its own roots is sealed, and the proof of tvAddr00 does not open it
	c, ck := roots(sgC)
	_, err = r.SealWithKey(keyIn(tvAddr01, c, ck), 100)
	mustOK(t, err, "second account, other roots")
	mustErrHas(t, r.Authorize(tvAddr01, 1, testConsumer, "spend:to:5", p, h), "rejected", "other account")
	// the right one works exactly once
	mustOK(t, r.Authorize(tvAddr00, 1, testConsumer, "spend:to:5", p, h), "authorize")
	mustErrHas(t, r.Authorize(tvAddr00, 1, testConsumer, "spend:to:5", p, h), "already used", "replay")
	// tampering one byte anywhere in the proof is refused and burns nothing
	p2 := signAuth(t, r, sgA, tvAddr00, testConsumer, 2, "spend:to:7", h)
	for _, pos := range []int{0, 8191, 8192, 16383, 16384, 16575, 16576, 24767, 33151} {
		bad := append([]byte(nil), p2...)
		bad[pos] ^= 0x80
		mustErrHas(t, r.Authorize(tvAddr00, 2, testConsumer, "spend:to:7", bad, h), "rejected", "tamper")
	}
	for _, n := range []int{0, 1, 33151, 33153, 66304} {
		var bad []byte
		if n <= len(p2) {
			bad = p2[:n]
		} else {
			bad = append(append([]byte(nil), p2...), make([]byte, n-len(p2))...)
		}
		mustErrHas(t, r.Authorize(tvAddr00, 2, testConsumer, "spend:to:7", bad, h), "rejected", "bad length")
	}
	mustErr(t, r.Authorize(tvAddr00, 2, testConsumer, "spend:to:7", nil, h), "nil proof")
	if r.LeafUsed(tvAddr00, 2) {
		t.Fatal("refused attempts must not burn the leaf")
	}
	mustOK(t, r.Authorize(tvAddr00, 2, testConsumer, "spend:to:7", p2, h), "untampered proof still valid")
}

// R6: Rotate (leaf 63 is reserved for it).
func TestR6Rotate(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100) // final at 140
	mustOK(t, err, "key seal")
	rp := RotatePayload(b, bk)
	proof := signAuth(t, r, sgA, tvAddr00, testInstance, 63, rp, 100)
	in := RotateInput{Caller: alice, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: proof}

	// a provisional binding cannot rotate (final minus one), a final one can (final)
	_, err = r.Rotate(in, 139)
	mustErrHas(t, err, "provisional", "rotate at final-1")
	// only leaf 63 rotates
	other := in
	other.Leaf = 5
	_, err = r.Rotate(other, 140)
	mustErrHas(t, err, "leaf 63", "rotate with another leaf")
	// roots this account has already used are refused, either root (the current roots count)
	same := in
	same.NewShaHex = a
	_, err = r.Rotate(same, 140)
	mustErrHas(t, err, "already used", "same sha root")
	same = in
	same.NewKecHex = ak
	_, err = r.Rotate(same, 140)
	mustErrHas(t, err, "already used", "same kec root")
	// the signed payload names the new roots: a relayer cannot swap them
	swap := in
	swap.NewShaHex, swap.NewKecHex = c, ck
	_, err = r.Rotate(swap, 140)
	mustErrHas(t, err, "rejected", "relayer swaps the new roots")
	if r.LeafUsed(tvAddr00, 63) {
		t.Fatal("refused rotations must not burn leaves")
	}
	// Authorize can never use leaf 63, so rotation is always possible
	mustErrHas(t, r.Authorize(tvAddr00, 63, testConsumer, rp, proof, 140), "reserved", "Authorize refuses leaf 63")
	// spend leaf 3 first so the map is non-empty, then rotate
	sp := signAuth(t, r, sgA, tvAddr00, testConsumer, 3, "spend:x:1", 140)
	mustOK(t, r.Authorize(tvAddr00, 3, testConsumer, "spend:x:1", sp, 140), "spend leaf 3")
	before := r.Binding(tvAddr00, 140)
	v, err := r.Rotate(in, 140)
	mustOK(t, err, "rotate at final, relayed by another account")
	if v.RootShaHex != b || v.RootKecHex != bk || !v.Final || v.Tier != TierKey || v.BindHeight != before.BindHeight ||
		v.CommitHeight != before.CommitHeight || v.FinalHeight != before.FinalHeight || v.LeafMask != 0 || v.Epoch != 1 {
		t.Fatal("rotated view")
	}
	if !r.IsSealed(tvAddr00, 140) || r.NextLeaf(tvAddr00) != 0 || r.Totals().Rotations != 1 {
		t.Fatal("rotation must keep the seal final and clear the leaf map")
	}
	// the rotation proof is not replayable
	_, err = r.Rotate(in, 141)
	mustErr(t, err, "replay of the same rotation")
	// new roots work at once; the pre-rotation spend signature is useless
	fresh1 := signAuth(t, r, sgB, tvAddr00, testConsumer, 1, "spend:x:2", 141)
	mustOK(t, r.Authorize(tvAddr00, 1, testConsumer, "spend:x:2", fresh1, 141), "new roots work at once")
	mustErrHas(t, r.Authorize(tvAddr00, 3, testConsumer, "spend:x:1", sp, 141), "rejected", "pre-rotation spend signature")

	// rotating BACK to roots this account used before is refused: a burned leaf can never revive
	back := RotatePayload(a, ak)
	bp := signAuth(t, r, sgB, tvAddr00, testInstance, 63, back, 141)
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: a, NewKecHex: ak, Leaf: 63, Proof: bp}, 142)
	mustErrHas(t, err, "already used", "rotate back to A")
	// a half-old pair is refused too
	half := RotatePayload(c, ak)
	hp := signAuth(t, r, sgB, tvAddr00, testInstance, 63, half, 141)
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: c, NewKecHex: ak, Leaf: 63, Proof: hp}, 142)
	mustErrHas(t, err, "already used", "new sha with an old kec")
	// but a brand-new pair works, again relayed by anyone
	cp := signAuth(t, r, sgB, tvAddr00, testInstance, 63, RotatePayload(c, ck), 141)
	v, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: c, NewKecHex: ck, Leaf: 63, Proof: cp}, 142)
	mustOK(t, err, "rotate to C")
	if v.Epoch != 2 || v.RootShaHex != c || v.LeafMask != 0 {
		t.Fatal("second rotation view")
	}
	mustErrHas(t, r.Authorize(tvAddr00, 3, testConsumer, "spend:x:1", sp, 142), "rejected", "pre-rotation signature after two rotations")
	if err := r.CheckInvariants(200); err != nil {
		t.Fatal(err.Error())
	}
}

// NextLeaf never offers 63; after leaves 0..62 are used only Rotate remains.
func TestLeaf63ReservedForRotate(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "key seal")
	if r.NextLeaf(tvAddr00) != 0 {
		t.Fatal("first leaf")
	}
	// burn leaf 0..3 for real, then pretend the rest are used by setting the mask through Authorize failures: use the real signer for 0..3
	for l := 0; l < 4; l++ {
		p := signAuth(t, r, sgA, tvAddr00, testConsumer, l, "p", 140)
		mustOK(t, r.Authorize(tvAddr00, l, testConsumer, "p", p, 140), "burn leaf")
	}
	if r.NextLeaf(tvAddr00) != 4 {
		t.Fatal("NextLeaf after four")
	}
	b0 := r.get(tvAddr00)
	var all62 uint64 = 1<<63 - 1
	b0.leaves = all62 // leaves 0..62 used (state access in the same package)
	if r.NextLeaf(tvAddr00) != -1 {
		t.Fatal("NextLeaf must never offer leaf 63")
	}
	mustErrHas(t, r.Authorize(tvAddr00, 63, testConsumer, "p", make([]byte, 33152), 140), "reserved", "63 refused")
	// exhausted, yet Rotate still works
	p := signAuth(t, r, sgA, tvAddr00, testInstance, 63, RotatePayload(b, bk), 140)
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: p}, 140)
	mustOK(t, err, "rotation after all 63 usable leaves are spent")
	if r.NextLeaf(tvAddr00) != 0 {
		t.Fatal("fresh leaves after rotation")
	}
}

// Rotating keeps the tier and the original heights for a seed-tier seal too.
func TestRotateKeepsTierAndHeights(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	r := newR(t)
	r.ownerCommit(t, bob, a, ak, salt(1), 100)
	_, err := r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 110)
	mustOK(t, err, "xpub seal")
	p := signAuth(t, r, sgA, tvAddr00, testInstance, 63, RotatePayload(b, bk), 130)
	v, err := r.Rotate(RotateInput{Caller: tvAddr00, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: p}, 130)
	mustOK(t, err, "rotate")
	if v.Tier != TierXpub || v.BindHeight != 110 || v.CommitHeight != 100 || v.FinalHeight != 130 || !v.Final {
		t.Fatal("tier and original heights must be kept")
	}
	// after a rotation the binding is final: nothing replaces it (R5)
	r.ownerCommit(t, bob, b, bk, salt(2), 100)
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 131)
	mustErrHas(t, err, "final", "ancestor after rotation")
}

// ---- threat table ------------------------------------------------------------

// Threat 1: a thief with the key cannot seal once the owner sealed (provisional or final).
func TestThreat1KeyThiefAfterOwnerSealed(t *testing.T) {
	a, ak := roots(sgA)
	t1, t1k := roots(sgD)
	r := newR(t)
	r.ownerCommit(t, bob, a, ak, salt(1), 100)
	_, err := r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 110)
	mustOK(t, err, "owner xpub seal")
	for _, h := range []int64{111, 129, 130, 5000} { // provisional, last provisional, final, much later
		_, err = r.SealWithKey(keyIn(tvAddr00, t1, t1k), h)
		mustErr(t, err, "thief key seal")
	}
	// the thief cannot use a self-made xpub either (wrong account)
	_, _, err = r.Commit(tvAddr00, commitHex(tvAddr00, t1, t1k, salt(9), tvAtkAcct0Pub, tvAtkAcct0Chain), 112)
	mustOK(t, err, "thief commit")
	_, err = r.SealWithXpub(XpubInput{Caller: tvAddr00, Addr: tvAddr00, PubHex: tvAtkAcct0Pub, ChainHex: tvAtkAcct0Chain, RootShaHex: t1, RootKecHex: t1k, SaltHex: salt(9)}, 125)
	mustErr(t, err, "thief with a foreign xpub")
	if v := r.Binding(tvAddr00, 125); v.RootShaHex != a || v.Kind != KindXpub {
		t.Fatal("owner binding must stay")
	}
}

// Threat 2: a thief with only the key seals first; the owner overturns with an xpub
// proof, or with an ancestor proof from any wallet, inside the window.
func TestThreat2KeyThiefSealsFirstOwnerOverturns(t *testing.T) {
	a, ak := roots(sgA) // thief
	b, bk := roots(sgB) // owner
	c, ck := roots(sgC)
	// owner answers with an xpub proof at K-1
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 101)
	v, err := r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 139)
	mustOK(t, err, "owner xpub proof inside K")
	if v.RootShaHex != b || v.Kind != KindXpub {
		t.Fatal("owner binding")
	}
	// the owner cannot spend while provisional either
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, "p", signAuth(t, r, sgB, tvAddr00, testConsumer, 0, "p", 139), 139), "provisional", "owner cannot spend while provisional")
	// owner answers from ANOTHER wallet (any caller) with an ancestor proof
	r = newR(t)
	_, err = r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	r.ownerCommit(t, bob, c, ck, salt(2), 101)
	v, err = r.Escalate(escIn(alice, c, ck, salt(2)), 139)
	mustOK(t, err, "owner ancestor proof from another wallet")
	if v.RootShaHex != c || v.Kind != KindAncestor {
		t.Fatal("owner ancestor binding")
	}
	if r.IsSealed(tvAddr00, v.FinalHeight-1) || !r.IsSealed(tvAddr00, v.FinalHeight) {
		t.Fatal("owner binding becomes final after D2")
	}
}

// Threat 3: a thief with the key AND the xpub seals tier 1 (even with a pre-dated commit);
// the owner's ancestor proof inside D2 overturns it, and the thief cannot answer it: the
// first ancestor binding stands. (The review's attack: the thief copies k and c out of the
// owner's Escalate and re-escalates with an old commit. It no longer works.)
func TestThreat3KeyAndXpubThiefOverturnedByAncestor(t *testing.T) {
	a, ak := roots(sgA) // thief
	b, bk := roots(sgB) // owner
	d, dk := roots(sgD) // thief's second try
	r := newR(t)
	r.xpubOnlyCommit(t, tvAddr00, a, ak, salt(1), 1) // the thief pre-dated an xpub commit only
	r.ownerCommit(t, bob, b, bk, salt(2), 100)
	_, err := r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 106)
	mustOK(t, err, "thief seals with key + xpub")
	// a tier 1 answer cannot win: the first xpub seal stands
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(2)), 110)
	mustErrHas(t, err, "higher tier", "owner xpub answer loses")
	v, err := r.Escalate(escIn(bob, b, bk, salt(2)), 125)
	mustOK(t, err, "ancestor proof at D2-1")
	if v.RootShaHex != b || v.Kind != KindAncestor {
		t.Fatal("owner ancestor binding")
	}
	// the thief now knows k and c from the owner's transaction. It commits for tier 2 NOW (the old
	// pre-dated commits are useless: they bind the xpub, not the ancestor secret)...
	_, _, err = r.Commit(tvAddr00, ancCommitHex(tvAddr00, d, dk, salt(5), tvKCoin, tvCCoin), 126)
	mustOK(t, err, "thief commits for tier 2 after the owner's reveal")
	// ... and a pre-dated commit made for the xpub path does not open Escalate
	r.xpubOnlyCommit(t, tvAddr00, d, dk, salt(6), 1)
	for _, h := range []int64{131, 140} {
		_, err = r.Escalate(escIn(tvAddr00, d, dk, salt(5)), h)
		mustErr(t, err, "thief re-escalates")
		_, err = r.Escalate(escIn(tvAddr00, d, dk, salt(6)), h)
		mustErr(t, err, "thief re-escalates with the pre-dated commit")
	}
	if cur := r.Binding(tvAddr00, 140); cur.RootShaHex != b || cur.Tier != TierAncestor || cur.BindHeight != 125 {
		t.Fatal("the owner's binding must stand and its window must not restart")
	}
	if !r.IsSealed(tvAddr00, 145) {
		t.Fatal("final D2 after the owner's escalate")
	}
	// the same answer one block later would have been too late
	r = newR(t)
	r.xpubOnlyCommit(t, tvAddr00, a, ak, salt(1), 90)
	r.ownerCommit(t, bob, b, bk, salt(2), 100)
	_, err = r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 106)
	mustOK(t, err, "thief seals again")
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 126)
	mustErrHas(t, err, "final", "ancestor proof at D2 is too late")
}

// The ancestor commit binds the ancestor secret: an xpub commit, a commit with another k, c or
// salt, or no commit at all does not open Escalate. Account and index are not in the commit (R9):
// a wrong account or index fails the proof, and the owner's retry with the right ones reuses it.
func TestEscalateNeedsItsOwnCommit(t *testing.T) {
	b, bk := roots(sgB)
	r := newR(t)
	_, _, err := r.Commit(bob, commitHex(tvAddr00, b, bk, salt(1), tvAcct0Pub, tvAcct0Chain), 100) // xpub commit only
	mustOK(t, err, "xpub commit")
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 110)
	mustErrHas(t, err, "no commit", "an xpub commit does not serve Escalate")
	for _, h := range []string{
		ancCommitHex(tvAddr00, b, bk, salt(1), tvAtkKCoin, tvAtkCCoin), // someone else's k, c
		ancCommitHex(tvAddr00, b, bk, salt(9), tvKCoin, tvCCoin),       // other salt
	} {
		r.Commit(bob, h, 100)
	}
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 110)
	mustErrHas(t, err, "no commit", "commits for other secrets do not open Escalate")
	r.ancCommit(t, bob, b, bk, salt(1), 100)
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 104)
	mustErrHas(t, err, "too recent", "N-1 old")
	wrong := escIn(bob, b, bk, salt(1))
	wrong.Index = 1
	_, err = r.Escalate(wrong, 105)
	mustErrHas(t, err, "ancestor proof failed", "a wrong index fails the proof")
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 105)
	mustOK(t, err, "N old: the corrected retry reuses the same commit")
	// and the xpub path refuses an ancestor commit
	r2 := newR(t)
	r2.ancCommit(t, bob, b, bk, salt(1), 100)
	_, err = r2.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 110)
	mustErrHas(t, err, "no commit", "an ancestor commit does not serve SealWithXpub")
}

// The review's ladder attack: any number of pre-dated commits freeze nothing now, because a
// binding is replaced only by a higher tier and the window restarts at most twice.
func TestNoCommitLadderFreeze(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	r := newR(t)
	for i := 0; i < 30; i++ {
		x := fill32(byte(0x80 + i))
		r.ownerCommit(t, tvAddr00, x, x, salt(byte(i%200)), int64(51+i))
	}
	r.ownerCommit(t, bob, b, bk, salt(2), 50)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	_, err = r.Escalate(escIn(bob, b, bk, salt(2)), 110)
	mustOK(t, err, "owner escalates")
	fh := r.Binding(tvAddr00, 110).FinalHeight
	for i := 0; i < 30; i++ {
		x := fill32(byte(0x80 + i))
		_, e1 := r.Escalate(escIn(tvAddr00, x, x, salt(byte(i%200))), 111+int64(i%5))
		_, e2 := r.SealWithXpub(xpubIn(tvAddr00, x, x, salt(byte(i%200))), 111+int64(i%5))
		if e1 == nil || e2 == nil {
			t.Fatal("a ladder rung was accepted")
		}
	}
	if v := r.Binding(tvAddr00, fh); !v.Final || v.RootShaHex != b || v.FinalHeight != fh {
		t.Fatal("the seal must become final on schedule")
	}
}

// Threat 5: the seed leaks after the seal is final: nothing changes.
func TestThreat5SeedLeaksAfterFinal(t *testing.T) {
	a, ak := roots(sgA)
	d, dk := roots(sgD)
	for _, tier := range []int{TierKey, TierXpub, TierAncestor} {
		r := newR(t)
		r.ownerCommit(t, bob, a, ak, salt(1), 100)
		switch tier {
		case TierKey:
			_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
			mustOK(t, err, "key")
		case TierXpub:
			_, err := r.SealWithXpub(xpubIn(tvAddr00, a, ak, salt(1)), 110)
			mustOK(t, err, "xpub")
		case TierAncestor:
			_, err := r.Escalate(escIn(bob, a, ak, salt(1)), 110)
			mustOK(t, err, "ancestor")
		}
		fh := r.Binding(tvAddr00, 110).FinalHeight
		// the attacker now has the whole seed: key, xpub, ancestor, a commit that is as early as it gets
		r.ownerCommit(t, bob, d, dk, salt(5), 1)
		for _, h := range []int64{fh, fh + 1, fh + 10000} {
			_, err := r.SealWithXpub(xpubIn(tvAddr00, d, dk, salt(5)), h)
			mustErrHas(t, err, "final", "seed leak, xpub")
			_, err = r.Escalate(escIn(bob, d, dk, salt(5)), h)
			mustErrHas(t, err, "final", "seed leak, ancestor")
			_, err = r.SealWithKey(keyIn(tvAddr00, d, dk), h)
			mustErr(t, err, "seed leak, key")
		}
		if v := r.Binding(tvAddr00, fh+1); v.RootShaHex != a || !v.Final || v.Tier != tier {
			t.Fatal("final binding changed")
		}
	}
}

// Threat 6: the owner never notices a hostile key seal for K blocks: the thief wins. Documented, not hidden.
func TestThreat6UnnoticedKeySealWins(t *testing.T) {
	a, ak := roots(sgA) // thief
	b, bk := roots(sgB) // owner
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief key seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 101)
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 140)
	mustErrHas(t, err, "final", "owner is too late")
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 140)
	mustErrHas(t, err, "final", "owner is too late, ancestor")
	if v := r.Binding(tvAddr00, 140); v.RootShaHex != a || !v.Final {
		t.Fatal("the thief's seal is final")
	}
	p := signAuth(t, r, sgA, tvAddr00, testConsumer, 0, "p", 140)
	mustOK(t, r.Authorize(tvAddr00, 0, testConsumer, "p", p, 140), "and the thief can use it")
}

// Threat 7 (registry side): a session key cannot seal (key, xpub) or rotate.
func TestThreat7SessionKeyRefused(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	r := newR(t)
	r.ownerCommit(t, bob, a, ak, salt(1), 100)
	in := xpubIn(tvAddr00, a, ak, salt(1))
	in.IsSession = true
	_, err := r.SealWithXpub(in, 110)
	mustErrHas(t, err, "session", "session xpub seal")
	k := keyIn(tvAddr00, a, ak)
	k.IsSession = true
	_, err = r.SealWithKey(k, 110)
	mustErrHas(t, err, "session", "session key seal")
	if r.IsBound(tvAddr00) {
		t.Fatal("nothing may be bound")
	}
	_, err = r.SealWithKey(keyIn(tvAddr00, a, ak), 110)
	mustOK(t, err, "master key seal")
	// Rotate has no session flag: anyone, session keys included, may relay it, the signature is the authority
	p := signAuth(t, r, sgA, tvAddr00, testInstance, 63, RotatePayload(b, bk), 150)
	_, err = r.Rotate(RotateInput{Caller: tvAddr00, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: p}, 150)
	mustOK(t, err, "rotate relayed by anyone")}

// Threat 9: a thief seals provisionally to lock the owner's coins: nothing can be
// authorized while provisional, and R2 lets the owner take the account back.
func TestThreat9ProvisionalLockIsTemporary(t *testing.T) {
	a, ak := roots(sgA) // thief
	b, bk := roots(sgB) // owner
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "thief lock")
	if !r.IsBound(tvAddr00) || r.IsSealed(tvAddr00, 120) {
		t.Fatal("bound but not final")
	}
	mustErrHas(t, r.Authorize(tvAddr00, 0, testConsumer, "p", signAuth(t, r, sgA, tvAddr00, testConsumer, 0, "p", 120), 120), "provisional", "thief cannot spend while provisional")
	r.ownerCommit(t, bob, b, bk, salt(1), 100)
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 130)
	mustOK(t, err, "R2: the owner takes the account back")
}

func TestEventsAndPaging(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "seal")
	r.ownerCommit(t, bob, b, bk, salt(1), 100)
	_, err = r.SealWithXpub(xpubIn(tvAddr00, b, bk, salt(1)), 110)
	mustOK(t, err, "overturn")
	ev := r.Events(0, 10)
	if len(ev) != 2 || ev[0].Kind != KindXpub || ev[0].ReplacedKind != KindKey || ev[0].ReplacedRoot != a || ev[1].Kind != KindKey || ev[0].Seq != 2 {
		t.Fatal("events")
	}
	if len(r.Events(1, 10)) != 1 || len(r.Events(2, 10)) != 0 {
		t.Fatal("event paging")
	}
	// the same roots on a second address are refused (R11), so the second account gets its own
	c, ck := roots(sgC)
	_, err = r.SealWithKey(keyIn(tvAddr01, c, ck), 100)
	mustOK(t, err, "second account")
	if got := r.Sealed(0, 1); len(got) != 1 || got[0] != tvAddr00 {
		t.Fatal("sealed paging")
	}
	if got := r.Sealed(1, 5); len(got) != 1 || got[0] != tvAddr01 {
		t.Fatal("sealed paging 2")
	}
	if tt := r.Totals(); tt.Sealed != 2 || tt.Events != 3 || tt.Commits != 2 {
		t.Fatal("totals: replacements must not double count accounts")
	}
}
