// Exact current vault receivables. The reward component follows the moment
// an incentive award enters pending collateral; it is never inferred from a
// total balance, a user's claim timing, or a sale price.
package router

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

const VaultAccountingSchemaVersion = 1

// creditPending preserves the existing combined payout while recording which
// credits came from the funded incentive pot. It can start attribution once
// old pending collateral is empty; a nonempty legacy amount stays unknown.
func (st *sideStake) creditPending(amount *uint256.Uint, reward bool) {
	if st.pendingRewards == nil && st.pending.IsZero() {
		st.pendingRewards = zero()
	}
	if reward && st.pendingRewards != nil {
		st.pendingRewards = math.Add(st.pendingRewards, amount)
	}
	st.pending = math.Add(st.pending, amount)
}

// takePending is the common payout drain. Claims still pay both categories
// together; clearing the attribution alongside pending prevents a paid reward
// from appearing again after a later sale or withdrawal.
func (st *sideStake) takePending() *uint256.Uint {
	amount := st.pending.Clone()
	st.pending = zero()
	st.pendingRewards = zero()
	return amount
}

type VaultAccountingSide struct {
	Complete     bool
	Claimable    *uint256.Uint
	SaleProceeds *uint256.Uint
	Rewards      *uint256.Uint
}

type VaultAccountingView struct {
	Complete     bool
	Claimable    *uint256.Uint
	SaleProceeds *uint256.Uint
	Rewards      *uint256.Uint
	Yes, No      VaultAccountingSide
}

func emptyVaultAccountingSide() VaultAccountingSide {
	return VaultAccountingSide{Complete: true, Claimable: zero(), SaleProceeds: zero(), Rewards: zero()}
}

func (v *vaultSide) accounting(st *sideStake, award sideAward) VaultAccountingSide {
	gain, reward := v.gain(st), v.rewardIn(st, award)
	total := math.Add(st.pending, math.Add(gain, reward))
	if st.pendingRewards == nil && !st.pending.IsZero() {
		return VaultAccountingSide{Complete: false, Claimable: total, SaleProceeds: zero(), Rewards: zero()}
	}
	pendingRewards := st.pendingRewards
	if pendingRewards == nil {
		pendingRewards = zero()
	}
	if pendingRewards.Gt(st.pending) {
		errors.Fail(errors.State, "vault reward attribution exceeds pending collateral")
	}
	return VaultAccountingSide{Complete: true, Claimable: total,
		SaleProceeds: math.Add(math.Sub(st.pending, pendingRewards), gain),
		Rewards:      math.Add(pendingRewards, reward)}
}

// VaultAccountingOf returns the current receivables on both sides, including
// unfrozen rewards from the close onward, using the same awards as ClaimProceeds.
// A cooldown restricts when the amount can be paid, not its amount. Complete
// is false only for nonempty legacy pending collateral without attribution;
// in that case SaleProceeds and Rewards must not be interpreted as amounts.
// This view changes no balance, snapshots, scores, or incentive allocation.
func VaultAccountingOf(marketId string, account address) VaultAccountingView {
	return vaultAccountingAt(marketId, account, nowUnix())
}

func vaultAccountingAt(marketId string, account address, asOf int64) VaultAccountingView {
	errors.RequireAddress("account", account)
	if asOf < 0 || asOf > nowUnix() {
		errors.Fail(errors.Validation, "accounting time must be between zero and the query context time")
	}
	yes, no := emptyVaultAccountingSide(), emptyVaultAccountingSide()
	if !IsBootstrapped(marketId) {
		// Validate the id while allowing ordinary markets which have no router
		// vault. These still appear in the live market/portfolio catalogue.
		pamm.MarketInfo(marketId)
		return VaultAccountingView{Complete: true, Claimable: zero(), SaleProceeds: zero(), Rewards: zero(), Yes: yes, No: no}
	}
	v := getVault(marketId)
	if asOf < v.budgetClock.last {
		errors.Fail(errors.Validation, "accounting time precedes the stored vault clock; an explicit time cannot restore earlier stored state")
	}
	if p := getPositionIfAny(marketId, account); p != nil {
		// Before the close the incentive is unearned. An explicit observer time
		// must not project a closed-market reward into that earlier time. This
		// view still uses the supplied stored state: it does not reconstruct an
		// earlier vault. After close awards uses the stored close accumulator.
		yesAward := sideAward{pot: zero(), exposure: zero()}
		noAward := sideAward{pot: zero(), exposure: zero()}
		if asOf >= pamm.GetMarket(marketId).Close {
			yesAward, noAward = awards(marketId, v)
		}
		yes, no = v.yes.accounting(p.yes, yesAward), v.no.accounting(p.no, noAward)
	}
	result := VaultAccountingView{Complete: yes.Complete && no.Complete,
		Claimable: math.Add(yes.Claimable, no.Claimable), SaleProceeds: zero(), Rewards: zero(), Yes: yes, No: no}
	if result.Complete {
		result.SaleProceeds = math.Add(yes.SaleProceeds, no.SaleProceeds)
		result.Rewards = math.Add(yes.Rewards, no.Rewards)
	}
	return result
}

