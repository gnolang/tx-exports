// Package funnel zaps a single GRC20 token into a GnoSwap concentrated
// liquidity position in one transaction, and zaps a position back out into
// a single token.
//
// Without it, a user holding one token signs a swap, two pool approvals and a
// mint, and works out ticks and amounts by hand. With Funnel the user approves
// the deposit amount and calls ZapIn. Funnel pulls the token, swaps
// the share that the chosen range needs in the other token, mints the
// position straight to the user and refunds whatever the position does not
// take. Compound adds a position's earned fees back into it, and AddTo zaps
// one token into an existing position. ZapOut does the reverse: it closes a position the caller owns, sells
// one side and pays out a single token, handing the NFT back. Funnel never
// holds funds between transactions.
//
// The math (tick range from a percentage band, optimal swap share) lives in
// gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3 and is
// integer-only.
package funnel

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	grc20 "gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"

	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
)

const (
	// MaxSlippageBps bounds the user's slippage setting at 10%.
	MaxSlippageBps int64 = 1_000
	// defaultDeadline is used when the caller passes deadline <= 0.
	defaultDeadline int64 = 300
	// recentLimit is how many zaps the Render page lists.
	recentLimit = 10
)

var (
	routerAddr = chain.PackageAddress("gno.land/r/gnoswap/router")
	poolAddr   = chain.PackageAddress("gno.land/r/gnoswap/pool")

	selfAddr address
	selfPath string

	totalZaps        int64
	totalExits       int64
	totalRebalances  int64
	totalCompounds   int64
	totalDustReturns int64
	extraMints       int64
	users            avl.Tree // address string -> zap count (int64)
	pools            avl.Tree // pool path -> zap count (int64)
	owned            avl.Tree // address string -> []uint64, positions Funnel minted for that wallet
	recent           []ZapRecord
)

// ZapRecord is what Funnel remembers about one zap, for its Render page.
// Kind is "in" (ZapIn), "out" (ZapOut) or "rebalance". For "out", TokenIn
// is the token paid out, AmountIn the amount paid out and Swapped the other
// token's amount that was sold. For "rebalance", FromID is the old position,
// PositionID the new one, and TokenIn the token that was sold.
type ZapRecord struct {
	Kind       string
	Height     int64
	User       address
	PoolPath   string
	TokenIn    string
	AmountIn   int64
	Swapped    int64
	PositionID uint64
	TickLower  int32
	TickUpper  int32
	Used0      int64
	Used1      int64
	Refund0    int64
	Refund1    int64
	FromID     uint64
	Fees0      int64 // fees collected (compound, add)
	Fees1      int64
}

// Plan is a zap worked out against the pool's current state.
type Plan struct {
	PoolPath     string
	Token0       string
	Token1       string
	Fee          uint32
	ZeroForOne   bool // input is token0
	CurrentTick  int32
	SqrtPriceX96 string
	TickLower    int32
	TickUpper    int32
	FeePips      uint64 // pool fee + router fee
	SwapAmount   int64
	QuotedOut    int64 // swap output at the current price, before impact
}

