package funnel

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/nt/avl/v0"
)

// Strategy is an immutable snapshot of the original mint, not current ownership.
// Copying its weights creates new positions at the new buyer's current price.
type Strategy struct {
	ID       uint64
	Owner    address
	Height   int64
	PoolPath string
	TokenIn  string
	Amount   int64
	Band     int64
	Weights  string
	Tick     int32
	Lower    int32
	Upper    int32
	IDs      string
}

var strategies avl.Tree
var lastStrategy uint64

func StrategyCount() uint64 { return lastStrategy }

func GetStrategy(id uint64) Strategy {
	if id == 0 || id > lastStrategy {
		panic("funnel: unknown strategy")
	}
	return strategies.Get(strconv.FormatUint(id, 10)).(Strategy)
}

func saveStrategy(s Strategy) uint64 {
	lastStrategy++
	s.ID = lastStrategy
	strategies.Set(strconv.FormatUint(s.ID, 10), s)
	return s.ID
}

func checkWindow(slip, deadline, now int64) int64 {
	if slip < 0 || slip > MaxSlippageBps {
		panic("funnel: invalid slippage")
	}
	if deadline <= 0 {
		return now + defaultDeadline
	}
	if deadline < now {
		panic("funnel: deadline passed")
	}
	return deadline
}

func guardTick(tick, ref int32, slip int64) {
	if ref < zapmath.MinTick || ref > zapmath.MaxTick || zapmath.AbsDiff(tick, ref) > slip {
		panic("funnel: stale price, refresh the quote")
	}
}

type funding struct {
	x, y int64
}

// Allocate actual swap proceeds using differences of cumulative quotients.
// The last sold unit exhausts the output. No output goes to zero-weight rows.
func fundBlocks(b BlockPlan, amount, received int64, zeroForOne bool) []funding {
	if amount <= 0 || b.Swap < 0 || b.Swap > amount || received < 0 || (b.Swap == 0) != (received == 0) {
		panic("funnel: invalid swap allocation")
	}
	out := make([]funding, len(b.Blocks))
	var sold, paid, budget int64
	for i, row := range b.Blocks {
		if row.Budget < 0 || row.Budget > amount-budget || row.Swap < 0 || row.Swap > row.Budget || row.Swap > b.Swap-sold {
			panic("funnel: invalid block allocation")
		}
		budget += row.Budget
		sold += row.Swap
		x, y := row.Budget-row.Swap, int64(0)
		if row.Swap > 0 {
			next := toInt64(u256.MulDiv(u256.NewUint(uint64(received)), u256.NewUint(uint64(sold)), u256.NewUint(uint64(b.Swap))))
			y = next - paid
			paid = next
		}
		if !zeroForOne {
			x, y = y, x
		}
		out[i] = funding{x: x, y: y}
	}
	if sold != b.Swap || paid != received || budget != amount {
		panic("funnel: unreconciled block plan")
	}
	return out
}

// Each band must deploy at least 95% of its funded value at the post-swap
// price. Per-token slippage is checked separately against expected consumption
// in mintRange. Requiring both sides to consume their full pre-swap allocation
// would reject a normal refund when the swap changes the pool ratio.
//
// With S=sqrt(P)*Q96, compare (20dx-19x)*S^2 + (20dy-19y)*Q96^2 >= 0.
// Divide through by S, rounding toward the conservative integer in each case.
// Differences are < 2^68. For a valid pool price both products after division
// are < 2^228. MulDiv handles the wider intermediate product.
func sufficientFill(s *u256.Uint, f funding, dx, dy int64) bool {
	if s.IsZero() || dx < 0 || dy < 0 || dx > f.x || dy > f.y || (dx == 0 && dy == 0) {
		return false
	}
	scaled := func(v int64, factor uint64) *u256.Uint {
		return new(u256.Uint).Mul(u256.NewUint(uint64(v)), u256.NewUint(factor))
	}
	usedX, usedY := scaled(dx, 20), scaled(dy, 20)
	wantX, wantY := scaled(f.x, 19), scaled(f.y, 19)
	if usedX.Gte(wantX) && usedY.Gte(wantY) {
		return true
	}
	q192 := new(u256.Uint).Mul(q96, q96)
	if usedX.Gte(wantX) {
		extra := new(u256.Uint).Mul(new(u256.Uint).Sub(usedX, wantX), s)
		return extra.Gte(u256.MulDivRoundingUp(new(u256.Uint).Sub(wantY, usedY), q192, s))
	}
	if usedY.Lte(wantY) {
		return false
	}
	missing := new(u256.Uint).Mul(new(u256.Uint).Sub(wantX, usedX), s)
	return missing.Lte(u256.MulDiv(new(u256.Uint).Sub(usedY, wantY), q192, s))
}

