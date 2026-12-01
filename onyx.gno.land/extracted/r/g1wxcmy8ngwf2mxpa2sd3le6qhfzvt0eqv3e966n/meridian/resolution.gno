package meridian

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"time"
)

// ProposeResolution lets any EOA propose the market outcome after CloseTime by
// posting the market's ResolutionBond in ugnot. Opens the challenge window.
func ProposeResolution(cur realm, marketID uint64, outcomeYes bool, evidenceURL string) {
	if !cur.Previous().IsUserCall() {
		panic("meridian: ProposeResolution requires a direct EOA MsgCall")
	}
	caller := cur.Previous().Address()
	m := mustGetMarket(marketID)

	if m.Status != StatusOpen {
		panic("meridian: market is not open for resolution proposal")
	}
	now := time.Now().Unix()
	if now < m.CloseTime {
		panic("meridian: market trading window has not closed yet")
	}

	sent := requireUgnotSend()
	if sent != m.ResolutionBond {
		panic("meridian: exact resolution bond in ugnot is required")
	}

	ev := strings.TrimSpace(evidenceURL)
	if len(ev) == 0 || len(ev) > MaxEvidenceLen {
		panic("meridian: evidence URL/note must be 1..240 characters")
	}

	m.Status = StatusProposed
	m.Proposer = caller
	m.ProposedYes = outcomeYes
	m.ProposedAt = now
	m.EvidenceURL = ev

	outcome := "NO"
	if outcomeYes {
		outcome = "YES"
	}
	chain.Emit(
		"ResolutionProposed",
		"marketID", strconv.FormatUint(marketID, 10),
		"proposer", caller.String(),
		"outcome", outcome,
		"bondUgnot", strconv.FormatInt(sent, 10),
	)
}

// DisputeResolution lets any EOA other than the proposer challenge a proposed
// outcome during the challenge window by posting an equal ResolutionBond.
func DisputeResolution(cur realm, marketID uint64, counterEvidenceURL string) {
	if !cur.Previous().IsUserCall() {
		panic("meridian: DisputeResolution requires a direct EOA MsgCall")
	}
	caller := cur.Previous().Address()
	m := mustGetMarket(marketID)

	if m.Status != StatusProposed {
		panic("meridian: market does not have an active proposal")
	}
	if caller == m.Proposer {
		panic("meridian: proposer cannot dispute their own proposal")
	}
	now := time.Now().Unix()
	if now >= m.ProposedAt+m.ChallengeWindowSec {
		panic("meridian: challenge window has already elapsed")
	}

	sent := requireUgnotSend()
	if sent != m.ResolutionBond {
		panic("meridian: exact dispute bond in ugnot is required")
	}

	ev := strings.TrimSpace(counterEvidenceURL)
	if len(ev) == 0 || len(ev) > MaxEvidenceLen {
		panic("meridian: counter-evidence URL/note must be 1..240 characters")
	}

	m.Status = StatusDisputed
	m.Challenger = caller
	m.ChallengeEvidenceURL = ev

	chain.Emit(
		"ResolutionDisputed",
		"marketID", strconv.FormatUint(marketID, 10),
		"challenger", caller.String(),
		"bondUgnot", strconv.FormatInt(sent, 10),
	)
}

// FinalizeResolution is permissionless once an unchallenged proposal passes its
// challenge window. Locks the outcome and refunds the proposer's bond.
func FinalizeResolution(cur realm, marketID uint64) {
	m := mustGetMarket(marketID)
	if m.Status != StatusProposed {
		panic("meridian: market is not in proposed state")
	}
	now := time.Now().Unix()
	if now < m.ProposedAt+m.ChallengeWindowSec {
		panic("meridian: challenge window has not elapsed yet")
	}

	if m.ProposedYes {
		m.Status = StatusResolvedYes
	} else {
		m.Status = StatusResolvedNo
	}
	proposer := m.Proposer
	bond := m.ResolutionBond

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), proposer, chain.Coins{{Denom: DenomUgnot, Amount: bond}})

	chain.Emit(
		"MarketResolved",
		"marketID", strconv.FormatUint(marketID, 10),
		"status", m.Status,
		"disputed", "false",
	)
}

// ResolveDispute lets the protocol arbiter settle a disputed market, awarding
// both bonds (2 * ResolutionBond) to whichever of Proposer or Challenger won.
func ResolveDispute(cur realm, marketID uint64, outcomeYes bool) {
	if cur.Previous().Address() != arbiter {
		panic("meridian: only arbiter may resolve disputes")
	}
	m := mustGetMarket(marketID)
	if m.Status != StatusDisputed {
		panic("meridian: market is not disputed")
	}

	if outcomeYes {
		m.Status = StatusResolvedYes
	} else {
		m.Status = StatusResolvedNo
	}

	winner := m.Challenger
	if outcomeYes == m.ProposedYes {
		winner = m.Proposer
	}
	reward := m.ResolutionBond * 2

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), winner, chain.Coins{{Denom: DenomUgnot, Amount: reward}})

	chain.Emit(
		"MarketResolved",
		"marketID", strconv.FormatUint(marketID, 10),
		"status", m.Status,
		"disputed", "true",
		"bondWinner", winner.String(),
	)
}

// Claim redeems the caller's winning shares 1:1 in ugnot once a market is resolved.
func Claim(cur realm, marketID uint64) int64 {
	caller := cur.Previous().Address()
	m := mustGetMarket(marketID)
	if !isResolved(m.Status) {
		panic("meridian: market is not resolved yet")
	}

	pos := getPosition(marketID, caller)
	if pos == nil {
		panic("meridian: no position found")
	}
	if pos.Claimed {
		panic("meridian: winnings already claimed")
	}

	var payout int64
	if m.Status == StatusResolvedYes {
		payout = pos.YesShares
	} else {
		payout = pos.NoShares
	}
	if payout <= 0 {
		panic("meridian: no winning shares to claim")
	}

	// Effects before transfer
	pos.Claimed = true
	m.CollateralUgnot -= payout
	totalCollateralUgnot -= payout

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: DenomUgnot, Amount: payout}})

	chain.Emit(
		"SharesClaimed",
		"marketID", strconv.FormatUint(marketID, 10),
		"claimer", caller.String(),
		"payoutUgnot", strconv.FormatInt(payout, 10),
	)

	return payout
}

// WithdrawLiquidity allows the market creator to reclaim remaining pool winning
// collateral plus all accrued trading fees after resolution.
func WithdrawLiquidity(cur realm, marketID uint64) int64 {
	caller := cur.Previous().Address()
	m := mustGetMarket(marketID)
	if caller != m.Creator {
		panic("meridian: only market creator may withdraw liquidity")
	}
	if !isResolved(m.Status) {
		panic("meridian: market must be resolved before withdrawing liquidity")
	}
	if m.LiquidityWithdrawn {
		panic("meridian: liquidity already withdrawn")
	}

	poolWin := winningSharesInPool(m)
	fees := m.FeesAccrued
	totalOut := poolWin + fees
	if totalOut <= 0 {
		panic("meridian: nothing to withdraw")
	}

	// Effects before transfer
	m.LiquidityWithdrawn = true
	m.CollateralUgnot -= poolWin
	m.FeesAccrued = 0
	totalCollateralUgnot -= poolWin

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: DenomUgnot, Amount: totalOut}})

	chain.Emit(
		"LiquidityWithdrawn",
		"marketID", strconv.FormatUint(marketID, 10),
		"creator", caller.String(),
		"poolCollateralUgnot", strconv.FormatInt(poolWin, 10),
		"feesUgnot", strconv.FormatInt(fees, 10),
	)

	return totalOut
}