// ZapIn moves amountIn of tokenIn from the caller into a new GnoSwap position
// in the tokenIn/tokenOther pool with the given fee tier.
//
//   - tokenIn, tokenOther: GRC20 registry keys, e.g. "gno.land/r/gnoland/wugnot.wugnot"
//   - rangeBps: price band around the current price, e.g. 1000 = ±10%; 0 = full range
//   - refTick: the pool tick the user saw when preparing the zap (see Render quote page)
//   - slippageBps: how far the pool may have moved from refTick, and the swap's minimum
//     output below the quote at refTick (e.g. 100 = 1%)
//   - deadline: unix seconds; <= 0 means now + 5 minutes
//
// The caller must have approved Funnel's address for at least amountIn of
// tokenIn. The position NFT is minted to the caller; leftovers are refunded.
func ZapIn(
	cur realm,
	tokenIn string,
	amountIn int64,
	tokenOther string,
	fee uint32,
	rangeBps int64,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (uint64, string, int64, int64) {
	caller := cur.Previous().Address()
	self := cur.Address()
	assertNoNativeCoins()

	if amountIn <= 0 {
		panic("funnel: amountIn must be positive")
	}
	if slippageBps < 0 || slippageBps > MaxSlippageBps {
		panic(ufmt.Sprintf("funnel: slippageBps must be between 0 and %d", MaxSlippageBps))
	}
	if rangeBps < 0 {
		panic("funnel: rangeBps must not be negative")
	}
	now := time.Now().Unix()
	if deadline <= 0 {
		deadline = now + defaultDeadline
	}
	if deadline < now {
		panic("funnel: deadline passed")
	}

	plan := MakePlan(tokenIn, amountIn, tokenOther, fee, rangeBps)

	// Price guard: the pool must still be within slippageBps of what the user
	// saw. One tick is 0.01%, i.e. one basis point.
	if zapmath.AbsDiff(plan.CurrentTick, refTick) > slippageBps {
		panic(ufmt.Sprintf("funnel: pool moved from tick %d to %d, beyond %d bps", refTick, plan.CurrentTick, slippageBps))
	}

	tok0 := mustToken(plan.Token0)
	tok1 := mustToken(plan.Token1)
	start0 := tok0.BalanceOf(self)
	start1 := tok1.BalanceOf(self)

	// 1. Pull the input token from the caller.
	tokInKey := tokenIn
	checkErr(mustToken(tokInKey).RealmTeller(0, cur).TransferFrom(0, cur, caller, self, amountIn))

	// 2. Swap the share of the input that the range needs in the other token.
	tokOutKey := tokenOther
	if plan.SwapAmount > 0 {
		minOut := zapmath.ApplySlippage(quoteAtTick(refTick, plan.SwapAmount, plan.ZeroForOne, plan.FeePips), uint64(slippageBps))
		swap(cur, tokInKey, tokOutKey, plan.Fee, plan.SwapAmount, minOut, deadline)
	}

	// 3. Mint the position to the caller with everything this zap now holds,
	// and refund what the position did not take.
	positionID, liquidity, used0Str, used1Str, refund0, refund1 := mintAndRefund(
		cur, caller, plan.Token0, plan.Token1, plan.Fee, plan.TickLower, plan.TickUpper, start0, start1, deadline, slippageBps)

	used0 := mustParseInt(used0Str)
	used1 := mustParseInt(used1Str)
	record(ZapRecord{
		Kind:       "in",
		Height:     runtime.ChainHeight(),
		User:       caller,
		PoolPath:   plan.PoolPath,
		TokenIn:    tokenIn,
		AmountIn:   amountIn,
		Swapped:    plan.SwapAmount,
		PositionID: positionID,
		TickLower:  plan.TickLower,
		TickUpper:  plan.TickUpper,
		Used0:      used0,
		Used1:      used1,
		Refund0:    refund0,
		Refund1:    refund1,
	})

	chain.Emit(
		"ZapIn",
		"user", caller.String(),
		"poolPath", plan.PoolPath,
		"tokenIn", tokenIn,
		"amountIn", strconv.FormatInt(amountIn, 10),
		"swapped", strconv.FormatInt(plan.SwapAmount, 10),
		"positionId", strconv.FormatUint(positionID, 10),
		"liquidity", liquidity,
		"tickLower", strconv.Itoa(int(plan.TickLower)),
		"tickUpper", strconv.Itoa(int(plan.TickUpper)),
		"used0", used0Str,
		"used1", used1Str,
		"refund0", strconv.FormatInt(refund0, 10),
		"refund1", strconv.FormatInt(refund1, 10),
	)

	return positionID, liquidity, refund0, refund1
}

// MakePlan works out a zap against the pool's current state without moving
// any tokens. Anyone can call it (also through gnoweb's quote page).
func MakePlan(tokenIn string, amountIn int64, tokenOther string, fee uint32, rangeBps int64) Plan {
	if tokenIn == tokenOther {
		panic("funnel: tokenIn and tokenOther must differ")
	}
	if amountIn <= 0 {
		panic("funnel: amountIn must be positive")
	}
	if rangeBps < 0 {
		panic("funnel: rangeBps must not be negative")
	}
	mustToken(tokenIn)
	mustToken(tokenOther)

	poolPath := pool.GetPoolPath(tokenIn, tokenOther, fee)
	if !pool.ExistsPoolPath(poolPath) {
		panic("funnel: no GnoSwap pool " + poolPath)
	}
	token0, token1 := tokenIn, tokenOther
	if token1 < token0 {
		token0, token1 = token1, token0
	}

	tick, err := pool.GetSlot0Tick(poolPath)
	checkErr(err)
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(poolPath)
	checkErr(err)
	spacing, err := pool.GetFeeAmountTickSpacing(fee)
	checkErr(err)

	lower, upper := zapmath.RangeTicks(tick, spacing, uint64(rangeBps))
	feePips := uint64(fee) + router.GetSwapFee()*100
	zeroForOne := tokenIn == token0

	sqrtP := u256.MustFromDecimal(sqrtStr)
	swap := zapmath.SwapAmount(
		sqrtP,
		gnsmath.TickMathGetSqrtRatioAtTick(lower),
		gnsmath.TickMathGetSqrtRatioAtTick(upper),
		amountIn,
		zeroForOne,
		feePips,
	)
	quoted := int64(0)
	if swap > 0 {
		quoted = zapmath.QuoteOut(sqrtP, swap, zeroForOne, feePips)
	}

	return Plan{
		PoolPath:     poolPath,
		Token0:       token0,
		Token1:       token1,
		Fee:          fee,
		ZeroForOne:   zeroForOne,
		CurrentTick:  tick,
		SqrtPriceX96: sqrtStr,
		TickLower:    lower,
		TickUpper:    upper,
		FeePips:      feePips,
		SwapAmount:   swap,
		QuotedOut:    quoted,
	}
}

// mintAndRefund mints a position to the caller with everything Funnel holds
// above start0/start1, then refunds what the position did not take and resets
// the pool allowances. It returns the position id, its liquidity, the
// amounts used and the refunds.
func mintAndRefund(
	cur realm,
	caller address,
	token0, token1 string,
	fee uint32,
	tickLower, tickUpper int32,
	start0, start1 int64,
	deadline, slip int64,
) (uint64, string, string, string, int64, int64) {
	self := cur.Address()
	tok0 := mustToken(token0)
	tok1 := mustToken(token1)
	have0 := tok0.BalanceOf(self) - start0
	have1 := tok1.BalanceOf(self) - start1
	if have0 < 0 || have1 < 0 {
		panic("funnel: balance went down during zap")
	}
	price := poolPriceNow(pool.GetPoolPath(token0, token1, fee))
	approve(cur, token0, poolAddr, have0)
	approve(cur, token1, poolAddr, have1)
	positionID, liquidity, used0, used1 := mintRange(cur, caller, token0, token1, fee,
		tickLower, tickUpper, have0, have1, price, deadline, slip)
	approve(cur, token0, poolAddr, 0)
	approve(cur, token1, poolAddr, 0)

	refund0 := tok0.BalanceOf(self) - start0
	refund1 := tok1.BalanceOf(self) - start1
	if refund0 > 0 {
		checkErr(tok0.RealmTeller(0, cur).Transfer(0, cur, caller, refund0))
	}
	if refund1 > 0 {
		checkErr(tok1.RealmTeller(0, cur).Transfer(0, cur, caller, refund1))
	}
	verifySettlement(caller, positionID, start0, start1, tok0.BalanceOf(self), tok1.BalanceOf(self))
	trackPosition(caller, positionID)
	return positionID, liquidity, used0, used1, refund0, refund1
}

// quoteAtTick quotes a swap at the price of refTick, the price the user
// signed against.
func quoteAtTick(refTick int32, amountIn int64, zeroForOne bool, feePips uint64) int64 {
	return zapmath.QuoteOut(gnsmath.TickMathGetSqrtRatioAtTick(refTick), amountIn, zeroForOne, feePips)
}

func approve(cur realm, tokenKey string, spender address, amount int64) {
	tok := mustToken(tokenKey)
	checkErr(tok.RealmTeller(0, cur).Approve(0, cur, spender, amount))
	if amount == 0 && tok.Allowance(cur.Address(), spender) != 0 {
		panic("funnel: allowance not cleared")
	}
}

// assertNoNativeCoins rejects calls that carry native coins. Funnel only
// moves GRC20 tokens, so GNOT sent along with a call would otherwise be left
// in the realm with no way to get it back.
func assertNoNativeCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("funnel: do not send native coins; wrap GNOT into wugnot first")
	}
}

