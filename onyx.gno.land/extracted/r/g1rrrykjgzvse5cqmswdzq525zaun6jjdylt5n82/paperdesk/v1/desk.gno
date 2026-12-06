// Package paperdesk is a paper-trading league that lives on gno.land.
//
// Players join with a handle, receive 100,000 paper USD, and open long or
// short positions on listed symbols at the latest posted price. Every trade
// carries a public note, so the realm doubles as a transparent strategy
// journal. The leaderboard, per-player pages and price charts are rendered
// by Render (open the realm in gnoweb).
//
// Trust model: prices are pushed by feeders that the admin whitelists. The
// realm never moves real money, and trades use integer fixed-point maths.
package paperdesk

import (
	"chain"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

var (
	admin    address
	paused   bool
	maxStale = DefaultMaxStale // a price older than this (seconds) cannot be traded against

	feeders avl.Tree // address string -> bool
	series  avl.Tree // symbol -> *Series
	players avl.Tree // address string -> *Account
	handles avl.Tree // handle -> address string

	nextPosID = 1
	feed      []Event // newest last, at most MaxFeed entries
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// ---------------------------------------------------------------- admin

func assertAdmin(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	caller := cur.Previous().Address()
	if caller != admin {
		panic("admin only")
	}
	return caller
}

// ListSymbol lists a new tradable symbol (A-Z, 0-9, up to 12 chars).
func ListSymbol(cur realm, symbol string) {
	assertAdmin(cur)
	mustSymbol(symbol)
	if series.Has(symbol) {
		panic("symbol already listed")
	}
	series.Set(symbol, &Series{Symbol: symbol})
	chain.Emit("SymbolListed", "symbol", symbol)
}

func AddFeeder(cur realm, who address) {
	assertAdmin(cur)
	if !who.IsValid() {
		panic("invalid address")
	}
	feeders.Set(who.String(), true)
	chain.Emit("FeederAdded", "feeder", who.String())
}

func RemoveFeeder(cur realm, who address) {
	assertAdmin(cur)
	feeders.Remove(who.String())
	chain.Emit("FeederRemoved", "feeder", who.String())
}

// SetPaused stops (or resumes) Join, Open and Close.
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
}

func SetMaxStaleSeconds(cur realm, secs int64) {
	assertAdmin(cur)
	if secs < 60 || secs > 30*24*3600 {
		panic("maxStale must be between 60 seconds and 30 days")
	}
	maxStale = secs
}

func TransferAdmin(cur realm, next address) {
	assertAdmin(cur)
	if !next.IsValid() {
		panic("invalid admin")
	}
	admin = next
	chain.Emit("AdminTransferred", "admin", next.String())
}

func Admin() address { return admin }

// ---------------------------------------------------------------- feeders

// PostPrice records a price (micro-USD) for a listed symbol. Only
// whitelisted feeders (or the admin) may call it. The timestamp is the
// chain time of the transaction.
func PostPrice(cur realm, symbol string, priceMicro int64, source string) {
	postPrice(feederCaller(cur), symbol, priceMicro, source)
}

// PostPrices records several prices in one transaction. batch is a
// comma-separated list of SYMBOL:priceMicroUSD pairs, for example
// "BTC:43688000000,ETH:1339360000". It is atomic: if one entry is invalid
// the whole call aborts and nothing is recorded.
func PostPrices(cur realm, batch, source string) {
	caller := feederCaller(cur)
	pairs := strings.Split(batch, ",")
	if len(pairs) == 0 || len(pairs) > 20 {
		panic("batch must hold 1-20 SYMBOL:price pairs")
	}
	for _, pair := range pairs {
		sym, px, ok := parsePair(pair)
		if !ok {
			panic("bad pair: " + pair)
		}
		postPrice(caller, sym, px, source)
	}
}

// parsePair splits "SYMBOL:digits" and parses the price.
func parsePair(pair string) (string, int64, bool) {
	i := strings.Index(pair, ":")
	if i < 1 || i == len(pair)-1 {
		return "", 0, false
	}
	var px int64
	for _, c := range pair[i+1:] {
		if c < '0' || c > '9' || px > MaxPrice {
			return "", 0, false
		}
		px = px*10 + int64(c-'0')
	}
	return pair[:i], px, true
}

func feederCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	caller := cur.Previous().Address()
	if caller != admin && !feeders.Has(caller.String()) {
		panic("not a feeder")
	}
	return caller
}