// ZapInBlocks takes one approved deposit and executes at most one swap.
// Returns the strategy ID, tagged NFT IDs, actual swap input/output and both refunds.
func ZapInBlocks(cur realm, tokenIn string, amountIn int64, tokenOther string, fee uint32,
	rangeBps int64, weights string, refTick int32, slippageBps, deadline int64) (uint64, string, int64, int64, int64, int64) {
	assertNoNativeCoins()
	caller, self := cur.Previous().Address(), cur.Address()
	deadline = checkWindow(slippageBps, deadline, time.Now().Unix())
	if fee != 3000 || !((tokenIn == wugnotKey && tokenOther == gnsKey) || (tokenIn == gnsKey && tokenOther == wugnotKey)) || rangeBps < 0 || rangeBps > 9900 {
		panic("funnel: unsupported strategy pool or band")
	}
	p := MakePlan(tokenIn, amountIn, tokenOther, fee, rangeBps)
	guardTick(p.CurrentTick, refTick, slippageBps)
	lo, hi := zapmath.RangeTicks(refTick, 60, uint64(rangeBps))
	if p.TickLower != lo || p.TickUpper != hi {
		panic("funnel: quoted range moved")
	}
	b := blockPlan(p, amountIn, weights)
	x, y := mustToken(p.Token0), mustToken(p.Token1)
	startX, startY := x.BalanceOf(self), y.BalanceOf(self)
	input, output := mustToken(tokenIn), mustToken(tokenOther)
	before, otherBefore := input.BalanceOf(self), output.BalanceOf(self)
	checkErr(input.RealmTeller(0, cur).TransferFrom(0, cur, caller, self, amountIn))
	if input.BalanceOf(self)-before != amountIn {
		panic("funnel: incomplete deposit")
	}
	minOut := int64(0)
	if b.Swap > 0 {
		minOut = zapmath.ApplySlippage(quoteAtTick(refTick, b.Swap, p.ZeroForOne, p.FeePips), uint64(slippageBps))
		swap(cur, tokenIn, tokenOther, fee, b.Swap, minOut, deadline)
	}
	received := output.BalanceOf(self) - otherBefore
	if input.BalanceOf(self)-before != amountIn-b.Swap || received < minOut {
		panic("funnel: swap outside limits")
	}
	funds := fundBlocks(b, amountIn, received, p.ZeroForOne)
	price := poolPriceNow(p.PoolPath)
	leftX, leftY := x.BalanceOf(self)-startX, y.BalanceOf(self)-startY
	approve(cur, p.Token0, poolAddr, leftX)
	approve(cur, p.Token1, poolAddr, leftY)
	ids := make([]uint64, 0, len(funds))
	for i, f := range funds {
		row := b.Blocks[i]
		if row.Budget == 0 {
			continue
		}
		id, _, usedX, usedY := mintRange(cur, caller, p.Token0, p.Token1, fee,
			row.Lower, row.Upper, f.x, f.y, price, deadline, slippageBps)
		dx, dy := mustParseInt(usedX), mustParseInt(usedY)
		if !sufficientFill(price, f, dx, dy) {
			panic("funnel: block underfunded after price movement")
		}
		leftX -= dx
		leftY -= dy
		ids = append(ids, id)
	}
	approve(cur, p.Token0, poolAddr, 0)
	approve(cur, p.Token1, poolAddr, 0)
	if x.BalanceOf(self)-startX != leftX || y.BalanceOf(self)-startY != leftY || leftX < 0 || leftY < 0 {
		panic("funnel: mint reconciliation failed")
	}
	if leftX > 0 {
		checkErr(x.RealmTeller(0, cur).Transfer(0, cur, caller, leftX))
	}
	if leftY > 0 {
		checkErr(y.RealmTeller(0, cur).Transfer(0, cur, caller, leftY))
	}
	names := uniqueIDs(ids)
	for _, id := range ids {
		verifyOwner(caller, id)
		trackPosition(caller, id)
	}
	verifyReserves(startX, startY, x.BalanceOf(self), y.BalanceOf(self))
	sid := saveStrategy(Strategy{Owner: caller, Height: runtime.ChainHeight(), PoolPath: p.PoolPath,
		TokenIn: tokenIn, Amount: amountIn, Band: rangeBps, Weights: weights, Tick: p.CurrentTick,
		Lower: lo, Upper: hi, IDs: names})
	extraMints += int64(len(ids) - 1)
	record(ZapRecord{Kind: "blocks", User: caller, Height: runtime.ChainHeight(), PoolPath: p.PoolPath,
		TokenIn: tokenIn, AmountIn: amountIn, Swapped: b.Swap, PositionID: ids[0], FromID: sid,
		TickLower: lo, TickUpper: hi, Refund0: leftX, Refund1: leftY})
	chain.Emit("ZapInBlocks", "user", caller.String(), "strategyId", strconv.FormatUint(sid, 10),
		"positionIds", names, "swapped", i64(b.Swap), "received", i64(received), "refund0", i64(leftX), "refund1", i64(leftY))
	return sid, "nfts:" + names, b.Swap, received, leftX, leftY
}

func uniqueIDs(ids []uint64) string {
	if len(ids) == 0 || len(ids) > 9 {
		panic("funnel: expected 1 to 9 positions")
	}
	names := make([]string, len(ids))
	for i, id := range ids {
		if id == 0 {
			panic("funnel: invalid position ID")
		}
		for j := 0; j < i; j++ {
			if ids[j] == id {
				panic("funnel: duplicate position")
			}
		}
		names[i] = strconv.FormatUint(id, 10)
	}
	return strings.Join(names, ",")
}

func exitIDs(raw string) []uint64 {
	if len(raw) > 188 {
		panic("funnel: too many position IDs")
	}
	parts := strings.Split(raw, ",")
	ids := make([]uint64, len(parts))
	for i, part := range parts {
		var err error
		ids[i], err = strconv.ParseUint(part, 10, 64)
		checkErr(err)
	}
	if uniqueIDs(ids) != raw || len(ids) < 2 {
		panic("funnel: expected 2 to 9 canonical IDs")
	}
	return ids
}
