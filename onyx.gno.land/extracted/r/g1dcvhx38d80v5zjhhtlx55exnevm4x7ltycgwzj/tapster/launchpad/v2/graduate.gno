package launchpad

// Graduation to GnoSwap (spec 8.1 plan A, D8, D24, D26 option (a), D27).
//
// Graduate is callable by anyone once the curve is full. It is atomic: any
// failure (swap above the cap, router halted, pool price off, …) panics and
// reverts everything, leaving the token "full, waiting for graduation".
//
//  1. If the token/WUGNOT 1% pool does not exist: swap WUGNOT -> exactly
//     100 GNS through the GnoSwap router (exact-out, capped), approve the pool
//     and CreatePool at the final curve price.
//     If it already exists: skip the fee and require its price to be within
//     1% (in sqrt price, ≈2% in price) of the final curve price.
//  2. Pay the cost from the 1% fee pot first, the shortfall from the bonding
//     fund (D27); mint only the LP tokens needed for the final price, the rest
//     of the LP allocation is never minted (burned).
//  3. Add full-range liquidity with position.Mint, minted to THIS realm. No
//     function transfers the position or removes liquidity: the LP is locked,
//     and CollectLPFees keeps collecting fees.
//  4. Lock the creator tax forever (Q1 default (a)).

import (
	"chain"
	"strconv"
	"strings"
	"time"

	u256 "gno.land/p/onbloc/uint256/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"

	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/curve/v0"
)

const (
	WugnotKey      = "gno.land/r/gnoland/wugnot.wugnot"
	GnsKey         = "gno.land/r/gnoswap/gns.GNS"
	GnsWugnotRoute = WugnotKey + ":" + GnsKey + ":3000" // 0.3% pool (0.05% has no liquidity)

	PoolFeeTier   = uint32(10000)  // 1%
	TickLower     = int32(-887200) // full range, multiple of tick spacing 200
	TickUpper     = int32(887200)
	PoolFeeGns    = int64(100_000_000) // 100 GNS (6 decimals)
	SwapBufferBps = int64(500)         // 5% buffer on the live quote
	// GnsSwapCapAbs is an absolute safety cap on WUGNOT spent for 100 GNS
	// (≈4× the price measured on 2026-12-09).
	GnsSwapCapAbs = int64(100_000_000)
	// PriceToleranceBps on sqrtPriceX96 when the pool already exists (≈2% on price).
	PriceToleranceBps = int64(100)
)

// GraduationRecord is the public record of a graduation (D27 fields).
type GraduationRecord struct {
	Done            bool
	PoolPath        string
	PositionID      uint64
	CostTotal       int64
	FromFeePot      int64
	FromBondingFund int64
	LPWugnot        int64
	LPTokensPaired  int64
	LPTokensBurned  int64
	PoolCreated     bool
	Height          int64
}

func poolAddress() address   { return chain.PackageAddress("gno.land/r/gnoswap/pool") }
func routerAddress() address { return chain.PackageAddress("gno.land/r/gnoswap/router") }

// TokenKey is the grc20reg key GnoSwap uses for a Tapster token.
func TokenKey(symbol string) string { return realmPath + "." + symbol }

// sortTokens returns (token0, token1, tapsterIsToken0) in GnoSwap order.
func sortTokens(tokenKey string) (string, string, bool) {
	if strings.Compare(tokenKey, WugnotKey) < 0 {
		return tokenKey, WugnotKey, true
	}
	return WugnotKey, tokenKey, false
}

// PoolPath is the GnoSwap pool path for a symbol at the 1% tier.
func PoolPath(symbol string) string {
	t0, t1, _ := sortTokens(TokenKey(symbol))
	return t0 + ":" + t1 + ":" + strconv.FormatUint(uint64(PoolFeeTier), 10)
}

// isqrt returns floor(sqrt(n)) for a uint256 (Newton's method).
func isqrt(n *u256.Uint) *u256.Uint {
	if n.IsZero() {
		return u256.Zero()
	}
	x := n.Clone()
	y := new(u256.Uint).Add(x, u256.One())
	y.Rsh(y, 1)
	for y.Lt(x) {
		x = y
		q := new(u256.Uint).Div(n, x)
		y = new(u256.Uint).Add(x, q)
		y.Rsh(y, 1)
	}
	return x
}

// FinalSqrtPriceX96 is sqrt(price token1/token0) * 2^96 at the end of the curve.
func FinalSqrtPriceX96(p curve.Params, tapsterIsToken0 bool) *u256.Uint {
	xvEnd, yvEnd := curve.Reserves(p, p.SoldOnCurve)
	xv := u256.NewUint(uint64(xvEnd))
	q192 := new(u256.Uint).Lsh(u256.One(), 192)
	var num, den *u256.Uint
	if tapsterIsToken0 {
		num, den = new(u256.Uint).Mul(yvEnd, q192), xv // WUGNOT per token
	} else {
		num, den = new(u256.Uint).Mul(xv, q192), yvEnd // token per WUGNOT
	}
	return isqrt(new(u256.Uint).Div(num, den))
}

func parseInt(s string) int64 {
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic("tapster: bad number " + s)
	}
	return v
}

// QuoteGnsCost is the live WUGNOT cost of exactly 100 GNS (read-only).
func QuoteGnsCost() int64 {
	in, _, err := router.DrySwapRoute(WugnotKey, GnsKey, strconv.FormatInt(PoolFeeGns, 10), "EXACT_OUT", GnsWugnotRoute, "100", strconv.FormatInt(GnsSwapCapAbs, 10))
	if err != nil {
		panic(err)
	}
	return parseInt(in)
}

