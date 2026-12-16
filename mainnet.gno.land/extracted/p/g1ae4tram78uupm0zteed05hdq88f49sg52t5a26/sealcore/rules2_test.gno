package sealcore

import "testing"

// Rule A (second review): inside tier 2 only a strictly EARLIER ancestor commit replaces the seal.
// A later commit does not, a tie keeps the existing seal, a replacement restarts the window (R4),
// and once the seal is final nothing replaces it.
func TestRuleATier2EarlierCommitReplacesOnly(t *testing.T) {
	a, ak := roots(sgA)
	b, bk := roots(sgB)
	c, ck := roots(sgC)
	d, dk := roots(sgD)
	r := newR(t)
	r.ownerCommit(t, bob, b, bk, salt(1), 100)
	r.ownerCommit(t, alice, c, ck, salt(2), 105) // a later commit
	r.ownerCommit(t, alice, a, ak, salt(3), 100) // a tie with the first commit
	r.ownerCommit(t, alice, d, dk, salt(4), 90)  // strictly earlier

	_, err := r.Escalate(escIn(bob, b, bk, salt(1)), 110)
	mustOK(t, err, "tier 2 from commit 100")

	_, err = r.Escalate(escIn(alice, c, ck, salt(2)), 111)
	mustErrHas(t, err, "higher tier", "a later ancestor commit does not replace")
	_, err = r.Escalate(escIn(alice, a, ak, salt(3)), 111)
	mustErrHas(t, err, "higher tier", "a tie keeps the existing seal")
	if v := r.Binding(tvAddr00, 111); v.RootShaHex != b || v.CommitHeight != 100 || v.BindHeight != 110 {
		t.Fatal("refused replacements must change nothing")
	}

	_, err = r.Escalate(escIn(alice, d, dk, salt(4)), 112)
	mustOK(t, err, "strictly earlier commit replaces tier 2")
	v := r.Binding(tvAddr00, 112)
	if v.RootShaHex != d || v.CommitHeight != 90 || v.BindHeight != 112 || v.FinalHeight != 132 {
		t.Fatal("the replacement must restart the window (R4)")
	}

	// final blocks everything, including an earlier commit
	_, err = r.Escalate(escIn(bob, b, bk, salt(1)), 132)
	mustErrHas(t, err, "final", "final seal blocks an earlier commit")
}

// Rule B (second review): a root set belongs to one address, ever. A seal and a Rotate that would
// bind roots already bound to another address are refused; the first address keeps its roots.
func TestRuleBRootsBelongToOneAddress(t *testing.T) {
	a, ak := roots(sgA)
	c, ck := roots(sgC)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "first address sealed with roots A")
	if !r.RootUsed(a) || !r.RootUsed(ak) {
		t.Fatal("the roots of a seal must be recorded")
	}

	// R11 (third review): only a FINAL holder blocks. Tvaddr00's seal is final at 140, so the attempts
	// below run at 150; the same attempts against a provisional holder succeed (see third_test.gno).
	// seal by key: refused for a second address
	_, err = r.SealWithKey(keyIn(tvAddr01, a, ak), 150)
	mustErrHas(t, err, "already used by another account", "key seal of a second address")

	// seal by xpub and by ancestor: refused for a second address too
	r.ownerCommit(t, alice, a, ak, salt(1), 100)
	x := xpubIn(tvAddr01, a, ak, salt(1)) // an xpub seal is sent by the account itself
	x.Addr = tvAddr01
	_, _, err = r.Commit(alice, commitHex(tvAddr01, a, ak, salt(1), tvAcct0Pub, tvAcct0Chain), 100)
	mustOK(t, err, "xpub commit for the second address")
	_, err = r.SealWithXpub(x, 150)
	mustErrHas(t, err, "already used by another account", "xpub seal of a second address")
	e := escIn(alice, a, ak, salt(1))
	e.Addr = tvAddr01
	_, _, err = r.Commit(alice, ancCommitHex(tvAddr01, a, ak, salt(1), tvKCoin, tvCCoin), 100)
	mustOK(t, err, "ancestor commit for the second address")
	_, err = r.Escalate(e, 150)
	mustErrHas(t, err, "already used by another account", "escalate of a second address")

	// rotate: the second address cannot rotate INTO roots the first address holds
	_, err = r.SealWithKey(keyIn(tvAddr01, c, ck), 100)
	mustOK(t, err, "second address with its own roots")
	rp := signAuth(t, r, sgC, tvAddr01, testInstance, 63, RotatePayload(a, ak), 141)
	_, err = r.Rotate(RotateInput{Caller: alice, Addr: tvAddr01, NewShaHex: a, NewKecHex: ak, Leaf: 63, Proof: rp}, 141)
	mustErrHas(t, err, "already used by another account", "rotate into the first address's roots")
	if v := r.Binding(tvAddr01, 141); v.RootShaHex != c {
		t.Fatal("a refused rotation must change nothing")
	}
}
