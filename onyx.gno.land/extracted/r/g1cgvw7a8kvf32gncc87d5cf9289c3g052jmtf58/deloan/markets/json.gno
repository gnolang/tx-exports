package markets

// Read-only JSON views for the web frontend and bots. Every amount is a
// decimal string in base units (values can exceed what JavaScript numbers
// hold exactly); WAD fields are 1e18 = 100%; prices are loan base units per
// collateral base unit, times 1e36. Fees are included up to the current
// block. None of these write state.

import (
	"chain"
	"strconv"
	"strings"

	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/feerate"
	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/market"
	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/wmath"
	"gno.land/r/nt/grc20reg/v0"
)

// MarketsJSON returns every market as a JSON array.
func MarketsJSON() string {
	var parts []string
	marketsByID.Iterate("", "", func(_ string, v any) bool {
		parts = append(parts, marketJSON(v.(*entry)))
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// MarketJSON returns one market as a JSON object.
func MarketJSON(marketID uint64) string { return marketJSON(mustGet(marketID)) }

func marketJSON(e *entry) string {
	m, p := e.M, e.M.Params
	t := now()
	supplied, borrowed := m.TotalsAt(t)
	u := feerate.Utilization(supplied, borrowed)
	q := e.Oracle.read()
	var b jb
	b.obj()
	b.num("id", strconv.FormatUint(e.ID, 10))
	b.raw("loan", tokenJSON(e.LoanToken))
	b.raw("collateral", tokenJSON(e.CollateralToken))
	b.str("supplied", supplied.Dec())
	b.str("borrowed", borrowed.Dec())
	b.str("available", zeroSub(supplied, borrowed).Dec())
	b.str("collateralTotal", m.TotalCollateral.Dec())
	b.str("utilization", u.Dec())
	b.str("borrowApr", p.Rate.AnnualBorrowRate(u).Dec())
	b.str("supplyApr", p.Rate.AnnualSupplyRate(supplied, borrowed, p.ReserveFactor).Dec())
	b.raw("params", paramsJSON(p))
	b.raw("oracle", oracleJSON(e, q))
	b.boolean("frozen", m.Frozen)
	b.boolean("paused", m.Paused)
	b.num("liquidationsFrom", fmtInt(e.LiquidationsFrom))
	b.num("pausedAt", fmtInt(e.PausedAt))
	b.num("unpausedAt", fmtInt(e.UnpausedAt))
	b.num("positions", strconv.Itoa(m.PositionCount()))
	b.num("lastUpdate", fmtInt(m.LastUpdate))
	b.num("now", fmtInt(t))
	return b.end()
}

func tokenJSON(key string) string {
	var b jb
	b.obj()
	b.str("key", key)
	b.str("realm", key[:strings.LastIndex(key, ".")])
	b.str("symbol", symbol(key))
	b.num("decimals", strconv.Itoa(decimals(key)))
	// Native GNOT wrapped 1:1 as wugnot: the frontend wraps and unwraps.
	b.boolean("wrapsNative", key == wugnotKey)
	return b.end()
}

func paramsJSON(p market.Params) string {
	var b jb
	b.obj()
	b.str("maxLtv", strconv.FormatUint(p.MaxLTV, 10))
	b.str("lltv", strconv.FormatUint(p.LLTV, 10))
	b.str("liquidationBonus", strconv.FormatUint(p.LiquidationBonus, 10))
	b.str("closeFactor", strconv.FormatUint(p.CloseFactor, 10))
	b.str("reserveFactor", strconv.FormatUint(p.ReserveFactor, 10))
	b.str("supplyCap", fmtInt(p.SupplyCap))
	b.str("borrowCap", fmtInt(p.BorrowCap))
	b.str("collateralCap", fmtInt(p.CollateralCap))
	b.str("minDebt", fmtInt(p.MinDebt))
	b.str("rateBase", strconv.FormatUint(p.Rate.Base, 10))
	b.str("rateSlope1", strconv.FormatUint(p.Rate.Slope1, 10))
	b.str("rateSlope2", strconv.FormatUint(p.Rate.Slope2, 10))
	b.str("rateKink", strconv.FormatUint(p.Rate.Kink, 10))
	return b.end()
}

func oracleJSON(e *entry, q Quote) string {
	var b jb
	b.obj()
	b.str("pool", e.Oracle.PoolPath)
	b.num("window", strconv.FormatUint(uint64(e.Oracle.Window), 10))
	b.num("maxDeviation", strconv.FormatInt(int64(e.Oracle.MaxDeviation), 10))
	b.str("minLiquidity", minLiq(e))
	switch {
	case q.Err != nil:
		b.str("status", "unavailable")
		b.str("reason", q.Err.Error())
	case q.Deviation() > e.Oracle.MaxDeviation:
		b.str("status", "moving")
	case q.Thin:
		b.str("status", "thin")
	default:
		b.str("status", "ok")
	}
	if q.Err == nil {
		b.str("price", q.Price.Dec())
		b.num("twapTick", strconv.FormatInt(int64(q.TwapTick), 10))
		b.num("spotTick", strconv.FormatInt(int64(q.SpotTick), 10))
		if q.Liquidity != nil {
			b.str("liquidity", q.Liquidity.Dec())
		}
	}
	return b.end()
}

// PositionJSON returns an account's position with everything a UI needs to
// act on it: balances, health, liquidation price and the room left to
// borrow or withdraw collateral at the current oracle price.
func PositionJSON(marketID uint64, account address) string {
	e := mustGet(marketID)
	m, p := e.M, e.M.Params
	t := now()
	pos := m.Position(account)
	debt := m.DebtAt(t, account)
	supplied, borrowed := m.TotalsAt(t)
	var b jb
	b.obj()
	b.str("account", account.String())
	b.str("supplied", m.SupplyBalanceAt(t, account).Dec())
	b.str("debt", debt.Dec())
	b.str("collateral", pos.Collateral.Dec())
	q := e.Oracle.read()
	if q.Err != nil {
		b.null("healthFactor")
		b.null("liquidationPrice")
		b.null("maxBorrow")
		b.null("maxWithdrawCollateral")
		b.boolean("liquidatable", false)
		return b.end()
	}
	value := wmath.MulDivDown(pos.Collateral, q.Price, market.PriceScale)
	if debt.IsZero() {
		b.null("healthFactor")
		b.null("liquidationPrice")
		b.str("maxWithdrawCollateral", pos.Collateral.Dec())
	} else {
		b.str("healthFactor", m.HealthFactorAt(t, account, q.Price).Dec())
		if pos.Collateral.IsZero() {
			b.null("liquidationPrice")
		} else {
			// Collateral price at which debt = collateral * price * LLTV.
			liq := wmath.MulDivUp(wmath.WDivUp(debt, wmath.U(p.LLTV)), market.PriceScale, pos.Collateral)
			b.str("liquidationPrice", liq.Dec())
		}
		// Collateral that must stay: debt / (price * MaxLTV), rounded up.
		keep := wmath.MulDivUp(wmath.WDivUp(debt, wmath.U(p.MaxLTV)), market.PriceScale, q.Price)
		b.str("maxWithdrawCollateral", zeroSub(pos.Collateral, keep).Dec())
	}
	room := zeroSub(wmath.WMulDown(value, wmath.U(p.MaxLTV)), debt)
	room = wmath.Min(room, zeroSub(supplied, borrowed))
	room = wmath.Min(room, zeroSub(wmath.U(uint64(p.BorrowCap)), borrowed))
	b.str("maxBorrow", room.Dec())
	b.boolean("liquidatable", e.liquidationsOpen(t) && m.IsLiquidatableAt(t, account, q.Price))
	return b.end()
}

// WalletJSON returns an account's balance and its allowance to this realm
// for each token the markets use, so a UI knows what to approve.
func WalletJSON(account address) string {
	seen := map[string]bool{}
	var parts []string
	add := func(key string) {
		if seen[key] {
			return
		}
		seen[key] = true
		tok := grc20reg.MustGet(key)
		var b jb
		b.obj()
		b.str("key", key)
		b.str("balance", fmtInt(tok.BalanceOf(account)))
		b.str("allowance", fmtInt(tok.Allowance(account, realmAddress())))
		parts = append(parts, b.end())
	}
	marketsByID.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		add(e.LoanToken)
		add(e.CollateralToken)
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// Paging for the borrower views: one page visits at most pageScan positions,
// with debt or without, and checks at most maxPageItems borrowers, so no page
// can exceed the query gas however many dust positions a market holds (fifth
// pass V27). A page can therefore hold fewer items than asked, even none,
// while more follow: continue from `next` until it is "".
const (
	pageScan     = 1000
	maxPageItems = 200
)

// scanBorrowers calls fn for up to limit accounts with debt after `after`,
// visiting at most budget positions, and returns the cursor for the next page
// ("" when the scan reached the end).
func scanBorrowers(m *market.Market, after string, limit, budget int, fn func(a address, p market.Position)) string {
	if limit < 1 {
		limit = 1
	}
	if limit > maxPageItems {
		limit = maxPageItems
	}
	next, visited, found, stopped := "", 0, 0, false
	m.IteratePositionsAfter(after, func(a address, p market.Position) bool {
		visited++
		next = a.String()
		if !p.BorrowShares.IsZero() {
			found++
			fn(a, p)
		}
		stopped = found >= limit || visited >= budget
		return stopped
	})
	if !stopped {
		return ""
	}
	return next
}

// BorrowersJSON lists accounts with debt whose address sorts after `after`
// ("" to start) as {"items":[addresses],"next":cursor}; see pageScan. For
// liquidation bots and indexers.
func BorrowersJSON(marketID uint64, after string, limit int) string {
	var items []string
	next := scanBorrowers(mustGet(marketID).M, after, limit, pageScan, func(a address, _ market.Position) {
		items = append(items, jsonString(a.String()))
	})
	var b jb
	b.obj()
	b.raw("items", "["+strings.Join(items, ",")+"]")
	b.str("next", next)
	return b.end()
}

// LiquidatableJSON lists liquidatable borrowers with their debt, collateral
// and health factor, checking up to `limit` borrowers after `after`. `next`
// is the cursor for the following page ("" at the end); see pageScan.
func LiquidatableJSON(marketID uint64, after string, limit int) string {
	e := mustGet(marketID)
	m := e.M
	t := now()
	q := e.Oracle.read()
	open := q.Err == nil && e.liquidationsOpen(t)
	var items []string
	next := scanBorrowers(m, after, limit, pageScan, func(a address, p market.Position) {
		if open && m.IsLiquidatableAt(t, a, q.Price) {
			var b jb
			b.obj()
			b.str("account", a.String())
			b.str("debt", m.DebtAt(t, a).Dec())
			b.str("collateral", p.Collateral.Dec())
			b.str("healthFactor", m.HealthFactorAt(t, a, q.Price).Dec())
			items = append(items, b.end())
		}
	})
	var b jb
	b.obj()
	b.raw("items", "["+strings.Join(items, ",")+"]")
	b.str("next", next)
	b.str("oracle", map[bool]string{true: "ok", false: "unavailable"}[q.Err == nil])
	b.boolean("paused", m.Paused)
	b.num("liquidationsFrom", fmtInt(e.LiquidationsFrom))
	return b.end()
}

// AdminJSON returns the roles, the delay and the timelock queue.
func AdminJSON() string {
	var qs []string
	queue.Iterate("", "", func(_ string, v any) bool {
		a := v.(*action)
		var b jb
		b.obj()
		b.num("id", strconv.FormatUint(a.ID, 10))
		b.str("kind", string(a.Kind))
		b.str("summary", a.Summary)
		if a.Impl != "" {
			b.str("impl", a.Impl)
		}
		b.num("queued", fmtInt(a.Queued))
		b.num("eta", fmtInt(a.ETA))
		b.num("expires", fmtInt(a.ETA+GracePeriod))
		qs = append(qs, b.end())
		return false
	})
	var b jb
	b.obj()
	b.str("owner", owner.String())
	b.str("guardian", guardian.String())
	b.str("pendingOwner", pendingOwner.String())
	b.num("delay", fmtInt(delay))
	b.raw("queue", "["+strings.Join(qs, ",")+"]")
	b.str("realmAddress", realmAddress().String())
	return b.end()
}

// ---- tiny JSON builder ----

type jb struct {
	sb    strings.Builder
	first bool
}

func (b *jb) obj() { b.sb.WriteString("{"); b.first = true }

func (b *jb) key(k string) {
	if !b.first {
		b.sb.WriteString(",")
	}
	b.first = false
	b.sb.WriteString(strconv.Quote(k) + ":")
}

func (b *jb) str(k, v string) { b.key(k); b.sb.WriteString(jsonString(v)) }
func (b *jb) num(k, v string) { b.key(k); b.sb.WriteString(v) }
func (b *jb) raw(k, v string) { b.key(k); b.sb.WriteString(v) }
func (b *jb) null(k string)   { b.key(k); b.sb.WriteString("null") }
func (b *jb) boolean(k string, v bool) {
	b.key(k)
	if v {
		b.sb.WriteString("true")
	} else {
		b.sb.WriteString("false")
	}
}
func (b *jb) end() string { b.sb.WriteString("}"); return b.sb.String() }

// jsonString escapes for JSON and keeps the result printable ASCII: every
// other character becomes a \u escape (a surrogate pair above U+FFFF, and
// U+FFFD for invalid UTF-8). vm/qeval re-quotes a returned string Go-style,
// so DEL or another non-printable character would arrive as a \x escape that
// JSON.parse rejects, and one such character in a stored string could blank
// a page (fifth pass V19). strconv.Quote is not JSON-safe either.
func jsonString(s string) string {
	var out strings.Builder
	out.WriteString(`"`)
	for _, r := range s {
		switch {
		case r == '"':
			out.WriteString(`\"`)
		case r == '\\':
			out.WriteString(`\\`)
		case r >= 0x20 && r < 0x7f:
			out.WriteRune(r)
		case r > 0xffff:
			r -= 0x10000
			writeU4(&out, 0xd800+(r>>10))
			writeU4(&out, 0xdc00+(r&0x3ff))
		default:
			writeU4(&out, r)
		}
	}
	out.WriteString(`"`)
	return out.String()
}

func writeU4(out *strings.Builder, r rune) {
	const hex = "0123456789abcdef"
	out.WriteString(`\u`)
	for shift := 12; shift >= 0; shift -= 4 {
		out.WriteString(string(hex[(r>>uint(shift))&0xf]))
	}
}

func zeroSub(x, y *u256.Uint) *u256.Uint {
	if y.Gte(x) {
		return u256.Zero()
	}
	return wmath.Sub(x, y)
}

// pkgPath is rewritten to the deployer's namespace by the release build.
const pkgPath = "gno.land/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/markets"

// realmAddress is this realm's address, which users approve on their tokens.
func realmAddress() address { return chain.PackageAddress(pkgPath) }