// Graduate moves a full curve to a locked GnoSwap 1% pool. Anyone can call it.
// gnsSwapMaxIn caps the WUGNOT spent on 100 GNS (0 = quote + 5%).
func Graduate(cur realm, symbol string, gnsSwapMaxIn int64) uint64 {
	t := mustGet(symbol)
	assert(t.Status == StatusFull, "curve is not full ("+t.Status+")")
	assert(!t.Graduation.Done, "already graduated")

	self := cur.Address()
	tokenKey := TokenKey(symbol)
	token0, token1, tapsterIs0 := sortTokens(tokenKey)
	poolPath := token0 + ":" + token1 + ":" + strconv.FormatUint(uint64(PoolFeeTier), 10)
	target := FinalSqrtPriceX96(t.Params, tapsterIs0)
	deadline := time.Now().Unix() + 600

	cost := int64(0)
	created := false
	if !pool.ExistsPoolPath(poolPath) {
		quote := QuoteGnsCost()
		maxIn := quote * (10_000 + SwapBufferBps) / 10_000
		if gnsSwapMaxIn > 0 && gnsSwapMaxIn < maxIn {
			maxIn = gnsSwapMaxIn
		}
		assert(maxIn <= GnsSwapCapAbs, "GNS price above the safety cap")
		wugnot.Approve(cross(cur), routerAddress(), maxIn)
		in, out := router.ExactOutSingleSwapRoute(cross(cur), WugnotKey, GnsKey,
			strconv.FormatInt(PoolFeeGns, 10), GnsWugnotRoute, strconv.FormatInt(maxIn, 10), "0", deadline, "")
		cost = parseInt(in)
		assert(parseInt(out) >= PoolFeeGns, "router returned less than 100 GNS")
		wugnot.Approve(cross(cur), routerAddress(), 0)

		gns.Approve(cross(cur), poolAddress(), PoolFeeGns)
		pool.CreatePool(cross(cur), token0, token1, PoolFeeTier, target.Dec())
		created = true
	} else {
		cur0, err := pool.GetSlot0SqrtPriceX96(poolPath)
		if err != nil {
			panic(err)
		}
		have := u256.MustFromDecimal(cur0)
		diff := new(u256.Uint)
		if have.Gt(target) {
			diff.Sub(have, target)
		} else {
			diff.Sub(target, have)
		}
		lim := new(u256.Uint).Div(new(u256.Uint).Mul(target, u256.NewUint(uint64(PriceToleranceBps))), u256.NewUint(10_000))
		assert(!diff.Gt(lim), "existing pool price is too far from the final curve price; waiting")
	}

	R := curve.RealReserve(t.Params, t.Sold)
	f := curve.PlanGraduation(t.Params, R, t.FeePot, cost)

	// Mint only the LP tokens needed; the rest of the LP allocation is never minted.
	checkErr(t.ledger.Mint(self, f.LPTokensPaired))
	checkErr(t.ledger.Approve(self, poolAddress(), f.LPTokensPaired))
	wugnot.Approve(cross(cur), poolAddress(), f.LPWugnot)

	amount0, amount1 := f.LPTokensPaired, f.LPWugnot
	if !tapsterIs0 {
		amount0, amount1 = f.LPWugnot, f.LPTokensPaired
	}
	positionID, _, _, _ := position.Mint(cross(cur), token0, token1, PoolFeeTier, TickLower, TickUpper,
		strconv.FormatInt(amount0, 10), strconv.FormatInt(amount1, 10), "0", "0", deadline, self, "")

	// Clear leftover approvals.
	checkErr(t.ledger.Approve(self, poolAddress(), 0))
	wugnot.Approve(cross(cur), poolAddress(), 0)

	t.FeePot = f.FeePotLeft
	t.Status = StatusGraduated
	t.Tax.Lock(now())
	t.Graduation = GraduationRecord{
		Done: true, PoolPath: poolPath, PositionID: positionID,
		CostTotal: f.CostTotal, FromFeePot: f.FromFeePot, FromBondingFund: f.FromBondingFund,
		LPWugnot: f.LPWugnot, LPTokensPaired: f.LPTokensPaired, LPTokensBurned: f.LPTokensBurned,
		PoolCreated: created, Height: runtimeHeight(),
	}
	chain.Emit("Graduate",
		"symbol", symbol,
		"poolPath", poolPath,
		"positionId", strconv.FormatUint(positionID, 10),
		"costTotal", strconv.FormatInt(f.CostTotal, 10),
		"fromFeePot", strconv.FormatInt(f.FromFeePot, 10),
		"fromBondingFund", strconv.FormatInt(f.FromBondingFund, 10),
		"lpWugnot", strconv.FormatInt(f.LPWugnot, 10),
		"lpTokensPaired", strconv.FormatInt(f.LPTokensPaired, 10),
		"lpTokensBurned", strconv.FormatInt(f.LPTokensBurned, 10),
	)
	return positionID
}

// CollectLPFees collects the locked position's swap fees into this realm.
// Anyone can trigger it. TODO(decision): who receives LP fees (D13) is not
// decided yet; until then they stay in the realm with no withdraw path.
func CollectLPFees(cur realm, symbol string) {
	t := mustGet(symbol)
	assert(t.Graduation.Done, "not graduated")
	position.CollectFee(cross(cur), t.Graduation.PositionID)
	chain.Emit("CollectLPFees", "symbol", symbol, "positionId", strconv.FormatUint(t.Graduation.PositionID, 10))
}

// GetGraduation returns the graduation record (read-only).
func GetGraduation(symbol string) GraduationRecord { return mustGet(symbol).Graduation }
