package sealcore

import "testing"

// Third review, finding 1 (root squatting). Roots are public in any pending SealWithKey, SealWithXpub,
// Escalate or Rotate. Under the old R11 a stranger who copied them into a SealWithKey from a fresh
// address made the victim's transaction fail for ever. Now only a FINAL holder, or a Rotate that
// retired the root, blocks another address. These tests were the three squat attacks; each must fail.

func TestThirdSquatNoLongerBlocksKeySeal(t *testing.T) {
	v, vk := roots(newSigner("T-victim", 0))
	r := newR(t)
	_, err := r.SealWithKey(keyIn(alice, v, vk), 100) // front-runner copies the roots from the mempool
	mustOK(t, err, "squatter seals its own address with the victim's roots")
	_, err = r.SealWithKey(keyIn(tvAddr00, v, vk), 100)
	mustOK(t, err, "victim's seal is NOT refused")
	_, err = r.SealWithKey(keyIn(tvAddr01, v, vk), 200)
	mustErrHas(t, err, "already used by another account", "once a holder is final, a third address is refused")
}

// The decisive chain of the review: thief key-seals, owner Escalates, a watcher squats the owner's roots
// in the same block. The Escalate must succeed, so the account does not go to the thief.
func TestThirdSquatDoesNotLoseTheAccount(t *testing.T) {
	th, thk := roots(newSigner("T2-thief", 0))
	ow, owk := roots(newSigner("T2-owner", 0))
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, th, thk), 100)
	mustOK(t, err, "thief key seal")
	r.ancCommit(t, bob, ow, owk, salt(1), 101) // owner's aged commit
	_, err = r.SealWithKey(keyIn(alice, ow, owk), 107)
	mustOK(t, err, "squat ordered before the owner's Escalate")
	_, err = r.Escalate(escIn(bob, ow, owk, salt(1)), 107)
	mustOK(t, err, "the owner's Escalate still lands")
	v := r.Binding(tvAddr00, 127)
	if !v.Final || v.RootShaHex != ow || v.CommitHeight != 101 {
		t.Fatal("expected the owner's final ancestor seal from commit 101")
	}
}

func TestThirdSquatDoesNotBlockRotate(t *testing.T) {
	sa := newSigner("T3-a", 0, 63)
	b, bk := roots(newSigner("T3-b", 0))
	a, ak := roots(sa)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "seal")
	rp := signAuth(t, r, sa, tvAddr00, testInstance, 63, RotatePayload(b, bk), 141)
	_, err = r.SealWithKey(keyIn(alice, b, bk), 141) // squat of the new roots
	mustOK(t, err, "squat")
	_, err = r.Rotate(RotateInput{Caller: bob, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: rp}, 141)
	mustOK(t, err, "Rotate survives the squat")
	if v := r.Binding(tvAddr00, 141); v.RootShaHex != b || !v.Final {
		t.Fatal("rotation must have taken effect")
	}
	// the roots the account left stay taken for everyone else, and for the account itself
	_, err = r.SealWithKey(keyIn(tvAddr01, a, ak), 300)
	mustErrHas(t, err, "already used by another account", "retired roots stay taken")
}

// A provisional holder blocks nobody; a FINAL holder blocks, in both trees and in every entry point.
func TestThirdOnlyFinalHoldersBlock(t *testing.T) {
	a, ak := roots(sgA)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "holder")
	_, err = r.SealWithKey(keyIn(tvAddr01, a, ak), 139) // one block before the holder is final
	mustOK(t, err, "provisional holder does not block")
	// a different account reusing only one of the two roots is blocked once the holder is final
	c, ck := roots(sgC)
	_, err = r.SealWithKey(keyIn(alice, a, ck), 140)
	mustErrHas(t, err, "SHA-256 root", "final holder, SHA-256 root only")
	_, err = r.SealWithKey(keyIn(alice, c, ak), 140)
	mustErrHas(t, err, "Keccak-256 root", "final holder, Keccak-256 root only")
	// the SHA root of the holder is not mistaken for a Keccak root or the other way round
	_, err = r.SealWithKey(keyIn(alice, c, ck), 140)
	mustOK(t, err, "unrelated roots seal")
}

// The account's own past roots are refused at Rotate for ever: left by a Rotate, or bound earlier and
// replaced, and by anyone else.
func TestThirdOwnPastRootsAreAlwaysRefused(t *testing.T) {
	sa := newSigner("T4-a", 0, 63)
	sb := newSigner("T4-b", 1, 63)
	a, ak := roots(sa)
	b, bk := roots(sb)
	c, ck := roots(newSigner("T4-c", 2))
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "seal a")
	rp := signAuth(t, r, sa, tvAddr00, testInstance, 63, RotatePayload(b, bk), 141)
	_, err = r.Rotate(RotateInput{Caller: alice, Addr: tvAddr00, NewShaHex: b, NewKecHex: bk, Leaf: 63, Proof: rp}, 141)
	mustOK(t, err, "rotate a to b")
	// back to a, or to a mix of a and c: refused although no other address holds a
	for _, tc := range []struct{ s, k, what string }{{a, ak, "back to a"}, {a, ck, "a SHA root again"}, {c, ak, "a Keccak root again"}} {
		_, err = r.Rotate(RotateInput{Caller: alice, Addr: tvAddr00, NewShaHex: tc.s, NewKecHex: tc.k, Leaf: 63, Proof: rp}, 142)
		mustErrHas(t, err, "already used", tc.what)
	}
	// another address is refused the retired roots, the current ones (final) and the retired one alone
	for _, tc := range []struct{ s, k string }{{a, ak}, {b, bk}, {a, ck}, {c, ak}} {
		_, err = r.SealWithKey(keyIn(tvAddr01, tc.s, tc.k), 500)
		mustErrHas(t, err, "already used by another account", "other address")
	}
}

// Question from the brief: two addresses hold the same roots (the second one a copy). Can either use the
// other's one-time signatures? No: the digest covers the address, so a proof made for one address is
// rejected for the other, and each address burns its own leaves.
func TestThirdTwoHoldersCannotUseEachOthersSignatures(t *testing.T) {
	sg := newSigner("T5-shared", 0, 1)
	a, ak := roots(sg)
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, a, ak), 100)
	mustOK(t, err, "owner")
	_, err = r.SealWithKey(keyIn(alice, a, ak), 100)
	mustOK(t, err, "copy of the roots at another address (provisional holder does not block)")
	h := int64(140) // both are final now
	if !r.IsSealed(tvAddr00, h) || !r.IsSealed(alice, h) {
		t.Fatal("both must be final")
	}
	p := signAuth(t, r, sg, tvAddr00, testConsumer, 1, "spend:to:5", h)
	mustErrHas(t, r.Authorize(alice, 1, testConsumer, "spend:to:5", p, h), "rejected", "owner's proof used at the copy")
	if r.LeafUsed(alice, 1) {
		t.Fatal("a refused proof burns nothing")
	}
	mustOK(t, r.Authorize(tvAddr00, 1, testConsumer, "spend:to:5", p, h), "owner's proof works for the owner")
	if r.LeafUsed(alice, 1) || !r.LeafUsed(tvAddr00, 1) {
		t.Fatal("leaves are per address")
	}
	mustErrHas(t, r.Authorize(alice, 1, testConsumer, "spend:to:5", p, h), "rejected", "the owner's burned leaf is no help at the copy")
}
