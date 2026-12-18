// Package arena implements seasonal Liquidity Arena competitions (#5):
// - Anti-wash-trade O(1) per-trader net quote tracking (QualHolders >= 20)
// - Deterministic ranking via p/astrofun/arenascore
// - Strict conservation: sum(LP Boost Awards) + Rollover == BoostPool
// - Boost awards are strictly reserved for locked DEX LP consumption by r/astrofun/pad.
package arena

import (
	"chain"
	"chain/runtime"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/arenascore"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
)

type Season struct {
	ID              int64
	QuoteKey        string
	StartHeight     int64
	EndHeight       int64
	QualMinNetQuote int64
	BoostPool       int64
	Finalized       bool
	Params          arenascore.Params
	Entries         avl.Tree // launchID -> *arenascore.Entry
	TraderNet       avl.Tree // launchID + "|" + traderAddr -> int64
	TraderQual      avl.Tree // launchID + "|" + traderAddr -> bool
}

var (
	inited           bool
	seasons          avl.Tree // seasonKey -> *Season
	reservedLPBoost  avl.Tree // launchID -> int64
	pendingRollover  avl.Tree // quoteKey -> int64
	seasonSeq        int64
	activeSeasonID   int64
)

func Init(cur realm) {
	if inited {
		panic("arena: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("arena: admin EOA only")
	}
	seasons = avl.Tree{}
	reservedLPBoost = avl.Tree{}
	pendingRollover = avl.Tree{}
	seasonSeq = 0
	activeSeasonID = 0
	inited = true
	chain.Emit("ArenaInit", "admin", cur.Previous().Address().String())
}

func requireInit() {
	if !inited {
		panic("arena: call Init first")
	}
}

func requireAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("arena: not admin")
	}
}

func expectedPadPkg() string {
	if registry.Inited() {
		if p := registry.GetModule("pad"); p != "" {
			return p
		}
	}
	return "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad"
}

func requirePadOrAdmin(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return
	}
	if !cur.Previous().IsUserCall() && cur.Previous().PkgPath() == expectedPadPkg() {
		return
	}
	panic("arena: unauthorized caller")
}

func requirePad(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() || cur.Previous().PkgPath() != expectedPadPkg() {
		panic("arena: pad realm only")
	}
}

func seasonKey(id int64) string {
	return strconv.FormatInt(id, 10)
}

func getSeason(id int64) *Season {
	v, ok := seasons.Get(seasonKey(id))
	if !ok {
		panic("arena: unknown season")
	}
	return v.(*Season)
}

// CreateSeason opens a new Liquidity Arena competition, carrying forward any rollover for QuoteKey.
func CreateSeason(cur realm, quoteKey string, startHeight, endHeight, qualMinNetQuote int64) int64 {
	requireAdmin(cur)
	quoteKey = strings.TrimSpace(quoteKey)
	if quoteKey == "" {
		panic("arena: empty quoteKey")
	}
	if endHeight <= startHeight {
		panic("arena: endHeight must exceed startHeight")
	}
	if qualMinNetQuote <= 0 {
		panic("arena: qualMinNetQuote must be positive")
	}

	seasonSeq++
	id := seasonSeq
	var carry int64
	if rv, ok := pendingRollover.Get(quoteKey); ok {
		carry, _ = rv.(int64)
		pendingRollover.Set(quoteKey, int64(0))
	}

	s := &Season{
		ID:              id,
		QuoteKey:        quoteKey,
		StartHeight:     startHeight,
		EndHeight:       endHeight,
		QualMinNetQuote: qualMinNetQuote,
		BoostPool:       carry,
		Params:          arenascore.DefaultParams(),
		Entries:         avl.Tree{},
		TraderNet:       avl.Tree{},
		TraderQual:      avl.Tree{},
	}
	seasons.Set(seasonKey(id), s)
	activeSeasonID = id
	chain.Emit("SeasonCreated", "seasonID", strconv.FormatInt(id, 10), "quoteKey", quoteKey, "rolloverCarry", strconv.FormatInt(carry, 10))
	return id
}

// FundBoostPool adds quote funding (e.g. 30% Creation Fee or 15% Curve Base Fee) into a season's pool.
func FundBoostPool(cur realm, seasonID, amount int64) {
	requirePadOrAdmin(cur)
	if amount < 0 {
		panic("arena: negative fund amount")
	}
	if amount == 0 {
		return
	}
	s := getSeason(seasonID)
	if s.Finalized {
		panic("arena: season already finalized")
	}
	next, ok := overflow.Add64(s.BoostPool, amount)
	if !ok {
		panic("arena: boost pool overflow")
	}
	s.BoostPool = next
	chain.Emit("ArenaFunded", "seasonID", strconv.FormatInt(seasonID, 10), "amount", strconv.FormatInt(amount, 10))
}

// EnrollLaunch registers a new token launch in the Arena season.
func EnrollLaunch(cur realm, seasonID int64, launchID string) {
	requirePadOrAdmin(cur)
	if registry.IsPaused("arena_enroll") {
		panic("arena: enrollment paused")
	}
	launchID = strings.TrimSpace(launchID)
	if launchID == "" {
		panic("arena: empty launchID")
	}
	s := getSeason(seasonID)
	if s.Finalized {
		panic("arena: season finalized")
	}
	if s.Entries.Has(launchID) {
		panic("arena: launch already enrolled")
	}
	s.Entries.Set(launchID, &arenascore.Entry{LaunchID: launchID})
	chain.Emit("ArenaEnrolled", "seasonID", strconv.FormatInt(seasonID, 10), "launchID", launchID)
}

