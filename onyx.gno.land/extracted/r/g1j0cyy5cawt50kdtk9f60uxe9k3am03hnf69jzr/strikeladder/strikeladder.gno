// Package strikeladder is a strike-market venue on Gno.land.
//
// Every few hours a keeper rolls a LADDER of binary markets on an asset:
// "Will SOL be at or above $X at expiry?" for a ladder of strikes around
// spot. Each rung is a fixed-product (x*y=k) outcome-share pool that is
// SEEDED AT DIGITAL-OPTION FAIR VALUE, computed on chain from spot, strike,
// volatility and time left, so traders start from a sensible price instead of
// a blank 50/50 and mispricings are small and arbitrageable.
//
// Money is play money (LADDER credits, 4 decimals) with a rate-limited
// faucet: this is a testnet product built to be tried in a browser through
// gnoweb. Nothing in this realm holds real value.
package strikeladder

import (
	"chain"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Market status.
const (
	StatusOpen     = 0
	StatusResolved = 1
	StatusVoid     = 2
)

const (
	faucetAmount   = 1_000 * Unit
	faucetCooldown = int64(3600)
	voidAfter      = int64(24 * 3600) // keeper may void a market this long after expiry
	maxRungs       = 6
)

// Market is one binary strike market.
type Market struct {
	ID          int
	Asset       string
	StrikeCents int64 // strike in USD cents
	ExpiryUnix  int64
	Yes, No     int64 // pool reserves, in share units
	Seed        int64 // collateral the house locked, in units
	SeedPBps    int64 // YES probability the pool was seeded at
	Creator     address
	Status      int
	FinalCents  int64
	YesWon      bool
	Volume      int64 // collateral traded, in units
	Trades      int
	CreatedAt   int64
}

// Position is a trader's shares in one market.
type Position struct {
	Yes, No int64
	Cost    int64 // net collateral the holder put in (buys minus sell proceeds), units; refunded on a void
}

var (
	admin    address
	rpath    string
	keepers  = avl.NewTree() // address -> bool
	balances = avl.NewTree() // address -> int64 credits (units)
	nextDrip = avl.NewTree() // address -> int64 unix
	markets  = avl.NewTree() // padded id -> *Market
	nextID   = 1
	pos      = avl.NewTree() // "padded id:address" -> *Position
	byUser   = avl.NewTree() // address -> []int market ids
	traders  = avl.NewTree() // address -> true (anyone who ever held credits)
	houseTotal int64         // total play-money subsidy minted for seeding, units
)

func init(cur realm) {
	admin = cur.Previous().Address()
	rpath = cur.PkgPath()
	keepers.Set(string(admin), true)
}

// ---------- helpers ----------

func now() int64 { return time.Now().Unix() }

func caller(cur realm) address { return cur.Previous().Address() }

// padN renders n as a zero-padded decimal of the given width (ufmt has no %0Nd).
func padN(n int64, width int) string {
	str := ufmt.Sprintf("%d", n)
	for len(str) < width {
		str = "0" + str
	}
	return str
}

func pad(id int) string { return padN(int64(id), 8) }

func assertKeeper(who address) {
	if !keepers.Has(string(who)) {
		panic("strikeladder: caller is not a keeper")
	}
}

func getMarket(id int) *Market {
	v := markets.Get(pad(id))
	if v == nil {
		panic(ufmt.Sprintf("strikeladder: no market %d", id))
	}
	return v.(*Market)
}

func balanceOf(a address) int64 {
	v := balances.Get(string(a))
	if v == nil {
		return 0
	}
	return v.(int64)
}

func setBalance(a address, v int64) {
	balances.Set(string(a), v)
	traders.Set(string(a), true)
}

func getPos(id int, a address) *Position {
	v := pos.Get(pad(id) + ":" + string(a))
	if v == nil {
		return &Position{}
	}
	return v.(*Position)
}

func putPos(id int, a address, p *Position) {
	k := pad(id) + ":" + string(a)
	if pos.Get(k) == nil {
		var ids []int
		if v := byUser.Get(string(a)); v != nil {
			ids = v.([]int)
		}
		byUser.Set(string(a), append(ids, id))
	}
	pos.Set(k, p)
}

// ---------- keeper / admin ----------

// AddKeeper lets the admin authorise another address to create and resolve markets.
func AddKeeper(cur realm, who address) {
	if caller(cur) != admin {
		panic("strikeladder: only the admin can add keepers")
	}
	keepers.Set(string(who), true)
	chain.Emit("KeeperAdded", "who", string(who))
}

// RemoveKeeper revokes a keeper. The admin cannot be removed.
func RemoveKeeper(cur realm, who address) {
	if caller(cur) != admin {
		panic("strikeladder: only the admin can remove keepers")
	}
	if who == admin {
		panic("strikeladder: the admin stays a keeper")
	}
	keepers.Remove(string(who))
	chain.Emit("KeeperRemoved", "who", string(who))
}

func createMarket(creator address, asset string, strikeCents, expiry, pBps, liq int64) *Market {
	asset = strings.ToUpper(strings.TrimSpace(asset))
	if asset == "" || len(asset) > 12 {
		panic("strikeladder: asset must be 1-12 characters")
	}
	if strikeCents <= 0 {
		panic("strikeladder: strike must be positive")
	}
	if expiry <= now() {
		panic("strikeladder: expiry must be in the future")
	}
	if liq < 10*Unit || liq > 5_000*Unit {
		panic("strikeladder: liquidity must be 10..5000 credits")
	}
	yes, no := SeedReserves(liq, pBps)
	m := &Market{
		ID: nextID, Asset: asset, StrikeCents: strikeCents, ExpiryUnix: expiry,
		Yes: yes, No: no, Seed: liq, SeedPBps: pBps, Creator: creator,
		CreatedAt: now(),
	}
	nextID++
	markets.Set(pad(m.ID), m)
	houseTotal += liq
	// The creator keeps the leftover shares of the side the pool did not need,
	// so total shares of each side equal the collateral locked.
	p := getPos(m.ID, creator)
	p.Yes += liq - yes
	p.No += liq - no
	putPos(m.ID, creator, p)
	chain.Emit("MarketCreated", "id", ufmt.Sprintf("%d", m.ID), "asset", asset,
		"strikeCents", ufmt.Sprintf("%d", strikeCents), "pBps", ufmt.Sprintf("%d", pBps))
	return m
}

// CreateMarket opens one market at an explicit seed probability (bps).
func CreateMarket(cur realm, asset string, strikeCents, expiryUnix, probBps, liqCredits int64) int {
	who := caller(cur)
	assertKeeper(who)
	return createMarket(who, asset, strikeCents, expiryUnix, probBps, liqCredits*Unit).ID
}

// CreateLadder opens 2*rungs+1 markets around spot, each seeded at the
// on-chain digital-option fair value. stepBps is the strike spacing
// (e.g. 100 = 1 %). Returns the first market id.
func CreateLadder(cur realm, asset string, spotCents, volBps, expiryUnix int64, rungs int, stepBps, liqCredits int64) int {
	who := caller(cur)
	assertKeeper(who)
	if rungs < 1 || rungs > maxRungs {
		panic("strikeladder: rungs must be 1..6")
	}
	if stepBps < 10 || stepBps > 2000 {
		panic("strikeladder: step must be 10..2000 bps")
	}
	left := expiryUnix - now()
	first := nextID
	for i := -rungs; i <= rungs; i++ {
		strike := spotCents + spotCents*int64(i)*stepBps/10000
		p := FairProbBps(spotCents, strike, volBps, left)
		createMarket(who, asset, strike, expiryUnix, p, liqCredits*Unit)
	}
	return first
}

// Resolve settles a market from the keeper's final price print (USD cents).
// YES wins if final >= strike. Only after expiry, only once.
func Resolve(cur realm, id int, finalCents int64) {
	assertKeeper(caller(cur))
	m := getMarket(id)
	if m.Status != StatusOpen {
		panic("strikeladder: market already settled")
	}
	if now() < m.ExpiryUnix {
		panic("strikeladder: market has not expired")
	}
	if finalCents <= 0 {
		panic("strikeladder: final price must be positive")
	}
	m.Status = StatusResolved
	m.FinalCents = finalCents
	m.YesWon = finalCents >= m.StrikeCents
	chain.Emit("MarketResolved", "id", ufmt.Sprintf("%d", id),
		"finalCents", ufmt.Sprintf("%d", finalCents), "yesWon", ufmt.Sprintf("%t", m.YesWon))
}

// Void cancels a market the keeper failed to resolve within 24 h of expiry.
// Holders then get their net cost back (buys minus sell proceeds, never below
// zero), so nobody is hurt by a missing keeper. The house seed is not refunded.
// This stays solvent: the pool lost at most the seed to profitable sellers.
func Void(cur realm, id int) {
	assertKeeper(caller(cur))
	m := getMarket(id)
	if m.Status != StatusOpen {
		panic("strikeladder: market already settled")
	}
	if now() < m.ExpiryUnix+voidAfter {
		panic("strikeladder: too early to void")
	}
	m.Status = StatusVoid
	chain.Emit("MarketVoided", "id", ufmt.Sprintf("%d", id))
}

// ---------- traders ----------

// Faucet gives 1,000 play credits, once per hour per address.
func Faucet(cur realm) {
	who := caller(cur)
	t := now()
	if v := nextDrip.Get(string(who)); v != nil && t < v.(int64) {
		panic(ufmt.Sprintf("strikeladder: faucet cooling down, retry in %d s", v.(int64)-t))
	}
	nextDrip.Set(string(who), t+faucetCooldown)
	setBalance(who, balanceOf(who)+faucetAmount)
	chain.Emit("Faucet", "who", string(who))
}

func trade(cur realm, id int, credits int64, yes bool, minShares int64) int64 {
	who := caller(cur)
	m := getMarket(id)
	if m.Status != StatusOpen || now() >= m.ExpiryUnix {
		panic("strikeladder: market is not open for trading")
	}
	if credits < 1 || credits > 500 {
		panic("strikeladder: trade size must be 1..500 credits")
	}
	amount := credits * Unit
	bal := balanceOf(who)
	if bal < amount {
		panic(ufmt.Sprintf("strikeladder: need %d credits, have %s", credits, fmtUnits(bal)))
	}
	shares, ny, nn := QuoteBuy(m.Yes, m.No, amount, yes)
	if shares < minShares {
		panic("strikeladder: slippage, got fewer shares than minShares")
	}
	setBalance(who, bal-amount)
	m.Yes, m.No = ny, nn
	m.Volume += amount
	m.Trades++
	p := getPos(id, who)
	if yes {
		p.Yes += shares
	} else {
		p.No += shares
	}
	p.Cost += amount
	putPos(id, who, p)
	side := "no"
	if yes {
		side = "yes"
	}
	chain.Emit("Trade", "id", ufmt.Sprintf("%d", id), "who", string(who), "side", side, "dir", "buy",
		"units", ufmt.Sprintf("%d", amount), "shares", ufmt.Sprintf("%d", shares))
	return shares
}

// BuyYes spends `credits` whole credits on YES shares. minShares (units) is a slippage guard; pass 0 to skip.
func BuyYes(cur realm, id int, credits, minShares int64) int64 {
	return trade(cur, id, credits, true, minShares)
}

// BuyNo spends `credits` whole credits on NO shares.
func BuyNo(cur realm, id int, credits, minShares int64) int64 {
	return trade(cur, id, credits, false, minShares)
}

func sell(cur realm, id int, shares int64, yes bool, minPayout int64) int64 {
	who := caller(cur)
	m := getMarket(id)
	if m.Status != StatusOpen || now() >= m.ExpiryUnix {
		panic("strikeladder: market is not open for trading")
	}
	p := getPos(id, who)
	have := p.No
	if yes {
		have = p.Yes
	}
	if shares <= 0 || shares > have {
		panic(ufmt.Sprintf("strikeladder: you hold %s shares of that side", fmtUnits(have)))
	}
	payout, ny, nn := QuoteSell(m.Yes, m.No, shares, yes)
	if payout < minPayout {
		panic("strikeladder: slippage, payout below minPayout")
	}
	m.Yes, m.No = ny, nn
	m.Volume += payout
	m.Trades++
	if yes {
		p.Yes -= shares
	} else {
		p.No -= shares
	}
	p.Cost -= payout
	putPos(id, who, p)
	setBalance(who, balanceOf(who)+payout)
	side := "no"
	if yes {
		side = "yes"
	}
	chain.Emit("Trade", "id", ufmt.Sprintf("%d", id), "who", string(who), "side", side, "dir", "sell",
		"units", ufmt.Sprintf("%d", payout), "shares", ufmt.Sprintf("%d", shares))
	return payout
}

// SellYes sells `shares` (units) of YES back to the pool for credits.
func SellYes(cur realm, id int, shares, minPayout int64) int64 {
	return sell(cur, id, shares, true, minPayout)
}

// SellNo sells `shares` (units) of NO back to the pool for credits.
func SellNo(cur realm, id int, shares, minPayout int64) int64 {
	return sell(cur, id, shares, false, minPayout)
}

// Redeem pays out a settled market: winning shares at 1 credit each, or the
// net cost back if the market was voided. Returns units paid.
func Redeem(cur realm, id int) int64 {
	who := caller(cur)
	m := getMarket(id)
	if m.Status == StatusOpen {
		panic("strikeladder: market not settled yet")
	}
	p := getPos(id, who)
	var pay int64
	switch m.Status {
	case StatusResolved:
		if m.YesWon {
			pay = p.Yes
		} else {
			pay = p.No
		}
	case StatusVoid:
		if p.Cost > 0 {
			pay = p.Cost
		}
	}
	p.Yes, p.No, p.Cost = 0, 0, 0
	putPos(id, who, p)
	if pay > 0 {
		setBalance(who, balanceOf(who)+pay)
	}
	chain.Emit("Redeem", "id", ufmt.Sprintf("%d", id), "who", string(who), "units", ufmt.Sprintf("%d", pay))
	return pay
}

// ---------- read-only API (also used by the tests and by any front end) ----------

// Balance returns an address's credits in units (10_000 = 1 credit).
func Balance(a address) int64 { return balanceOf(a) }

// MarketCount returns how many markets exist.
func MarketCount() int { return nextID - 1 }

// PriceYes returns the pool's YES price in bps.
func PriceYes(id int) int64 {
	m := getMarket(id)
	return PriceYesBps(m.Yes, m.No)
}

// PositionOf returns (yes, no) share units held by a in market id.
func PositionOf(id int, a address) (int64, int64) {
	p := getPos(id, a)
	return p.Yes, p.No
}

// Info returns a market snapshot: asset, strike cents, expiry, yes bps, status, volume units, trades.
func Info(id int) (string, int64, int64, int64, int, int64, int) {
	m := getMarket(id)
	return m.Asset, m.StrikeCents, m.ExpiryUnix, PriceYesBps(m.Yes, m.No), m.Status, m.Volume, m.Trades
}

// IsKeeper reports whether a may create and resolve markets.
func IsKeeper(a address) bool { return keepers.Has(string(a)) }

// NetWorth is balance plus the mark-to-market value of every open or
// unredeemed position of a.
func NetWorth(a address) int64 {
	total := balanceOf(a)
	v := byUser.Get(string(a))
	if v == nil {
		return total
	}
	for _, id := range v.([]int) {
		m := getMarket(id)
		p := getPos(id, a)
		switch m.Status {
		case StatusOpen:
			py := PriceYesBps(m.Yes, m.No)
			total += p.Yes*py/10000 + p.No*(10000-py)/10000
		case StatusResolved:
			if m.YesWon {
				total += p.Yes
			} else {
				total += p.No
			}
		case StatusVoid:
			if p.Cost > 0 {
				total += p.Cost
			}
		}
	}
	return total
}
