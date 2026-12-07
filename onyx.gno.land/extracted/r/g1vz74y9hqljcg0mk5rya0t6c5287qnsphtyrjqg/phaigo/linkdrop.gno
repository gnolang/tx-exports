package phaigo

import (
	"chain"
	"strconv"
)

// CreateLinkDropNative locks the attached ugnot behind secretHash
// (hex sha256("phaigo:v1:secret:" + secret)). Whoever holds the secret can
// claim until expiry. With requireCommit the claim takes two transactions
// (commit, then reveal) so the secret in the reveal cannot be used by
// anyone who sees it in flight.
func CreateLinkDropNative(cur realm, secretHash string, memo string, expirySeconds int64, requireCommit bool) uint64 {
	amount := receiveNative(cur)
	return createLink(cur, nativeAsset(), amount, secretHash, memo, expirySeconds, requireCommit)
}

// CreateLinkDropGRC20 is CreateLinkDropNative for a registered GRC20. The
// caller must first approve this realm's address for at least amount.
func CreateLinkDropGRC20(cur realm, tokenKey string, amount int64, secretHash string, memo string, expirySeconds int64, requireCommit bool) uint64 {
	rejectCoins(cur)
	a := grc20Asset(tokenKey)
	validateLinkParams(secretHash, memo, expirySeconds)
	receiveGRC20(cur, tokenKey, amount)
	return createLink(cur, a, amount, secretHash, memo, expirySeconds, requireCommit)
}

func validateLinkParams(secretHash, memo string, expirySeconds int64) {
	validateSecretHash(secretHash)
	validateMemo(memo)
	validateExpiry(expirySeconds)
}

func createLink(cur realm, a Asset, amount int64, secretHash, memo string, expirySeconds int64, requireCommit bool) uint64 {
	validateLinkParams(secretHash, memo, expirySeconds)
	if amount <= 0 {
		panic("amount must be positive")
	}
	creator := cur.Previous().Address()
	nextLinkID++
	id := nextLinkID
	t := now()
	linkDrops.Set(padID(id), &LinkDrop{
		ID:            id,
		Creator:       creator,
		Asset:         a,
		Amount:        amount,
		SecretHash:    secretHash,
		Memo:          memo,
		RequireCommit: requireCommit,
		CreatedAt:     t,
		ExpiresAt:     t + expirySeconds,
	})
	addLiability(a.Key(), amount)
	indexCreator(creator, KindLink, id)
	stats.TotalLinkDrops++
	chain.Emit("LinkDropCreated",
		"id", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"asset", a.Key(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// CommitLinkClaim records sha256-based commitment
// HashCommitment("link", id, caller, secret) for a drop that requires it.
// Committing again replaces the caller's previous commitment.
func CommitLinkClaim(cur realm, dropID uint64, commitHash string) {
	rejectCoins(cur)
	d := mustLink(dropID)
	assertLinkOpen(d)
	if !d.RequireCommit {
		panic("this drop does not use commit-reveal; call ClaimLinkDrop")
	}
	storeCommit(KindLink, dropID, cur.Previous().Address(), commitHash)
	chain.Emit("ClaimCommitted", "kind", KindLink, "id", strconv.FormatUint(dropID, 10))
}

// ClaimLinkDrop pays the drop to the caller if secret matches.
func ClaimLinkDrop(cur realm, dropID uint64, secret string) {
	rejectCoins(cur)
	d := mustLink(dropID)
	assertLinkOpen(d)
	caller := cur.Previous().Address()
	checkSecret(secret, d.SecretHash)
	if d.RequireCommit {
		consumeCommit(KindLink, dropID, caller, secret)
	}

	d.Claimed = true
	d.ClaimedBy = caller
	d.ClaimedAt = now()
	subLiability(d.Asset.Key(), d.Amount)
	recordClaimer(caller)

	pay(cur, d.Asset, caller, d.Amount)
	chain.Emit("LinkDropClaimed",
		"id", strconv.FormatUint(dropID, 10),
		"claimer", string(caller),
		"amount", strconv.FormatInt(d.Amount, 10),
	)
}

// ReclaimLinkDrop returns an unclaimed drop to its creator. The creator may do
// this at any time, which also cancels a link that was shared by mistake.
func ReclaimLinkDrop(cur realm, dropID uint64) {
	rejectCoins(cur)
	d := mustLink(dropID)
	if cur.Previous().Address() != d.Creator {
		panic("only the creator can reclaim")
	}
	if d.Claimed || d.Refunded {
		panic("drop already settled")
	}
	d.Refunded = true
	subLiability(d.Asset.Key(), d.Amount)

	pay(cur, d.Asset, d.Creator, d.Amount)
	chain.Emit("LinkDropRefunded", "id", strconv.FormatUint(dropID, 10), "amount", strconv.FormatInt(d.Amount, 10))
}

func assertLinkOpen(d *LinkDrop) {
	if d.Claimed {
		panic("drop already claimed")
	}
	if d.Refunded {
		panic("drop was reclaimed by its creator")
	}
	if now() >= d.ExpiresAt {
		panic("drop expired")
	}
}

func linkStatus(d *LinkDrop) string {
	switch {
	case d.Claimed:
		return "claimed"
	case d.Refunded:
		return "refunded"
	case now() >= d.ExpiresAt:
		return "expired"
	}
	return "open"
}
