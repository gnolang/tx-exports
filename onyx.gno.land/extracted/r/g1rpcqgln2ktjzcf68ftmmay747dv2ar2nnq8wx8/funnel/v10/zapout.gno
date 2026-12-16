package funnel

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"

	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
)

// ExitPlan is a ZapOut worked out against the pool's current state.
type ExitPlan struct {
	PositionID  uint64
	Owner       address
	PoolPath    string
	Token0      string
	Token1      string
	Fee         uint32
	TickLower   int32
	TickUpper   int32
	CurrentTick int32
	Liquidity   string
	Amount0     int64 // principal in token0 at the current price
	Amount1     int64 // principal in token1 at the current price
	TokenOut    string
	SellToken   string // the side Funnel sells for TokenOut
	SellAmount  int64
	ZeroForOne  bool // SellToken is token0
	FeePips     uint64
	QuotedOut   int64 // SellAmount in TokenOut at the current price, after fees
	EstimateOut int64 // principal already in TokenOut + QuotedOut
	Approved    bool  // the owner has approved Funnel for this NFT
}

// ZapOut closes the caller's GnoSwap position positionId and pays it out in
// tokenOut, one of the position's two tokens.
//
// Before calling, the caller approves Funnel for the position NFT
// (gnft.Approve(funnelAddress, positionId)). Funnel then, in one transaction:
// takes the NFT, removes all liquidity and collects the uncollected fees,
// hands the NFT straight back, sells the other token for tokenOut and sends
// the caller everything it received.
//
//   - refTick, slippageBps: the same price guard as ZapIn; the sale's minimum
//     output is the quote at refTick minus slippageBps
//   - deadline: unix seconds; <= 0 means now + 5 minutes
//
// Returns the amount of tokenOut paid out and any amount of the other token
// that was too small to sell and was returned as is.
func ZapOut(
	cur realm,
	positionId uint64,
	tokenOut string,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (int64, int64) {
	caller := cur.Previous().Address()
	self := cur.Address()
	assertNoNativeCoins()

	if slippageBps < 0 || slippageBps > MaxSlippageBps {
		panic(ufmt.Sprintf("funnel: slippageBps must be between 0 and %d", MaxSlippageBps))
	}
	now := time.Now().Unix()
	if deadline <= 0 {
		deadline = now + defaultDeadline
	}
	if deadline < now {
		panic("funnel: deadline passed")
	}

	plan := MakeExitPlan(positionId, tokenOut)
	if plan.Owner != caller {
		panic(ufmt.Sprintf("funnel: position #%d is owned by %s, not the caller (a staked position must be unstaked first)", positionId, plan.Owner.String()))
	}
	if !plan.Approved {
		panic(ufmt.Sprintf("funnel: approve Funnel (%s) for position NFT #%d first: gnft.Approve", self.String(), positionId))
	}
	if zapmath.AbsDiff(plan.CurrentTick, refTick) > slippageBps {
		panic(ufmt.Sprintf("funnel: pool moved from tick %d to %d, beyond %d bps", refTick, plan.CurrentTick, slippageBps))
	}

	outTok := mustToken(tokenOut)
	sellTok := mustToken(plan.SellToken)
	startOut := outTok.BalanceOf(self)
	startSell := sellTok.BalanceOf(self)

	// 1. Take the NFT, empty the position, give the NFT back.
	emptyPosition(cur, caller, positionId, plan.Liquidity, deadline)

	// 2. Sell the other side for tokenOut.
	sellAmount := sellTok.BalanceOf(self) - startSell
	if sellAmount < 0 || outTok.BalanceOf(self) < startOut {
		panic("funnel: balance went down during exit")
	}
	sold := int64(0)
	if sellAmount > 0 {
		quote := quoteAtTick(refTick, sellAmount, plan.ZeroForOne, plan.FeePips)
		if quote > 0 {
			swap(cur, plan.SellToken, tokenOut, plan.Fee, sellAmount, zapmath.ApplySlippage(quote, uint64(slippageBps)), deadline)
			sold = sellAmount
		}
	}

	// 3. Pay out everything this exit produced.
	amountOut := outTok.BalanceOf(self) - startOut
	leftover := sellTok.BalanceOf(self) - startSell
	if amountOut > 0 {
		checkErr(outTok.RealmTeller(0, cur).Transfer(0, cur, caller, amountOut))
	}
	if leftover > 0 {
		checkErr(sellTok.RealmTeller(0, cur).Transfer(0, cur, caller, leftover))
	}

	record(ZapRecord{
		Kind:       "out",
		Height:     runtime.ChainHeight(),
		User:       caller,
		PoolPath:   plan.PoolPath,
		TokenIn:    tokenOut,
		AmountIn:   amountOut,
		Swapped:    sold,
		PositionID: positionId,
		TickLower:  plan.TickLower,
		TickUpper:  plan.TickUpper,
		Refund0:    leftover,
	})

	chain.Emit(
		"ZapOut",
		"user", caller.String(),
		"poolPath", plan.PoolPath,
		"positionId", strconv.FormatUint(positionId, 10),
		"liquidity", plan.Liquidity,
		"tokenOut", tokenOut,
		"amountOut", strconv.FormatInt(amountOut, 10),
		"sellToken", plan.SellToken,
		"sold", strconv.FormatInt(sold, 10),
		"leftover", strconv.FormatInt(leftover, 10),
	)

	return amountOut, leftover
}

// MakeExitPlan works out a ZapOut of positionId into tokenOut without moving
// anything. Uncollected fees are paid out too but are not in the estimate.
func MakeExitPlan(positionId uint64, tokenOut string) ExitPlan {
	owner, err := position.GetPositionOwner(positionId)
	checkErr(err)
	poolPath, err := position.GetPositionPoolKey(positionId)
	checkErr(err)
	liquidity, err := position.GetPositionLiquidity(positionId)
	checkErr(err)
	if liquidity == "" || liquidity == "0" {
		panic(ufmt.Sprintf("funnel: position #%d has no liquidity", positionId))
	}
	lower, upper, err := position.GetPositionTicks(positionId)
	checkErr(err)

	token0, token1, fee := splitPoolPath(poolPath)
	var sell string
	switch tokenOut {
	case token0:
		sell = token1
	case token1:
		sell = token0
	default:
		panic("funnel: tokenOut must be one of the position's tokens: " + token0 + " or " + token1)
	}
	mustToken(tokenOut)
	mustToken(sell)

	tick, err := pool.GetSlot0Tick(poolPath)
	checkErr(err)
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(poolPath)
	checkErr(err)
	sqrtP := u256.MustFromDecimal(sqrtStr)

	amt0, amt1 := principal(sqrtP, lower, upper, liquidity)
	zeroForOne := sell == token0
	sellAmount, keep := amt1, amt0
	if zeroForOne {
		sellAmount, keep = amt0, amt1
	}
	feePips := uint64(fee) + router.GetSwapFee()*100
	quoted := int64(0)
	if sellAmount > 0 {
		quoted = zapmath.QuoteOut(sqrtP, sellAmount, zeroForOne, feePips)
	}

	return ExitPlan{
		PositionID:  positionId,
		Owner:       owner,
		PoolPath:    poolPath,
		Token0:      token0,
		Token1:      token1,
		Fee:         fee,
		TickLower:   lower,
		TickUpper:   upper,
		CurrentTick: tick,
		Liquidity:   liquidity,
		Amount0:     amt0,
		Amount1:     amt1,
		TokenOut:    tokenOut,
		SellToken:   sell,
		SellAmount:  sellAmount,
		ZeroForOne:  zeroForOne,
		FeePips:     feePips,
		QuotedOut:   quoted,
		EstimateOut: keep + quoted,
		Approved:    isApproved(owner, positionId),
	}
}

// emptyPosition moves the caller's NFT to Funnel, removes all of its
// liquidity (principal and uncollected fees come to Funnel) and hands the NFT
// straight back. Funnel is the owner only between these calls.
func emptyPosition(cur realm, caller address, positionId uint64, liquidity string, deadline int64) {
	self := cur.Address()
	tid := tokenID(positionId)
	checkErr(gnft.TransferFrom(cross(cur), caller, self, tid))
	position.DecreaseLiquidity(cross(cur), positionId, liquidity, "0", "0", deadline)
	checkErr(gnft.TransferFrom(cross(cur), self, caller, tid))
}

// swap sells amountIn of tokenIn for tokenOut through the GnoSwap router on
// the single pool of the given fee tier, and resets the router allowance.
func swap(cur realm, tokenIn, tokenOut string, fee uint32, amountIn, minOut int64, deadline int64) {
	approve(cur, tokenIn, routerAddr, amountIn)
	route := tokenIn + ":" + tokenOut + ":" + strconv.FormatUint(uint64(fee), 10)
	router.ExactInSwapRoute(
		cross(cur),
		tokenIn,
		tokenOut,
		strconv.FormatInt(amountIn, 10),
		route,
		"100",
		strconv.FormatInt(minOut, 10),
		deadline,
		"",
	)
	approve(cur, tokenIn, routerAddr, 0)
}

func tokenID(positionId uint64) grc721.TokenID {
	return grc721.TokenID(strconv.FormatUint(positionId, 10))
}

// isApproved reports whether Funnel may move the owner's NFT.
func isApproved(owner address, positionId uint64) bool {
	if gnft.IsApprovedForAll(owner, selfAddr) {
		return true
	}
	approved, err := gnft.GetApproved(tokenID(positionId))
	return err == nil && approved == selfAddr
}

// principal is what removing liquidity returns at sqrtP, rounded down as
// the pool does.
func principal(sqrtP *u256.Uint, lower, upper int32, liquidity string) (int64, int64) {
	a0, a1 := gnsmath.GetAmountsForLiquidity(
		sqrtP,
		gnsmath.TickMathGetSqrtRatioAtTick(lower),
		gnsmath.TickMathGetSqrtRatioAtTick(upper),
		u256.MustFromDecimal(liquidity),
	)
	return toInt64(a0), toInt64(a1)
}

func toInt64(v *u256.Uint) int64 {
	if !v.IsUint64() || v.Uint64() > uint64(1<<63-1) {
		panic("funnel: amount overflows int64")
	}
	return int64(v.Uint64())
}

func splitPoolPath(poolPath string) (string, string, uint32) {
	parts := strings.Split(poolPath, ":")
	if len(parts) != 3 {
		panic("funnel: bad pool path " + poolPath)
	}
	fee, err := strconv.ParseUint(parts[2], 10, 32)
	checkErr(err)
	return parts[0], parts[1], uint32(fee)
}
