package markets

import (
	"strconv"
	"strings"
	"time"

	u256 "gno.land/p/onbloc/uint256/v0"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/feerate"
	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/wmath"
	"gno.land/r/nt/grc20reg/v0"
)

// Per-account views include fees up to the current block. Market totals
// in Render are as of the last transaction that touched the market.

// MarketCount returns the number of markets.
func MarketCount() int { return marketsByID.Size() }

// MinDebt returns a market's minimum debt in loan base units (0 = none).
func MinDebt(marketID uint64) int64 { return mustGet(marketID).M.Params.MinDebt }

// OraclePool returns the pool a market prices from.
func OraclePool(marketID uint64) string { return mustGet(marketID).Oracle.PoolPath }

// MarketTokens returns a market's loan and collateral token keys.
func MarketTokens(marketID uint64) (loan, collateral string) {
	e := mustGet(marketID)
	return e.LoanToken, e.CollateralToken
}

// PositionOf returns an account's supplied assets, debt and collateral in
// base units.
func PositionOf(marketID uint64, account address) (supplied, debt, collateral int64) {
	m := mustGet(marketID).M
	return u64(m.SupplyBalance(account)), u64(m.DebtAt(now(), account)), u64(m.Position(account).Collateral)
}

// HealthFactor returns an account's health factor as a WAD decimal string
// ("1000000000000000000" = 1.0) at the TWAP price, or "" if the oracle is down.
func HealthFactor(marketID uint64, account address) string {
	e := mustGet(marketID)
	q := e.Oracle.read()
	if q.Err != nil {
		return ""
	}
	return e.M.HealthFactorAt(now(), account, q.Price).Dec()
}

// IsLiquidatable reports whether Liquidate would accept this borrower now.
// A paused market liquidates nobody.
func IsLiquidatable(marketID uint64, account address) bool {
	e := mustGet(marketID)
	t := now()
	if !e.liquidationsOpen(t) {
		return false
	}
	q := e.Oracle.read()
	return q.Err == nil && e.M.IsLiquidatableAt(t, account, q.Price)
}

// ---- Render ----

func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "market" && known(parts[1]):
		return renderMarket(mustParseID(parts[1]))
	case len(parts) == 3 && parts[0] == "position" && known(parts[1]) && address(parts[2]).IsValid():
		return renderPosition(mustParseID(parts[1]), address(parts[2]))
	case len(parts) == 1 && parts[0] == "admin":
		return renderAdmin()
	}
	return "# Not found\n\n[Back](/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/markets)"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Deloan\n\nIsolated lending markets priced by GnoSwap TWAPs. ")
	b.WriteString("Amounts are in whole tokens; rates are annual.\n\n")
	b.WriteString("| Market | Supplied | Borrowed | Utilization | Borrow APR | Supply APR | Oracle | Status |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	marketsByID.Iterate("", "", func(k string, v any) bool {
		e := v.(*entry)
		m := e.M
		u := feerate.Utilization(m.TotalSupplyAssets, m.TotalBorrowAssets)
		b.WriteString("| [" + pair(e) + "](:market/" + strconv.FormatUint(e.ID, 10) + ") | ")
		b.WriteString(amount(m.TotalSupplyAssets, e.LoanToken) + " | ")
		b.WriteString(amount(m.TotalBorrowAssets, e.LoanToken) + " | ")
		b.WriteString(pctOf(u) + " | ")
		b.WriteString(pctOf(m.Params.Rate.AnnualBorrowRate(u)) + " | ")
		b.WriteString(pctOf(m.Params.Rate.AnnualSupplyRate(m.TotalSupplyAssets, m.TotalBorrowAssets, m.Params.ReserveFactor)) + " | ")
		b.WriteString(oracleStatus(e) + " | " + status(e) + " |\n")
		return false
	})
	if marketsByID.Size() == 0 {
		b.WriteString("| no markets yet | | | | | | | |\n")
	}
	b.WriteString("\n[Admin and timelock queue](:admin)\n")
	return b.String()
}

