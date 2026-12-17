package funnel

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/ufmt/v0"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"

	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
)

// RebalancePlan is a Rebalance worked out against the pool's current state.
type RebalancePlan struct {
	PositionID   uint64
	Owner        address
	Approved     bool
	PoolPath     string
	Token0       string
	Token1       string
	Fee          uint32
	OldLower     int32
	OldUpper     int32
	InRange      bool // the old range contains the current tick
	CurrentTick  int32
	SqrtPriceX96 string
	Liquidity    string
	Amount0      int64 // principal in token0 at the current price
	Amount1      int64 // principal in token1 at the current price
	NewLower     int32
	NewUpper     int32
	FeePips      uint64
	SwapAmount   int64
	ZeroForOne   bool  // the swap sells token0
	QuotedOut    int64 // swap output at the current price, after fees
}

// Rebalance moves the caller's position positionId into a new range of
// ±rangeBps around the current price (0 = full range), in one transaction.
//
// Before calling, the caller approves Funnel for the position NFT, as for
// ZapOut. Funnel takes the NFT, removes all liquidity and collects the
// uncollected fees, hands the old (now empty) NFT back, swaps just enough of
// one token for the new range's ratio, mints the new position to the caller
// and refunds the remainder. Fees earned so far are reinvested, so
// rebalancing into the same range compounds them.
//
// refTick, slippageBps and deadline work as for ZapIn.
// Returns the new position id, its liquidity and the two refunds.
func Rebalance(
	cur realm,
	positionId uint64,
	rangeBps int64,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (uint64, string, int64, int64) {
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

	plan := MakeRebalancePlan(positionId, rangeBps)
	if plan.Owner != caller {
		panic(ufmt.Sprintf("funnel: position #%d is owned by %s, not the caller (a staked position must be unstaked first)", positionId, plan.Owner.String()))
	}
	if !plan.Approved {
		panic(ufmt.Sprintf("funnel: approve Funnel (%s) for position NFT #%d first: gnft.Approve", self.String(), positionId))
	}
	if zapmath.AbsDiff(plan.CurrentTick, refTick) > slippageBps {
		panic(ufmt.Sprintf("funnel: pool moved from tick %d to %d, beyond %d bps", refTick, plan.CurrentTick, slippageBps))
	}

	tok0 := mustToken(plan.Token0)
	tok1 := mustToken(plan.Token1)
	start0 := tok0.BalanceOf(self)
	start1 := tok1.BalanceOf(self)

	// 1. Empty the old position; the NFT goes back to the caller.
	emptyPosition(cur, caller, positionId, plan.Liquidity, deadline)

	// 2. Swap the actual proceeds (principal plus fees) into the new ratio.
	have0 := tok0.BalanceOf(self) - start0
	have1 := tok1.BalanceOf(self) - start1
	if have0 < 0 || have1 < 0 {
		panic("funnel: balance went down during rebalance")
	}
	amount, zeroForOne := zapmath.SwapAmountPair(
		u256.MustFromDecimal(plan.SqrtPriceX96),
		gnsmath.TickMathGetSqrtRatioAtTick(plan.NewLower),
		gnsmath.TickMathGetSqrtRatioAtTick(plan.NewUpper),
		have0,
		have1,
		plan.FeePips,
	)
	sold := int64(0)
	soldToken := plan.Token1
	if zeroForOne {
		soldToken = plan.Token0
	}
	if amount > 0 {
		quote := quoteAtTick(refTick, amount, zeroForOne, plan.FeePips)
		if minimum := zapmath.ApplySlippage(quote, uint64(slippageBps)); minimum > 0 {
			buyToken := plan.Token0
			if zeroForOne {
				buyToken = plan.Token1
			}
			swap(cur, soldToken, buyToken, plan.Fee, amount, minimum, deadline)
			sold = amount
		}
	}

	// 3. Mint the new position to the caller and refund the rest.
	newID, liquidity, used0Str, used1Str, refund0, refund1 := mintAndRefund(
		cur, caller, plan.Token0, plan.Token1, plan.Fee, plan.NewLower, plan.NewUpper, start0, start1, deadline, slippageBps)

	// The swap and the new mint must also leave the original NFT with its owner.
	verifyOwner(caller, positionId)

	record(ZapRecord{
		Kind:       "rebalance",
		Height:     runtime.ChainHeight(),
		User:       caller,
		PoolPath:   plan.PoolPath,
		TokenIn:    soldToken,
		AmountIn:   have0 + have1,
		Swapped:    sold,
		PositionID: newID,
		FromID:     positionId,
		TickLower:  plan.NewLower,
		TickUpper:  plan.NewUpper,
		Used0:      mustParseInt(used0Str),
		Used1:      mustParseInt(used1Str),
		Refund0:    refund0,
		Refund1:    refund1,
	})

	chain.Emit(
		"Rebalance",
		"user", caller.String(),
		"poolPath", plan.PoolPath,
		"fromPositionId", strconv.FormatUint(positionId, 10),
		"positionId", strconv.FormatUint(newID, 10),
		"amount0", strconv.FormatInt(have0, 10),
		"amount1", strconv.FormatInt(have1, 10),
		"soldToken", soldToken,
		"sold", strconv.FormatInt(sold, 10),
		"tickLower", strconv.Itoa(int(plan.NewLower)),
		"tickUpper", strconv.Itoa(int(plan.NewUpper)),
		"liquidity", liquidity,
		"used0", used0Str,
		"used1", used1Str,
		"refund0", strconv.FormatInt(refund0, 10),
		"refund1", strconv.FormatInt(refund1, 10),
	)

	return newID, liquidity, refund0, refund1
}

// MakeRebalancePlan works out a Rebalance of positionId into ±rangeBps
// around the current price without moving anything. The swap is estimated
// from the principal; uncollected fees are added at execution.
func MakeRebalancePlan(positionId uint64, rangeBps int64) RebalancePlan {
	if rangeBps < 0 {
		panic("funnel: rangeBps must not be negative")
	}
	owner, err := position.GetPositionOwner(positionId)
	checkErr(err)
	poolPath, err := position.GetPositionPoolKey(positionId)
	checkErr(err)
	liquidity, err := position.GetPositionLiquidity(positionId)
	checkErr(err)
	if liquidity == "" || liquidity == "0" {
		panic(ufmt.Sprintf("funnel: position #%d has no liquidity", positionId))
	}
	oldLower, oldUpper, err := position.GetPositionTicks(positionId)
	checkErr(err)
	token0, token1, fee := splitPoolPath(poolPath)
	mustToken(token0)
	mustToken(token1)

	tick, err := pool.GetSlot0Tick(poolPath)
	checkErr(err)
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(poolPath)
	checkErr(err)
	spacing, err := pool.GetFeeAmountTickSpacing(fee)
	checkErr(err)
	sqrtP := u256.MustFromDecimal(sqrtStr)

	newLower, newUpper := zapmath.RangeTicks(tick, spacing, uint64(rangeBps))
	amt0, amt1 := principal(sqrtP, oldLower, oldUpper, liquidity)
	feePips := uint64(fee) + router.GetSwapFee()*100
	amount, zeroForOne := zapmath.SwapAmountPair(
		sqrtP,
		gnsmath.TickMathGetSqrtRatioAtTick(newLower),
		gnsmath.TickMathGetSqrtRatioAtTick(newUpper),
		amt0,
		amt1,
		feePips,
	)
	quoted := int64(0)
	if amount > 0 {
		quoted = zapmath.QuoteOut(sqrtP, amount, zeroForOne, feePips)
	}

	return RebalancePlan{
		PositionID:   positionId,
		Owner:        owner,
		Approved:     isApproved(owner, positionId),
		PoolPath:     poolPath,
		Token0:       token0,
		Token1:       token1,
		Fee:          fee,
		OldLower:     oldLower,
		OldUpper:     oldUpper,
		InRange:      oldLower <= tick && tick < oldUpper,
		CurrentTick:  tick,
		SqrtPriceX96: sqrtStr,
		Liquidity:    liquidity,
		Amount0:      amt0,
		Amount1:      amt1,
		NewLower:     newLower,
		NewUpper:     newUpper,
		FeePips:      feePips,
		SwapAmount:   amount,
		ZeroForOne:   zeroForOne,
		QuotedOut:    quoted,
	}
}