func postPrice(caller address, symbol string, priceMicro int64, source string) {
	s := mustSeries(symbol)
	if priceMicro <= 0 || priceMicro > MaxPrice {
		panic("price out of range")
	}
	if len(source) > 64 {
		panic("source too long")
	}
	now := time.Now().Unix()
	if last, ok := s.last(); ok && now-last.Time <= JumpWindow {
		if absPPM(priceMicro, last.Price) > MaxJumpPPM {
			panic("price moved more than 50% in one update")
		}
	}
	s.add(Point{Time: now, Price: priceMicro, Source: source, Feeder: caller})
	chain.Emit("PricePosted", "symbol", symbol, "price", itoa(priceMicro), "time", itoa(now))
}

// ---------------------------------------------------------------- players

// Join opens a paper account. Handles are 3-16 chars of a-z, 0-9 or _.
func Join(cur realm, handle string) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	mustNotBePaused()
	caller := cur.Previous().Address()
	mustHandle(handle)
	key := caller.String()
	if players.Has(key) {
		panic("already joined")
	}
	if handles.Has(handle) {
		panic("handle taken")
	}
	acc := &Account{Addr: caller, Handle: handle, Cash: StartCash, Joined: time.Now().Unix()}
	players.Set(key, acc)
	handles.Set(handle, key)
	logEvent(handle + " joined the desk")
	chain.Emit("Joined", "player", key, "handle", handle)
}

// Open opens a position of notionalUSD whole dollars on symbol. side is
// "long" or "short". The notional is taken from cash as collateral (no
// leverage) plus a 0.05% fee. note (<=140 chars) is shown publicly.
// It returns the position id.
func Open(cur realm, symbol, side string, notionalUSD int64, note string) int {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	mustNotBePaused()
	acc := mustAccount(cur.Previous().Address())
	s := mustSeries(symbol)
	var sd int
	switch strings.ToLower(side) {
	case "long":
		sd = Long
	case "short":
		sd = Short
	default:
		panic(`side must be "long" or "short"`)
	}
	if notionalUSD < 1 || notionalUSD*Micro > MaxNotional {
		panic("notional must be between 1 and 1,000,000 USD")
	}
	if len(note) > 140 {
		panic("note too long (max 140 chars)")
	}
	if len(acc.Open) >= MaxPositions {
		panic("too many open positions")
	}
	px := freshPrice(s)
	notional := notionalUSD * Micro
	cost := notional + fee(notional)
	if cost > acc.Cash {
		panic("insufficient cash")
	}
	acc.Cash -= cost
	acc.Realized -= fee(notional)
	id := nextPosID
	nextPosID++
	acc.Open = append(acc.Open, &Position{
		ID: id, Symbol: symbol, Side: sd, Notional: notional,
		Entry: px, OpenedAt: time.Now().Unix(), Note: note,
	})
	logEvent(acc.Handle + " opened " + strings.ToLower(side) + " " + symbol + " " + fmtUSD(notional) + " @ " + fmtPrice(px))
	chain.Emit("Opened", "player", acc.Handle, "id", itoa(int64(id)), "symbol", symbol, "side", strings.ToLower(side))
	return id
}

