package sealcore

import (
	"chain"
	"strconv"
	"testing"
)

// Second review, NEW-1. An Escalate that reverts (or sits unconfirmed in the mempool) still publishes
// k and c, so a watcher can commit from them. The ancestor commit binds no account and no index (R9),
// so the owner's corrected retry reuses its earlier commit (height 101 < 108). R2 lets a strictly
// earlier ancestor commit replace the watcher's tier-2 seal, so the watcher does NOT keep the account.
// The review expected the watcher to keep it; with the new rules the attack fails.
func TestSecondLeakedEscalateHandsTheAccountToAWatcher(t *testing.T) {
	th, thk := roots(newSigner("S-thief", 0))
	ow, owk := roots(newSigner("S-owner", 0))
	at, atk := roots(newSigner("S-watcher", 0))
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, th, thk), 100) // key thief seals first
	mustOK(t, err, "thief key seal")

	// The owner commits at 101. Its first Escalate uses the wrong index and reverts, but the
	// transaction carrying k and c is public.
	_, _, err = r.Commit(bob, ancCommitHex(tvAddr00, ow, owk, salt(1), tvKCoin, tvCCoin), 101)
	mustOK(t, err, "owner commit")
	bad := escIn(bob, ow, owk, salt(1))
	bad.Index = 1
	_, err = r.Escalate(bad, 107)
	mustErrHas(t, err, "ancestor proof failed", "owner escalate with the wrong index reverts")

	// The watcher commits from the leaked k and c at 108.
	_, _, err = r.Commit(tvAtkAddr, ancCommitHex(tvAddr00, at, atk, salt(3), tvKCoin, tvCCoin), 108)
	mustOK(t, err, "watcher commit from leaked k/c")
	_, err = r.Escalate(escIn(tvAtkAddr, at, atk, salt(3)), 113)
	mustOK(t, err, "watcher escalates")

	// The owner's corrected retry (right index) reuses the commit from 101, which is earlier: it wins.
	_, err = r.Escalate(escIn(bob, ow, owk, salt(1)), 113)
	mustOK(t, err, "owner's corrected retry replaces the watcher (earlier commit)")
	v := r.Binding(tvAddr00, 200)
	if v.RootShaHex != ow || v.Kind != KindAncestor || v.CommitHeight != 101 {
		t.Fatal("expected the owner's ancestor seal from the earlier commit")
	}
	t.Log("CLOSED: a leaked k/c does not hand the account over; the earlier owner commit replaces the watcher's seal")
}

// Second review, NEW-2. The same recovery words give the same 64 one-time keys, and the review showed
// that many addresses could be sealed with the same roots, so leaf 0 of each was the same Lamport key.
// Under R11 a root set belongs to one address, ever: every other address is refused.
func TestSecondSameWordsOnManyAccountsAllowsForgery(t *testing.T) {
	sg := newSigner("shared-words", 0)
	sha, kec := roots(sg)
	r := newR(t)
	first := chain.PackageAddress("gno.land/r/test/acct0")
	_, err := r.SealWithKey(keyIn(first, sha, kec), 100)
	mustOK(t, err, "first account with the shared words")
	for i := 1; i <= 8; i++ { // the first account is final at 140; only a final holder blocks (R11)
		a := chain.PackageAddress("gno.land/r/test/acct" + strconv.Itoa(i))
		_, err := r.SealWithKey(keyIn(a, sha, kec), 200)
		mustErrHas(t, err, "already used by another account", "same roots on account "+strconv.Itoa(i))
	}
	if !r.RootUsed(sha) || !r.RootUsed(kec) {
		t.Fatal("the roots must be recorded as used")
	}
	t.Log("CLOSED: the same words cannot seal a second account (R11)")
}

// Window bound under the new rules: at most two replacements, so the longest lock is K + 2*D2
// (checked, no finding).
func TestSecondLongestLockIsBounded(t *testing.T) {
	th, thk := roots(newSigner("L-thief", 0))
	ow, owk := roots(newSigner("L-owner", 0))
	r := newR(t)
	_, err := r.SealWithKey(keyIn(tvAddr00, th, thk), 100)
	mustOK(t, err, "tier 0")
	r.ownerCommit(t, tvAddr00, th, thk, salt(1), 100)
	_, err = r.SealWithXpub(xpubIn(tvAddr00, th, thk, salt(1)), 139)
	mustOK(t, err, "tier 1 at K-1")
	r.ancCommit(t, bob, ow, owk, salt(2), 140)
	_, err = r.Escalate(escIn(bob, ow, owk, salt(2)), 158)
	mustOK(t, err, "tier 2 at D2-1")
	if r.IsSealed(tvAddr00, 177) || !r.IsSealed(tvAddr00, 178) {
		t.Fatal("bound")
	}
}
