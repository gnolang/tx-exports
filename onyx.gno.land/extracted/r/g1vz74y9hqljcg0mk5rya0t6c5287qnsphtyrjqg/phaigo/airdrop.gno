package phaigo

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

// CreateMerkleAirdropNative locks the attached ugnot for the recipients
// committed to in merkleRoot. Each leaf is
// sha256(0x00 || "phaigo:v1:leaf:" || index || ":" || address || ":" || amount)
// and inner nodes are sha256(0x01 || min(a,b) || max(a,b)).
func CreateMerkleAirdropNative(cur realm, merkleRoot string, memo string, expirySeconds int64) uint64 {
	amount := receiveNative(cur)
	return createAirdrop(cur, nativeAsset(), amount, merkleRoot, memo, expirySeconds)
}

// CreateMerkleAirdropGRC20 is CreateMerkleAirdropNative for a registered
// GRC20. The caller must first approve this realm's address for totalAmount.
func CreateMerkleAirdropGRC20(cur realm, tokenKey string, totalAmount int64, merkleRoot string, memo string, expirySeconds int64) uint64 {
	rejectCoins(cur)
	a := grc20Asset(tokenKey)
	validateAirdropParams(totalAmount, merkleRoot, memo, expirySeconds)
	receiveGRC20(cur, tokenKey, totalAmount)
	return createAirdrop(cur, a, totalAmount, merkleRoot, memo, expirySeconds)
}

func validateAirdropParams(amount int64, root, memo string, expirySeconds int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if !p.IsHash(root) {
		panic("merkle root must be 64 lowercase hex chars")
	}
	validateMemo(memo)
	validateExpiry(expirySeconds)
}

func createAirdrop(cur realm, a Asset, amount int64, root, memo string, expirySeconds int64) uint64 {
	validateAirdropParams(amount, root, memo, expirySeconds)
	creator := cur.Previous().Address()
	nextAirdropID++
	id := nextAirdropID
	t := now()
	airdrops.Set(padID(id), &MerkleAirdrop{
		ID:              id,
		Creator:         creator,
		Asset:           a,
		TotalAmount:     amount,
		RemainingAmount: amount,
		MerkleRoot:      root,
		Memo:            memo,
		CreatedAt:       t,
		ExpiresAt:       t + expirySeconds,
		ClaimedIndices:  avl.NewTree(),
	})
	addLiability(a.Key(), amount)
	indexCreator(creator, KindAirdrop, id)
	stats.TotalAirdrops++
	chain.Emit("AirdropCreated",
		"id", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"asset", a.Key(),
		"amount", strconv.FormatInt(amount, 10),
		"root", root,
	)
	return id
}

// ClaimMerkleAirdrop pays `amount` to the caller if (index, caller, amount) is
// a leaf of the airdrop's tree. proof is a comma-separated list of sibling
// hashes from leaf to root (empty for a one-recipient tree). Because the
// caller's address is part of the leaf, a proof is useless to anyone else.
func ClaimMerkleAirdrop(cur realm, airdropID uint64, index uint64, amount int64, proof string) {
	rejectCoins(cur)
	ad := mustAirdrop(airdropID)
	if ad.Refunded {
		panic("airdrop was reclaimed")
	}
	if now() >= ad.ExpiresAt {
		panic("airdrop expired")
	}
	if amount <= 0 || amount > ad.RemainingAmount {
		panic("invalid amount")
	}
	key := padID(index)
	if ad.ClaimedIndices.Has(key) {
		panic("index already claimed")
	}
	caller := cur.Previous().Address()
	siblings, err := p.ParseProof(proof)
	if err != nil {
		panic(err)
	}
	leaf := p.HashMerkleLeaf(index, string(caller), amount)
	if !p.VerifyMerkleProof(ad.MerkleRoot, leaf, siblings) {
		panic("invalid merkle proof")
	}

	ad.ClaimedIndices.Set(key, caller)
	ad.ClaimCount++
	ad.RemainingAmount -= amount
	subLiability(ad.Asset.Key(), amount)
	recordClaimer(caller)

	pay(cur, ad.Asset, caller, amount)
	chain.Emit("AirdropClaimed",
		"id", strconv.FormatUint(airdropID, 10),
		"index", strconv.FormatUint(index, 10),
		"claimer", string(caller),
		"amount", strconv.FormatInt(amount, 10),
	)
}

// ReclaimMerkleAirdrop returns the unclaimed balance to the creator after expiry.
func ReclaimMerkleAirdrop(cur realm, airdropID uint64) int64 {
	rejectCoins(cur)
	ad := mustAirdrop(airdropID)
	if cur.Previous().Address() != ad.Creator {
		panic("only the creator can reclaim")
	}
	if ad.Refunded {
		panic("already reclaimed")
	}
	if ad.RemainingAmount == 0 {
		panic("nothing left to reclaim")
	}
	if now() < ad.ExpiresAt {
		panic("airdrop has not expired")
	}
	amount := ad.RemainingAmount
	ad.RemainingAmount = 0
	ad.Refunded = true
	subLiability(ad.Asset.Key(), amount)

	pay(cur, ad.Asset, ad.Creator, amount)
	chain.Emit("AirdropRefunded", "id", strconv.FormatUint(airdropID, 10), "amount", strconv.FormatInt(amount, 10))
	return amount
}

func airdropStatus(ad *MerkleAirdrop) string {
	switch {
	case ad.Refunded:
		return "refunded"
	case ad.RemainingAmount == 0:
		return "empty"
	case now() >= ad.ExpiresAt:
		return "expired"
	}
	return "open"
}