// Close closes position id at the latest price and returns the profit or
// loss in micro-USD (before the closing fee).
func Close(cur realm, id int) int64 {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	mustNotBePaused()
	acc := mustAccount(cur.Previous().Address())
	idx := -1
	for i, p := range acc.Open {
		if p.ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("no such open position")
	}
	pos := acc.Open[idx]
	px := freshPrice(mustSeries(pos.Symbol))
	p := pnl(pos.Side, pos.Notional, pos.Entry, px)
	f := fee(pos.Notional)
	acc.Cash += pos.Notional + p - f
	acc.Realized += p - f
	acc.Trades++
	if p-f > 0 {
		acc.Wins++
	}
	acc.Open = append(acc.Open[:idx], acc.Open[idx+1:]...)
	acc.Closed = append(acc.Closed, &Trade{
		ID: pos.ID, Symbol: pos.Symbol, Side: pos.Side, Notional: pos.Notional,
		Entry: pos.Entry, Exit: px, OpenedAt: pos.OpenedAt, ClosedAt: time.Now().Unix(),
		Pnl: p, Note: pos.Note,
	})
	if len(acc.Closed) > MaxClosed {
		acc.Closed = acc.Closed[len(acc.Closed)-MaxClosed:]
	}
	logEvent(acc.Handle + " closed " + sideName(pos.Side) + " " + pos.Symbol + " @ " + fmtPrice(px) + " for " + fmtUSD(p) + " P&L")
	chain.Emit("Closed", "player", acc.Handle, "id", itoa(int64(id)), "pnl", itoa(p))
	return p
}

// ---------------------------------------------------------------- reads

// LatestPrice returns the latest price (micro-USD) and its unix time for a
// listed symbol, or (0, 0) if none has been posted.
func LatestPrice(symbol string) (int64, int64) {
	v, ok := tget(&series, symbol)
	if !ok {
		return 0, 0
	}
	p, ok := v.(*Series).last()
	if !ok {
		return 0, 0
	}
	return p.Price, p.Time
}

// Equity returns cash plus the marked value of all open positions in
// micro-USD for a player address, or 0 if the address has not joined.
func Equity(addr address) int64 {
	v, ok := tget(&players, addr.String())
	if !ok {
		return 0
	}
	return equity(v.(*Account))
}

func equity(a *Account) int64 {
	total := a.Cash
	for _, p := range a.Open {
		mark := p.Entry
		if v, ok := tget(&series, p.Symbol); ok {
			if last, ok := v.(*Series).last(); ok {
				mark = last.Price
			}
		}
		total += p.Notional + pnl(p.Side, p.Notional, p.Entry, mark)
	}
	return total
}

// ---------------------------------------------------------------- helpers

// tget wraps avl.Tree.Get (which returns nil when the key is absent).
func tget(t *avl.Tree, key string) (any, bool) {
	v := t.Get(key)
	return v, v != nil
}

// logEvent appends a line to the public activity feed.
func logEvent(text string) {
	feed = append(feed, Event{Time: time.Now().Unix(), Text: text})
	if len(feed) > MaxFeed {
		feed = feed[len(feed)-MaxFeed:]
	}
}

func freshPrice(s *Series) int64 {
	last, ok := s.last()
	if !ok {
		panic("no price posted yet for " + s.Symbol)
	}
	if time.Now().Unix()-last.Time > maxStale {
		panic("price for " + s.Symbol + " is stale")
	}
	return last.Price
}

func mustNotBePaused() {
	if paused {
		panic("desk is paused")
	}
}

func mustSeries(symbol string) *Series {
	v, ok := tget(&series, symbol)
	if !ok {
		panic("symbol not listed: " + symbol)
	}
	return v.(*Series)
}

func mustAccount(a address) *Account {
	v, ok := tget(&players, a.String())
	if !ok {
		panic("join first")
	}
	return v.(*Account)
}

func mustSymbol(s string) {
	if len(s) < 1 || len(s) > 12 {
		panic("symbol must be 1-12 chars")
	}
	for _, c := range s {
		if !(c >= 'A' && c <= 'Z') && !(c >= '0' && c <= '9') {
			panic("symbol must be A-Z, 0-9")
		}
	}
}

func mustHandle(h string) {
	if len(h) < 3 || len(h) > 16 {
		panic("handle must be 3-16 chars")
	}
	for _, c := range h {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '_' {
			panic("handle must be a-z, 0-9, _")
		}
	}
}