func mustToken(key string) *grc20.Token {
	tok := grc20reg.Get(key)
	if tok == nil {
		panic("funnel: token not in grc20reg: " + shortKey(key))
	}
	return tok
}

func record(r ZapRecord) {
	switch r.Kind {
	case "out", "many":
		totalExits++
	case "rebalance":
		totalRebalances++
	case "dust":
		totalDustReturns++
	case "compound", "add":
		totalCompounds++
	default:
		totalZaps++
	}
	userKey := r.User.String()
	n := int64(0)
	if v := users.Get(userKey); v != nil {
		n = v.(int64)
	}
	users.Set(userKey, n+1)
	n = 0
	if v := pools.Get(r.PoolPath); v != nil {
		n = v.(int64)
	}
	pools.Set(r.PoolPath, n+1)

	recent = append(recent, r)
	if len(recent) > recentLimit {
		recent = recent[len(recent)-recentLimit:]
	}
}

// trackPosition remembers that Funnel minted positionId for user, for the
// wallet page.
func trackPosition(user address, positionId uint64) {
	key := user.String()
	var ids []uint64
	if v := owned.Get(key); v != nil {
		ids = v.([]uint64)
	}
	for _, id := range ids {
		if id == positionId {
			return // Compound and AddTo grow a position Funnel already tracks
		}
	}
	owned.Set(key, append(ids, positionId))
}

// PositionsOf returns the ids of positions Funnel minted for user, oldest
// first. They may since have been closed, moved or transferred.
func PositionsOf(user address) []uint64 {
	v := owned.Get(user.String())
	if v == nil {
		return nil
	}
	ids := v.([]uint64)
	out := make([]uint64, len(ids))
	copy(out, ids)
	return out
}

func mustParseInt(s string) int64 {
	v, err := strconv.ParseInt(s, 10, 64)
	checkErr(err)
	return v
}

func checkErr(err error) {
	if err != nil {
		panic("funnel: " + err.Error())
	}
}

// TotalZaps returns how many ZapIn calls Funnel has executed.
func TotalZaps() int64 { return totalZaps }

// TotalExits returns how many ZapOut calls Funnel has executed.
func TotalExits() int64 { return totalExits }

// TotalRebalances returns how many Rebalance calls Funnel has executed.
func TotalRebalances() int64 { return totalRebalances }

// TotalCompounds is the number of Compound and AddTo calls.
func TotalCompounds() int64 { return totalCompounds }

// UniqueUsers returns how many distinct addresses have zapped.
func UniqueUsers() int { return users.Size() }

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = cur.PkgPath()
}

// Address returns the address users approve before zapping.
func Address() address { return selfAddr }
