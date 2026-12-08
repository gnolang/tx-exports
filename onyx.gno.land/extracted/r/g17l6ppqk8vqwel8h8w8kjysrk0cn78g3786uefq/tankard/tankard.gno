// Package tankard is the Tankard realm: the Gno.land tavern's prediction
// market. Anyone can stake ugnot on the outcome of an event; when the event
// settles, winners split the pot parimutuel-style (see the companion package
// p/.../tankard/pm for the math). The house keeps a 2% fee on the losing
// pool. Markets that go wrong can be voided, and every stake is then
// refundable in full.
//
// All state lives on-chain. The realm renders a live board as markdown for
// gnoweb and exposes JSON view functions for the Tankard web app.
package tankard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// admin is the deployer. It creates, resolves and voids markets and withdraws
// the collected house fees. It can never touch staked coins: payouts and
// refunds go only to the addresses that placed the stakes.
var admin = address("g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq")

// House fee, mirrored from pm for display.
const feeBps = pm.FeeBps

var (
	markets       = map[uint64]*pm.Market{}
	marketIDs     []uint64 // creation order
	nextMarketID  = uint64(1)
	positions     = map[string]int64{} // mid|addr|outcome -> stake
	stakeTotals   = map[string]int64{} // mid|addr -> total staked (void refunds)
	bettorSeen    = map[string]bool{}  // mid|addr -> seen
	claimed       = map[string]bool{}  // mid|addr -> claimed
	totalWon      = map[address]int64{} // net winnings claimed, leaderboard
	totalStaked   = map[address]int64{} // lifetime stake per address
	leaderboard   []address            // addresses with a win, insertion order
	treasuryTotal = int64(0)            // fees collected across all markets
)

var (
	ErrNotAdmin       = errors.New("tankard: caller is not the barkeep (admin)")
	ErrNoSuchMarket   = errors.New("tankard: no such market")
	ErrSendExactUqnot = errors.New("tankard: send exactly one ugnot amount with your bet")
	ErrNothingToClaim = errors.New("tankard: nothing to claim")
	ErrAlreadyClaimed = errors.New("tankard: already claimed")
	ErrEmptyTreasury  = errors.New("tankard: treasury is empty")
)

// --- admin ---

func assertAdmin(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() || prev.Address() != admin {
		panic(ErrNotAdmin)
	}
}

// splitCsv parses a comma-separated outcome list, trimming spaces.
func splitCsv(s string) []string {
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

// CreateMarket opens a new market. closeUnix is the betting close time in
// unix seconds (UTC). Only the barkeep can create markets.
// CreateMarket opens a new market. outcomesCsv is comma-separated
// ("Yes,No"); maketx call args do not support slices, so callers pass one
// string and the realm splits it.
func CreateMarket(cur realm, question, outcomesCsv, category, source string, closeUnix int64, minBet int64) uint64 {
	assertAdmin(cur)
	outcomes := splitCsv(outcomesCsv)
	m, err := pm.NewMarket(nextMarketID, question, outcomes, category, source, time.Unix(closeUnix, 0), now(), minBet)
	if err != nil {
		panic(err)
	}
	markets[m.ID] = m
	marketIDs = append(marketIDs, m.ID)
	nextMarketID++
	chain.Emit("MarketCreated", "market", uitoa(m.ID), "question", m.Question, "category", m.Category)
	return m.ID
}

// Resolve settles a market on the winning outcome after its close time.
// note records the evidence (e.g. "BTC closed at 104,213 on coinmarketcap").
func Resolve(cur realm, mid uint64, winningOutcome int, note string) {
	assertAdmin(cur)
	m := getMarket(mid)
	if err := m.ValidateResolve(winningOutcome, now()); err != nil {
		panic(err)
	}
	fee := m.Resolve(winningOutcome, note)
	treasuryTotal += fee
	chain.Emit("MarketResolved", "market", uitoa(mid), "outcome", m.Outcomes[winningOutcome].Name, "fee", itoa(fee))
}

// Void cancels a market. Every bettor can reclaim their full stake.
func Void(cur realm, mid uint64, reason string) {
	assertAdmin(cur)
	m := getMarket(mid)
	if m.Status != pm.Open {
		panic(pm.ErrMarketNotOpen)
	}
	m.Status = pm.Void
	m.ResolutionNote = strings.TrimSpace(reason)
	chain.Emit("MarketVoided", "market", uitoa(mid), "reason", m.ResolutionNote)
}

// WithdrawTreasury sends the collected house fees to the barkeep.
// Staked coins and unclaimed payouts are never touched.
func WithdrawTreasury(cur realm) int64 {
	assertAdmin(cur)
	if treasuryTotal <= 0 {
		panic(ErrEmptyTreasury)
	}
	amount := treasuryTotal
	treasuryTotal = 0
	bank(cur).SendCoins(cur.Address(), admin, chain.Coins{{Denom: "ugnot", Amount: amount}})
	chain.Emit("TreasuryWithdrawn", "amount", itoa(amount))
	return amount
}

// --- bettors ---

// Bet stakes the ugnot sent with the transaction on one outcome of a market.
func Bet(cur realm, mid uint64, outcome int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tankard: only direct user calls accepted")
	}
	m := getMarket(mid)
	amount := sentUgnot()
	if err := m.ValidateBet(outcome, amount, now()); err != nil {
		panic(err)
	}
	caller := cur.Previous().Address()
	m.Stake(outcome, amount)

	posKey := posKeyOf(mid, caller, outcome)
	positions[posKey] += amount
	stakeTotals[stakeKeyOf(mid, caller)] += amount
	totalStaked[caller] += amount
	if !bettorSeen[stakeKeyOf(mid, caller)] {
		bettorSeen[stakeKeyOf(mid, caller)] = true
		m.DistinctBettors++
	}
	chain.Emit("BetPlaced", "market", uitoa(mid), "bettor", caller.String(), "outcome", m.Outcomes[outcome].Name, "amount", itoa(amount))
	return amount
}

