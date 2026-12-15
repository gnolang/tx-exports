package vault

import (
	"chain"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
)

func ClaimDeposit(cur realm, id int64) int64 {
	begin()
	requireInitialized()
	r := controlled(cur, id)
	if r.kind != "DEPOSIT" {
		panic("vault: not a deposit")
	}
	amount := r.claimShares
	if amount == 0 {
		finish()
		return 0
	}
	before, receiverBefore := shares.BalanceOf(Address()), shares.BalanceOf(r.controller)
	r.claimShares = 0
	r.claimedShares = vmath.Add(r.claimedShares, amount)
	depositClaimShares = vmath.Sub(depositClaimShares, amount)
	if err := shareLedger.Transfer(Address(), r.controller, amount); err != nil {
		panic(err)
	}
	if vmath.Sub(before, shares.BalanceOf(Address())) != amount || vmath.Sub(shares.BalanceOf(r.controller), receiverBefore) != amount {
		panic("vault: share claim receipt mismatch")
	}
	finish()
	chain.Emit("DepositClaimed", "id", decimal(id), "shares", decimal(amount))
	return amount
}

func ClaimRedeem(cur realm, id int64) int64 {
	begin()
	requireInitialized()
	r := controlled(cur, id)
	if r.kind != "REDEEM" {
		panic("vault: not a redemption")
	}
	amount := r.claimAssets
	if amount != claim_escrow.Remaining(id) {
		panic("vault: claim obligation mismatch")
	}
	if amount == 0 {
		finish()
		return 0
	}
	r.claimAssets = 0
	r.claimedAssets = vmath.Add(r.claimedAssets, amount)
	fundedClaims = vmath.Sub(fundedClaims, amount)
	if claim_escrow.Pay(cross(cur), id) != amount {
		panic("vault: claim payment mismatch")
	}
	finish()
	chain.Emit("RedemptionClaimed", "id", decimal(id), "assets", decimal(amount))
	return amount
}