func vaultAccountingAmount(key string, complete bool, amount *uint256.Uint) string {
	if !complete {
		return liveString(key) + ":null"
	}
	return liveText(key, amount.String())
}

func vaultAccountingReason(complete bool) string {
	if complete {
		return "\"accountingReason\":null"
	}
	return liveText("accountingReason", "legacy_pending_collateral_not_attributed")
}

func vaultAccountingSideJSON(side VaultAccountingSide) string {
	return liveObject(liveBool("accountingComplete", side.Complete), liveText("claimableRaw", side.Claimable.String()),
		vaultAccountingAmount("saleProceedsRaw", side.Complete, side.SaleProceeds),
		vaultAccountingAmount("rewardsRaw", side.Complete, side.Rewards))
}

// FrontendVaultAccountingJSON is a bounded public read of the exact current
// proceeds/rewards split. It makes no assertion about lifetime rewards, cost
// basis or historical profit. The existing combined claim remains the payout.
func FrontendVaultAccountingJSON(marketId string, account address) string {
	return frontendVaultAccountingAtJSON(marketId, account, nowUnix(), "query-context")
}

// FrontendVaultAccountingAtJSON takes an explicit observer time compatible
// with the stored vault clock. It does not restore earlier realm storage.
// On the pinned 9956370 runtime, VM object bytes reside in an unversioned base
// store, so an RPC height is not evidence of historical realm state. History
// readers must replay committed events and reconcile only current reads.
// observedHeight remains query-context metadata, not proof of state history.
func FrontendVaultAccountingAtJSON(marketId string, account address, blockTime int64) string {
	return frontendVaultAccountingAtJSON(marketId, account, blockTime, "explicit-block-time")
}

func frontendVaultAccountingAtJSON(marketId string, account address, asOf int64, timeBasis string) string {
	a := vaultAccountingAt(marketId, account, asOf)
	remaining, unlockAt := int64(0), int64(0)
	if IsBootstrapped(marketId) {
		if p := getPositionIfAny(marketId, account); p != nil {
			remaining = p.cooldownLeft(asOf)
		}
		unlockAt = liveUnlockAt(marketId, account)
	}
	return liveObject(liveNumber("schemaVersion", VaultAccountingSchemaVersion), liveText("marketId", marketId),
		liveText("account", account.String()), liveBool("accountingComplete", a.Complete), vaultAccountingReason(a.Complete),
		liveText("claimableRaw", a.Claimable.String()), vaultAccountingAmount("saleProceedsRaw", a.Complete, a.SaleProceeds),
		vaultAccountingAmount("rewardsRaw", a.Complete, a.Rewards), "\"yes\":"+vaultAccountingSideJSON(a.Yes),
		"\"no\":"+vaultAccountingSideJSON(a.No),
		liveText("cooldownRemaining", strconv.FormatInt(remaining, 10)),
		liveText("unlockAt", strconv.FormatInt(unlockAt, 10)),
		liveText("observedHeight", strconv.FormatInt(runtime.ChainHeight(), 10)),
		liveText("observedAt", strconv.FormatInt(asOf, 10)), liveText("timeBasis", timeBasis))
}

// emitVaultClaim retains the old event's amount and owner, and adds exact
// category amounts and the actual payee for independent history accounting.
func emitVaultClaim(marketId string, owner, recipient address, total *uint256.Uint, a VaultAccountingView) {
	attributes := []string{"marketId", marketId, "user", owner.String(), "amount", total.String(),
		"schemaVersion", "1", "caller", owner.String(), "recipient", recipient.String(), "accountingComplete", boolString(a.Complete)}
	if a.Complete {
		attributes = append(attributes, "saleProceedsRaw", a.SaleProceeds.String(), "rewardsRaw", a.Rewards.String(),
			"yesSaleProceedsRaw", a.Yes.SaleProceeds.String(), "noSaleProceedsRaw", a.No.SaleProceeds.String(),
			"yesRewardsRaw", a.Yes.Rewards.String(), "noRewardsRaw", a.No.Rewards.String())
	} else {
		attributes = append(attributes, "accountingReason", "legacy_pending_collateral_not_attributed")
	}
	chain.Emit("ProceedsClaimed", attributes...)
}