// Claim pays out a resolved market (stake + share of the losing pool) or
// refunds a voided market's full stake. Anyone can claim for themselves.
func Claim(cur realm, mid uint64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("tankard: only direct user calls accepted")
	}
	m := getMarket(mid)
	caller := cur.Previous().Address()
	cKey := stakeKeyOf(mid, caller)
	if claimed[cKey] {
		panic(ErrAlreadyClaimed)
	}

	var amount int64
	switch m.Status {
	case pm.Resolved:
		stake := positions[posKeyOf(mid, caller, m.WinningOutcome)]
		if stake <= 0 {
			panic(ErrNothingToClaim)
		}
		amount = m.Payout(stake)
		if amount <= 0 {
			panic(ErrNothingToClaim)
		}
		recordWin(caller, amount-stake)
	case pm.Void:
		amount = stakeTotals[cKey]
		if amount <= 0 {
			panic(ErrNothingToClaim)
		}
	default:
		panic(pm.ErrNotResolved)
	}

	claimed[cKey] = true
	bank(cur).SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
	chain.Emit("Claimed", "market", uitoa(mid), "bettor", caller.String(), "amount", itoa(amount))
	return amount
}

func less(a, b LeaderboardEntry) bool {
	if a.NetWon != b.NetWon {
		return a.NetWon > b.NetWon
	}
	return a.Address.String() < b.Address.String()
}

func recordWin(caller address, net int64) {
	if _, ok := totalWon[caller]; !ok {
		leaderboard = append(leaderboard, caller)
	}
	totalWon[caller] += net
}

// --- views (read-only, used by Render and the web app) ---

// GetMarket returns the market or nil.
func GetMarket(mid uint64) *pm.Market { return markets[mid] }

// MarketCount returns how many markets exist.
func MarketCount() int { return len(marketIDs) }

// MarketIDs returns a copy of the market ids in creation order.
func MarketIDs() []uint64 { return append([]uint64(nil), marketIDs...) }

// PositionOf returns the caller's stake on one outcome of a market.
func PositionOf(mid uint64, addr address, outcome int) int64 {
	return positions[posKeyOf(mid, addr, outcome)]
}

// StakeTotalOf returns an address's total stake on a market.
func StakeTotalOf(mid uint64, addr address) int64 {
	return stakeTotals[stakeKeyOf(mid, addr)]
}

// HasClaimed reports whether addr already claimed on a market.
func HasClaimed(mid uint64, addr address) bool { return claimed[stakeKeyOf(mid, addr)] }

// TotalWon returns an address's net winnings (payouts minus winning stakes).
func TotalWon(addr address) int64 { return totalWon[addr] }

// TotalStaked returns an address's lifetime stake.
func TotalStaked(addr address) int64 { return totalStaked[addr] }

// TreasuryTotal returns the house fees collected so far.
func TreasuryTotal() int64 { return treasuryTotal }

// FeeBps returns the house fee in basis points.
func FeeBps() int64 { return feeBps }

// AdminAddress returns the barkeep's address.
func AdminAddress() address { return admin }

// LeaderboardEntry is one row of the winnings leaderboard.
type LeaderboardEntry struct {
	Address address
	NetWon  int64
}

// TopWinners returns up to n leaderboard rows, best first.
func TopWinners(n int) []LeaderboardEntry {
	entries := make([]LeaderboardEntry, 0, len(leaderboard))
	for _, addr := range leaderboard {
		entries = append(entries, LeaderboardEntry{Address: addr, NetWon: totalWon[addr]})
	}
	// insertion sort: best net winnings first, address as tiebreak.
	// The leaderboard is small (one row per winning address), so this is cheap.
	for i := 1; i < len(entries); i++ {
		for j := i; j > 0 && less(entries[j], entries[j-1]); j-- {
			entries[j], entries[j-1] = entries[j-1], entries[j]
		}
	}
	if n > 0 && len(entries) > n {
		entries = entries[:n]
	}
	return entries
}

// --- internals ---

func getMarket(mid uint64) *pm.Market {
	m := markets[mid]
	if m == nil {
		panic(ErrNoSuchMarket)
	}
	return m
}

func bank(cur realm) banker.Banker {
	return banker.NewBanker(banker.BankerTypeRealmSend, cur)
}

func now() time.Time { return time.Now() }

// sentUgnot returns the ugnot amount sent with the current transaction and
// panics if anything else (or a mix) was sent.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" {
		panic(ErrSendExactUqnot)
	}
	return sent[0].Amount
}

func posKeyOf(mid uint64, addr address, outcome int) string {
	return uitoa(mid) + "|" + addr.String() + "|" + strconv.Itoa(outcome)
}

func stakeKeyOf(mid uint64, addr address) string {
	return uitoa(mid) + "|" + addr.String()
}

func itoa(v int64) string  { return strconv.FormatInt(v, 10) }
func uitoa(v uint64) string { return strconv.FormatUint(v, 10) }
