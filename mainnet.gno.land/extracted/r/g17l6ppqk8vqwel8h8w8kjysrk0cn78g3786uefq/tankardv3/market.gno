package tankardv3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

func bank(cur realm) banker.Banker {
	return banker.NewBanker(banker.BankerTypeRealmSend, cur)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bank(cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic(ErrSendOneCoin)
	}
	return sent[0].Amount
}

func requireUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("court: only direct user calls accepted")
	}
	return cur.Previous().Address()
}

// CreateMarket opens a market. Send the creator bond (1 GNOT) with the call;
// it is refunded when the market settles for real. challengeSecs is how long
// a proposed result can be disputed (300 to 604800 seconds).
func CreateMarket(cur realm, question, outcomesCsv, category, source string, closeUnix int64, minBet int64, challengeSecs int64) uint64 {
	creator := requireUser(cur)
	if sentUgnot() != CreatorBond {
		panic(ErrBadBond)
	}
	if challengeSecs < MinChallenge || challengeSecs > MaxChallenge {
		panic(ErrBadChallenge)
	}
	m, err := pm.NewMarket(nextMarketID, question, splitCsv(outcomesCsv), category, source, timeUnix(closeUnix), now(), minBet)
	if err != nil {
		panic(err)
	}
	markets[m.ID] = m
	settles[m.ID] = &Settle{Creator: creator, CreatorBond: CreatorBond, ChallengeSecs: challengeSecs, Phase: PhaseBetting}
	marketIDs = append(marketIDs, m.ID)
	nextMarketID++
	snapshot(m.ID, m)
	pushEvent("created", m.ID, creator, m.Question)
	chain.Emit("MarketCreated", "market", uitoa(m.ID), "creator", creator.String(), "question", m.Question)
	return m.ID
}

// Bet stakes the ugnot sent with the call on one outcome.
func Bet(cur realm, mid uint64, outcome int) int64 {
	caller := requireUser(cur)
	if caller == admin {
		panic(ErrAdminConflict)
	}
	m := getMarket(mid)
	amount := sentUgnot()
	if err := m.ValidateBet(outcome, amount, now()); err != nil {
		panic(err)
	}
	m.Stake(outcome, amount)
	positions[posKeyOf(mid, caller, outcome)] += amount
	sk := stakeKeyOf(mid, caller)
	stakeTotals[sk] += amount
	if !seen[sk] {
		seen[sk] = true
		m.DistinctBettors++
		if _, known := participated[caller]; !known {
			allBettors = append(allBettors, caller)
		}
		participated[caller] = append(participated[caller], mid)
	}
	snapshot(mid, m)
	pushEvent("bet", mid, caller, m.Outcomes[outcome].Name+" "+itoa(amount))
	chain.Emit("BetPlaced", "market", uitoa(mid), "bettor", caller.String(), "outcome", m.Outcomes[outcome].Name, "amount", itoa(amount))
	return amount
}

// Claim pays a resolved market (stake plus share of the losing pool) or
// refunds a void market's stake.
func Claim(cur realm, mid uint64) int64 {
	caller := requireUser(cur)
	m := getMarket(mid)
	ck := stakeKeyOf(mid, caller)
	if claimed[ck] {
		panic(ErrAlreadyClaim)
	}
	var amount int64
	switch m.Status {
	case pm.Resolved:
		stake := positions[posKeyOf(mid, caller, m.WinningOutcome)]
		amount = m.Payout(stake)
	case pm.Void:
		amount = stakeTotals[ck]
	default:
		panic(pm.ErrNotResolved)
	}
	if amount <= 0 {
		panic(ErrNothingClaim)
	}
	claimed[ck] = true
	pay(cur, caller, amount)
	pushEvent("claim", mid, caller, itoa(amount))
	chain.Emit("Claimed", "market", uitoa(mid), "bettor", caller.String(), "amount", itoa(amount))
	return amount
}

// WithdrawTreasury sends protocol fees and forfeited bonds to the barkeep.
func WithdrawTreasury(cur realm) int64 {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	if treasuryTotal <= 0 {
		panic(ErrEmptyTreasury)
	}
	amount := treasuryTotal
	treasuryTotal = 0
	pay(cur, admin, amount)
	return amount
}

func cleanNote(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > MaxNoteLen {
		panic(ErrNoteTooLong)
	}
	return s
}
