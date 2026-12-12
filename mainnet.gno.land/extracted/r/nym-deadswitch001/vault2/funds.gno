// Funds: custody and claims.
//
// The realm holds coins for every vault, so it keeps one balance per vault ???
// no vault can ever spend another's money, and every payout is derivable from
// the balance times a registered share.
//
// Two rules make claims safe:
//
//   - Payouts are computed against a base snapshotted at the *first* claim, so
//     heirs claiming in any order all get paid against the same number. A
//     late claim cannot shrink an early one's entitlement.
//   - The vault accepts no deposits once claimable, so the base cannot be
//     diluted mid-split by anyone ??? including the owner, who is by then locked
//     out.
//
// Shares are floor-divided, so the sum of claims never exceeds the balance;
// any dust stays in the vault and is withdrawable by the owner only once
// every heir has claimed.
package vault2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// DenomGNOT is the native GNOT rail.
const DenomGNOT = "ugnot"

// Deposit books the native coins attached to this transaction into the vault.
// Anyone may fund a vault; only the balance, never the split, changes.
func Deposit(cur realm, id int) {
	v := mustVault(id)
	require(cur.Previous().IsUserCall(), "only direct user calls are accepted")

	sent := unsafe.OriginSend()
	require(sent.AmountOf(DenomGNOT) > 0, "send ugnot with the call")
	require(len(sent) == 1, "only ugnot is accepted")

	st := v.Status(time.Now())
	require(!st.terminal() && st != StateClaimable, "vault is not accepting deposits")

	v.gnot += sent.AmountOf(DenomGNOT)
}

// Withdraw pays amount out of the vault to its owner. Healthy vaults only ???
// plus the post-claim remainder, when every heir has already been paid and
// there is nobody left to protect.
func Withdraw(cur realm, id int, amount int64) {
	v := mustOwnedVault(cur, id)
	st := v.Status(time.Now())

	require(st == StatePing || st == StateClosed ||
		(st == StateClaimable && v.shareSum() == 0),
		"only a healthy vault can withdraw")
	require(amount > 0, "amount must be positive")
	require(amount <= v.gnot, "insufficient vault balance")

	v.gnot -= amount
	sendCoins(cur, v.owner, amount)
}

// Claim pays the caller their registered share of everything the vault
// holds ??? GNOT and every GRC20 pot, in one call. Callable only once the vault
// is claimable, only by a registered heir, and only once per heir.
func Claim(cur realm, id int) {
	v := mustVault(id)
	require(cur.Previous().IsUserCall(), "only direct user calls are accepted")
	caller := cur.Previous().Address()

	raw := v.heirs.Get(string(caller))
	require(raw != nil, "only registered heirs may claim")
	h := raw.(*Heir)

	// An heir's own retry is diagnosed before the clock, so a repeat claim
	// says exactly what went wrong instead of reporting a state the heir
	// has in fact already acted in.
	require(!h.claimed, "share already claimed")

	now := time.Now()
	require(v.Status(now) == StateClaimable, "vault is not claimable")

	// Snapshot at the first claim: everyone is paid against the same base,
	// whoever claims first.
	if v.gnotBase == 0 {
		v.gnotBase = v.gnot
	}
	payout := v.gnotBase * h.share / ShareTotal

	h.claimed = true
	v.claimedShares += h.share
	v.gnot -= payout

	if payout > 0 {
		sendCoins(cur, caller, payout)
	}

	// Every registered GRC20 pot pays out of its own balance, against its
	// own snapshot. A GNOT payout cannot reach a token pot and vice versa.
	v.payTokenShares(cur, caller, h.share)

	// Every registered share taken: the vault is finished, and whatever dust
	// floor-division left belongs to the owner.
	if v.shareSum() > 0 && v.claimedShares >= v.shareSum() {
		v.closedAt = now
	}

	chain.Emit("claim",
		"vault", strconv.Itoa(v.id),
		"heir", string(caller),
		"amount", strconv.FormatInt(payout, 10),
	)
}

// refund pays the whole vault balance back to the owner, used by Cancel.
func (v *Vault) refund(cur realm) {
	if v.gnot == 0 {
		return
	}
	amount := v.gnot
	v.gnot = 0
	sendCoins(cur, v.owner, amount)
}

// sendCoins moves native coins from this realm to addr.
func sendCoins(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: DenomGNOT, Amount: amount}})
}

// GnotBalance reports a vault's tracked GNOT balance.
func GnotBalance(id int) int64 { return mustVault(id).gnot }

// ClaimableShare reports what an heir would be paid right now, without
// claiming: the informational half of the claim window.
func ClaimableShare(id int, heir address) int64 {
	v := mustVault(id)
	raw := v.heirs.Get(string(heir))
	if raw == nil || raw.(*Heir).claimed {
		return 0
	}
	base := v.gnotBase
	if base == 0 {
		base = v.gnot
	}
	return base * raw.(*Heir).share / ShareTotal
}