func renderMarket(id uint64) string {
	e := mustGet(id)
	m, p := e.M, e.M.Params
	var b strings.Builder
	b.WriteString("# Market " + strconv.FormatUint(id, 10) + ": " + pair(e) + "\n\n")
	b.WriteString("Borrow `" + e.LoanToken + "` against `" + e.CollateralToken + "`.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	row := func(k, v string) { b.WriteString("| " + k + " | " + v + " |\n") }
	row("Status", status(e))
	row("Supplied", amount(m.TotalSupplyAssets, e.LoanToken))
	row("Borrowed", amount(m.TotalBorrowAssets, e.LoanToken))
	row("Available", amount(m.AvailableLiquidity(), e.LoanToken))
	row("Collateral", amount(m.TotalCollateral, e.CollateralToken))
	row("Borrow limit (MaxLTV)", pctOf(wmath.U(p.MaxLTV)))
	row("Liquidation threshold (LLTV)", pctOf(wmath.U(p.LLTV)))
	row("Liquidation bonus", pctOf(wmath.U(p.LiquidationBonus)))
	row("Close factor", pctOf(wmath.U(p.CloseFactor)))
	row("Reserve factor", pctOf(wmath.U(p.ReserveFactor)))
	row("Supply cap", amount(wmath.U(uint64(p.SupplyCap)), e.LoanToken))
	row("Borrow cap", amount(wmath.U(uint64(p.BorrowCap)), e.LoanToken))
	row("Collateral cap", amount(wmath.U(uint64(p.CollateralCap)), e.CollateralToken))
	row("Minimum debt", amount(wmath.U(uint64(p.MinDebt)), e.LoanToken))
	row("Rate curve", pctOf(wmath.U(p.Rate.Base))+" base, +"+pctOf(wmath.U(p.Rate.Slope1))+
		" to a "+pctOf(wmath.U(p.Rate.Kink))+" kink, then +"+pctOf(wmath.U(p.Rate.Slope2)))
	row("Oracle pool", "`"+e.Oracle.PoolPath+"`")
	row("TWAP window", strconv.FormatUint(uint64(e.Oracle.Window), 10)+" s")
	row("Max spot deviation", strconv.FormatInt(int64(e.Oracle.MaxDeviation), 10)+" ticks")
	row("Min pool liquidity", minLiq(e))
	row("Oracle", oracleStatus(e))
	row("Positions", strconv.Itoa(m.PositionCount()))
	row("Last accrual", strconv.FormatInt(m.LastUpdate, 10))
	b.WriteString("\n[All markets](/r/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/markets)\n")
	return b.String()
}

func renderPosition(id uint64, a address) string {
	e := mustGet(id)
	s, d, c := PositionOf(id, a)
	hf := HealthFactor(id, a)
	if hf == "" {
		hf = "oracle unavailable"
	} else if hfv, _ := u256.FromDecimal(hf); hfv.Eq(new(u256.Uint).SetAllOne()) {
		hf = "no debt"
	} else {
		hf = ratio(hfv)
	}
	var b strings.Builder
	b.WriteString("# Position in market " + strconv.FormatUint(id, 10) + "\n\n`" + a.String() + "`\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Supplied | " + amount(wmath.U(uint64(s)), e.LoanToken) + " |\n")
	b.WriteString("| Debt | " + amount(wmath.U(uint64(d)), e.LoanToken) + " |\n")
	b.WriteString("| Collateral | " + amount(wmath.U(uint64(c)), e.CollateralToken) + " |\n")
	b.WriteString("| Health factor | " + hf + " |\n")
	return b.String()
}

func renderAdmin() string {
	var b strings.Builder
	b.WriteString("# Admin\n\n")
	b.WriteString("- Owner: `" + owner.String() + "`\n- Guardian: `" + guardian.String() + "`\n")
	b.WriteString("- Timelock delay: " + duration(delay) + "\n\n")
	b.WriteString("## Queued changes\n\n")
	if queue.Size() == 0 {
		b.WriteString("Nothing queued.\n")
	}
	queue.Iterate("", "", func(k string, v any) bool {
		a := v.(*action)
		b.WriteString("- #" + strconv.FormatUint(a.ID, 10) + " " + string(a.Kind) + ": " + a.Summary +
			" (executable from " + utc(a.ETA) + ", expires " + utc(a.ETA+GracePeriod) + ")\n")
		return false
	})
	return b.String()
}

// ---- formatting ----

func utc(unix int64) string { return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC") }

// duration renders seconds as "48 h", "1 h 30 min" or "45 s".
func duration(s int64) string {
	h, m := s/3600, (s%3600)/60
	switch {
	case h > 0 && m > 0:
		return fmtInt(h) + " h " + fmtInt(m) + " min"
	case h > 0:
		return fmtInt(h) + " h"
	case m > 0:
		return fmtInt(m) + " min"
	}
	return fmtInt(s) + " s"
}

func pair(e *entry) string { return symbol(e.LoanToken) + " / " + symbol(e.CollateralToken) }

// wugnot is ugnot 1:1 and registers 0 decimals; show it as GNOT with 6.
const wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"

func symbol(tok string) string {
	if tok == wugnotKey {
		return "GNOT"
	}
	return grc20reg.MustGet(tok).GetSymbol()
}

func decimals(tok string) int {
	if tok == wugnotKey {
		return 6
	}
	return grc20reg.MustGet(tok).GetDecimals()
}

func status(e *entry) string {
	if e.M.Paused {
		return "paused"
	}
	s := "active"
	if e.M.Frozen {
		s = "frozen"
	}
	if now() < e.LiquidationsFrom {
		s += "; withdrawals and liquidations reopen " + utc(e.LiquidationsFrom)
	}
	return s
}

func oracleStatus(e *entry) string {
	q := e.Oracle.read()
	if q.Err != nil {
		return "unavailable"
	}
	if q.Deviation() > e.Oracle.MaxDeviation {
		return "moving (" + strconv.FormatInt(int64(q.Deviation()), 10) + " ticks)"
	}
	if q.Thin {
		return "thin pool (borrowing paused)"
	}
	return "ok"
}

// minLiq is the liquidity floor as text; "0 (off)" when disabled.
func minLiq(e *entry) string {
	m := e.Oracle.MinLiquidity
	if m == nil || m.IsZero() {
		return "0 (off)"
	}
	return m.Dec()
}

// amount formats base units as a decimal using the token's decimals.
func amount(v *u256.Uint, tok string) string {
	dec := decimals(tok)
	s := v.Dec()
	if dec == 0 {
		return s
	}
	for len(s) <= dec {
		s = "0" + s
	}
	whole, frac := s[:len(s)-dec], strings.TrimRight(s[len(s)-dec:], "0")
	if len(frac) > 4 {
		frac = frac[:4]
	}
	if frac == "" {
		return whole
	}
	return whole + "." + frac
}

// pctOf formats a WAD fraction as a percentage with two decimals.
func pctOf(w *u256.Uint) string {
	bp := wmath.MulDivDown(w, wmath.U(10000), wmath.Wad()).Uint64() // basis points
	return strconv.FormatUint(bp/100, 10) + "." + pad2(bp%100) + "%"
}

// ratio formats a WAD value as a two-decimal number.
func ratio(w *u256.Uint) string {
	c := wmath.MulDivDown(w, wmath.U(100), wmath.Wad())
	if !c.IsUint64() {
		return "very high"
	}
	v := c.Uint64()
	return strconv.FormatUint(v/100, 10) + "." + pad2(v%100)
}

func pad2(v uint64) string {
	if v < 10 {
		return "0" + strconv.FormatUint(v, 10)
	}
	return strconv.FormatUint(v, 10)
}

func u64(v *u256.Uint) int64 {
	if !v.IsUint64() || v.Uint64() > 1<<63-1 {
		panic("markets: value overflows int64")
	}
	return int64(v.Uint64())
}

// known reports whether s is the id of an existing market, so Render can
// answer Not found instead of aborting on a stale or crafted link.
func known(s string) bool {
	id, err := strconv.ParseUint(s, 10, 64)
	return err == nil && marketsByID.Get(key(id)) != nil
}

func mustParseID(s string) uint64 {
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		panic("markets: bad market id")
	}
	return id
}
