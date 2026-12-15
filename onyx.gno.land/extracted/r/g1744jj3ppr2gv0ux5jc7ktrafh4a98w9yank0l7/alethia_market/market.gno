// Package alethia_market is a composable Binary Prediction Market realm
// powered by the Alethia Optimistic Oracle (gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia).
//
// It demonstrates how any Gno.land protocol can import Alethia for trustless,
// bond-backed outcome resolution without building its own oracle.
package alethia_market

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	palethia "gno.land/p/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/g1744jj3ppr2gv0ux5jc7ktrafh4a98w9yank0l7/alethia"
)

// Market represents a binary prediction market settled by a Alethia assertion.
type Market struct {
	ID          uint64
	Question    string
	OracleClaim string
	Creator     address
	CloseHeight int64
	YesPool     int64
	NoPool      int64
	AssertionID uint64
	Resolved    bool
	Outcome     bool
}

var (
	markets   *avl.Tree
	yesBets   *avl.Tree // key: "<marketID>:<addr>" -> int64
	noBets    *avl.Tree // key: "<marketID>:<addr>" -> int64
	claimed   *avl.Tree // key: "<marketID>:<addr>" -> bool
	marketSeq seqid.ID
)

func init(cur realm) {
	markets = avl.NewTree()
	yesBets = avl.NewTree()
	noBets = avl.NewTree()
	claimed = avl.NewTree()
}

// CreateMarket opens a new binary prediction market whose outcome will be resolved
// by a matching claim on the Alethia Optimistic Oracle.
func CreateMarket(cur realm, question string, oracleClaim string, closeBlocks int64) uint64 {
	if len(strings.TrimSpace(question)) == 0 {
		panic("alethia_market: question cannot be empty")
	}
	if err := palethia.ValidateClaim(oracleClaim); err != nil {
		panic(err)
	}
	if closeBlocks <= 0 {
		panic("alethia_market: closeBlocks must be positive")
	}

	id := uint64(marketSeq.Next())
	height := runtime.ChainHeight()

	m := Market{
		ID:          id,
		Question:    question,
		OracleClaim: oracleClaim,
		Creator:     cur.Previous().Address(),
		CloseHeight: height + closeBlocks,
	}

	markets.Set(marketKey(id), m)
	chain.Emit("MarketCreated", "id", strconv.FormatUint(id, 10), "claim", oracleClaim)
	return id
}

// BetYes stakes attached ugnot on the YES outcome before CloseHeight.
func BetYes(cur realm, marketID uint64) {
	placeBet(cur, marketID, true)
}

// BetNo stakes attached ugnot on the NO outcome before CloseHeight.
func BetNo(cur realm, marketID uint64) {
	placeBet(cur, marketID, false)
}

func placeBet(cur realm, marketID uint64, isYes bool) {
	m, ok := getMarketMutable(marketID)
	if !ok {
		panic("alethia_market: market not found")
	}
	if m.Resolved {
		panic("alethia_market: market already resolved")
	}
	if runtime.ChainHeight() >= m.CloseHeight {
		panic("alethia_market: betting closed")
	}

	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt <= 0 {
		panic("alethia_market: must attach positive ugnot")
	}

	bettor := cur.Previous().Address()
	key := betKey(marketID, bettor)

	if isYes {
		m.YesPool += amt
		prev := getInt64(yesBets, key)
		yesBets.Set(key, prev+amt)
	} else {
		m.NoPool += amt
		prev := getInt64(noBets, key)
		noBets.Set(key, prev+amt)
	}

	markets.Set(marketKey(marketID), m)
	side := "NO"
	if isYes {
		side = "YES"
	}
	chain.Emit("BetPlaced", "marketID", strconv.FormatUint(marketID, 10), "bettor", bettor.String(), "side", side, "amount", strconv.FormatInt(amt, 10))
}

// LinkAssertion binds a Alethia assertion ID to this market, verifying the claim matches.
func LinkAssertion(cur realm, marketID uint64, assertionID uint64) {
	m, ok := getMarketMutable(marketID)
	if !ok {
		panic("alethia_market: market not found")
	}
	if m.Resolved {
		panic("alethia_market: market already resolved")
	}
	if runtime.ChainHeight() < m.CloseHeight {
		panic("alethia_market: cannot link assertion before market closes")
	}

	a, exists := alethia.GetAssertion(assertionID)
	if !exists {
		panic("alethia_market: alethia assertion not found")
	}
	if a.Claim != m.OracleClaim {
		panic("alethia_market: assertion claim does not match market oracleClaim")
	}

	m.AssertionID = assertionID
	markets.Set(marketKey(marketID), m)
	chain.Emit("AssertionLinked", "marketID", strconv.FormatUint(marketID, 10), "assertionID", strconv.FormatUint(assertionID, 10))
}

// FinalizeMarket queries Alethia (alethia.GetTruth) and resolves the market once settled.
func FinalizeMarket(cur realm, marketID uint64) bool {
	m, ok := getMarketMutable(marketID)
	if !ok {
		panic("alethia_market: market not found")
	}
	if m.Resolved {
		return m.Outcome
	}
	if m.AssertionID == 0 {
		panic("alethia_market: no alethia assertion linked")
	}

	settled, outcome := alethia.GetTruth(m.AssertionID)
	if !settled {
		panic("alethia_market: linked assertion not yet settled")
	}

	m.Resolved = true
	m.Outcome = outcome
	markets.Set(marketKey(marketID), m)

	chain.Emit("MarketFinalized", "marketID", strconv.FormatUint(marketID, 10), "outcome", strconv.FormatBool(outcome))
	return outcome
}

// ClaimPayout transfers the caller's proportional share of the total pool after resolution.
func ClaimPayout(cur realm, marketID uint64) int64 {
	m, ok := getMarketMutable(marketID)
	if !ok {
		panic("alethia_market: market not found")
	}
	if !m.Resolved {
		panic("alethia_market: market not yet resolved")
	}

	caller := cur.Previous().Address()
	key := betKey(marketID, caller)
	if val := claimed.Get(key); val != nil && val.(bool) {
		panic("alethia_market: payout already claimed")
	}

	var userStake, winningPool int64
	if m.Outcome {
		userStake = getInt64(yesBets, key)
		winningPool = m.YesPool
	} else {
		userStake = getInt64(noBets, key)
		winningPool = m.NoPool
	}

	if userStake <= 0 || winningPool <= 0 {
		panic("alethia_market: no winning stake to claim")
	}

	totalPool := m.YesPool + m.NoPool
	payout := (userStake * totalPool) / winningPool
	claimed.Set(key, true)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", payout)))

	chain.Emit("PayoutClaimed", "marketID", strconv.FormatUint(marketID, 10), "user", caller.String(), "payout", strconv.FormatInt(payout, 10))
	return payout
}

// GetMarket returns a Market by ID.
func GetMarket(marketID uint64) (Market, bool) {
	return getMarketMutable(marketID)
}

func getMarketMutable(id uint64) (Market, bool) {
	val := markets.Get(marketKey(id))
	if val == nil {
		return Market{}, false
	}
	return val.(Market), true
}

func marketKey(id uint64) string {
	return seqid.ID(id).String()
}

func betKey(marketID uint64, addr address) string {
	return strconv.FormatUint(marketID, 10) + ":" + addr.String()
}

func getInt64(tree *avl.Tree, key string) int64 {
	val := tree.Get(key)
	if val == nil {
		return 0
	}
	return val.(int64)
}