// RecordTrade updates O(1) per-trader qualification & raised/locked/fee metrics for an enrolled launch.
func RecordTrade(
	cur realm,
	seasonID int64,
	launchID string,
	trader address,
	isBuy bool,
	netQuoteDelta, tokensDelta, lockedDelta, feeQuote int64,
) {
	requirePad(cur)
	if !trader.IsValid() || netQuoteDelta < 0 || tokensDelta < 0 || lockedDelta < 0 || feeQuote < 0 {
		panic("arena: invalid trade metrics")
	}
	s := getSeason(seasonID)
	if s.Finalized {
		return
	}
	ev, ok := s.Entries.Get(launchID)
	if !ok {
		return
	}
	e := ev.(*arenascore.Entry)

	tKey := launchID + "|" + trader.String()
	var prevNet int64
	if nv, ok := s.TraderNet.Get(tKey); ok {
		prevNet, _ = nv.(int64)
	}
	var wasQual bool
	if qv, ok := s.TraderQual.Get(tKey); ok {
		wasQual, _ = qv.(bool)
	}

	var nextNet int64
	if isBuy {
		e.RaisedQuote += netQuoteDelta
		e.TokensSold += tokensDelta
		e.TokensLocked += lockedDelta
		nextNet = prevNet + netQuoteDelta
	} else {
		if netQuoteDelta >= e.RaisedQuote {
			e.RaisedQuote = 0
		} else {
			e.RaisedQuote -= netQuoteDelta
		}
		if netQuoteDelta >= prevNet {
			nextNet = 0
		} else {
			nextNet = prevNet - netQuoteDelta
		}
	}
	e.RealFeesQuote += feeQuote
	s.TraderNet.Set(tKey, nextNet)

	nowQual := nextNet >= s.QualMinNetQuote
	if !wasQual && nowQual {
		e.QualHolders++
		s.TraderQual.Set(tKey, true)
	} else if wasQual && !nowQual {
		if e.QualHolders > 0 {
			e.QualHolders--
		}
		s.TraderQual.Set(tKey, false)
	}
}

// FinalizeSeason deterministically ranks qualified launches, locks top-3 LP boosts, and saves rollover.
func FinalizeSeason(cur realm, seasonID int64) ([]arenascore.BoostAward, int64) {
	_ = cur
	requireInit()
	s := getSeason(seasonID)
	if s.Finalized {
		panic("arena: already finalized")
	}
	if runtime.ChainHeight() < s.EndHeight {
		panic("arena: season has not ended")
	}

	entries := make([]arenascore.Entry, 0, s.Entries.Size())
	s.Entries.Iterate("", "", func(_ string, value any) bool {
		e := value.(*arenascore.Entry)
		entries = append(entries, *e)
		return false
	})

	awards, rollover := arenascore.RankAndAllocateBoost(entries, s.BoostPool, s.Params)
	var sumAwards int64
	for _, a := range awards {
		sumAwards += a.BoostQuote
		if a.BoostQuote > 0 {
			var curRes int64
			if rv, ok := reservedLPBoost.Get(a.LaunchID); ok {
				curRes, _ = rv.(int64)
			}
			reservedLPBoost.Set(a.LaunchID, curRes+a.BoostQuote)
		}
	}
	if sumAwards+rollover != s.BoostPool {
		panic("arena: boost conservation violated")
	}

	s.Finalized = true
	var prevCarry int64
	if cv, ok := pendingRollover.Get(s.QuoteKey); ok {
		prevCarry, _ = cv.(int64)
	}
	pendingRollover.Set(s.QuoteKey, prevCarry+rollover)

	if activeSeasonID == seasonID {
		activeSeasonID = 0
	}
	chain.Emit("SeasonFinalized", "seasonID", strconv.FormatInt(seasonID, 10), "winners", strconv.Itoa(len(awards)), "rollover", strconv.FormatInt(rollover, 10))
	return awards, rollover
}

// ConsumeLPBoost releases reserved Arena LP boost strictly to r/astrofun/pad for DEX LP lock injection.
func ConsumeLPBoost(cur realm, launchID string) int64 {
	requirePad(cur)
	v, ok := reservedLPBoost.Get(launchID)
	if !ok {
		return 0
	}
	amt, _ := v.(int64)
	if amt <= 0 {
		return 0
	}
	reservedLPBoost.Set(launchID, int64(0))
	chain.Emit("LPBoostConsumed", "launchID", launchID, "amount", strconv.FormatInt(amt, 10))
	return amt
}

func Inited() bool {
	return inited
}

func ActiveSeasonID() int64 {
	if !inited {
		return 0
	}
	if activeSeasonID <= 0 {
		return 0
	}
	s := getSeason(activeSeasonID)
	if s.Finalized {
		return 0
	}
	return activeSeasonID
}

func SeasonBoostPool(seasonID int64) int64 {
	requireInit()
	return getSeason(seasonID).BoostPool
}

func ReservedBoost(launchID string) int64 {
	if !inited {
		return 0
	}
	v, ok := reservedLPBoost.Get(launchID)
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Liquidity Arena\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Liquidity Arena\n\n"
	out += "- Seasons: `" + strconv.Itoa(seasons.Size()) + "`\n"
	out += "- Active Season ID: `" + strconv.FormatInt(ActiveSeasonID(), 10) + "`\n\n"
	_ = ammmath.MulDiv(1, 1, 1)
	seasons.Iterate("", "", func(key string, value any) bool {
		s := value.(*Season)
		out += "- **Season #" + key + "** (" + s.QuoteKey + "): pool=`" + strconv.FormatInt(s.BoostPool, 10) +
			"` entries=`" + strconv.Itoa(s.Entries.Size()) + "` finalized=`" + strconv.FormatBool(s.Finalized) + "`\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	seasons = avl.Tree{}
	reservedLPBoost = avl.Tree{}
	pendingRollover = avl.Tree{}
	seasonSeq = 0
	activeSeasonID = 0
}
