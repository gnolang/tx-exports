package funnel

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/ufmt/v0"

	gnsmath "gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"

	zapmath "gno.land/p/g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8/zapmath/v3"
)

// Compound collects the swap fees a position has earned and adds them back
// into the same position, in one transaction: no new NFT, same range.
//
// Without it the owner signs a fee collection, a swap to the range's ratio,
// two pool approvals and an IncreaseLiquidity. Before calling, the caller
// approves Funnel for the position NFT, as for ZapOut and Rebalance. Funnel
// holds the NFT only inside this call and hands it straight back; what the
// position cannot take is refunded.
//
// refTick, slippageBps and deadline work as for ZapIn.
// Returns the liquidity added and the two refunds.
func Compound(
	cur realm,
	positionId uint64,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (string, int64, int64) {
	return grow(cur, positionId, "", 0, refTick, slippageBps, deadline)
}

// AddTo zaps amountIn of one token into an existing position the caller
// owns, together with the fees it has earned, in one transaction. tokenIn
// must be one of the pool's two tokens; Funnel swaps the share the range
// needs in the other token. The caller approves Funnel for tokenIn (as for
// ZapIn) and for the position NFT (as for Compound).
// Returns the liquidity added and the two refunds.
func AddTo(
	cur realm,
	positionId uint64,
	tokenIn string,
	amountIn int64,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (string, int64, int64) {
	if amountIn <= 0 {
		panic("funnel: amountIn must be positive")
	}
	return grow(cur, positionId, tokenIn, amountIn, refTick, slippageBps, deadline)
}

// grow is Compound with an optional extra deposit of one pool token.
func grow(
	cur realm,
	positionId uint64,
	tokenIn string,
	amountIn int64,
	refTick int32,
	slippageBps int64,
	deadline int64,
) (string, int64, int64) {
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

	plan := MakeCompoundPlan(positionId)
	if plan.Owner != caller {
		panic(ufmt.Sprintf("funnel: position #%d is owned by %s, not the caller (a staked position must be unstaked first)", positionId, plan.Owner.String()))
	}
	if !plan.Approved {
		panic(ufmt.Sprintf("funnel: approve Funnel (%s) for position NFT #%d first: gnft.Approve", self.String(), positionId))
	}
	if zapmath.AbsDiff(plan.CurrentTick, refTick) > slippageBps {
		panic(ufmt.Sprintf("funnel: pool moved from tick %d to %d, beyond %d bps", refTick, plan.CurrentTick, slippageBps))
	}
	if amountIn > 0 && tokenIn != plan.Token0 && tokenIn != plan.Token1 {
		panic("funnel: tokenIn must be one of the position's two tokens")
	}

	tok0 := mustToken(plan.Token0)
	tok1 := mustToken(plan.Token1)
	start0 := tok0.BalanceOf(self)
	start1 := tok1.BalanceOf(self)

	// 1. Pull the extra deposit, if any.
	if amountIn > 0 {
		checkErr(mustToken(tokenIn).RealmTeller(0, cur).TransferFrom(0, cur, caller, self, amountIn))
	}

	// 2. Take the NFT and collect its fees: the pool pays them to the owner.
	tid := tokenID(positionId)
	checkErr(gnft.TransferFrom(cross(cur), caller, self, tid))
	position.CollectFee(cross(cur), positionId)

	have0 := tok0.BalanceOf(self) - start0
	have1 := tok1.BalanceOf(self) - start1
	if have0 < 0 || have1 < 0 {
		panic("funnel: balance went down during compound")
	}
	if have0 == 0 && have1 == 0 {
		panic(ufmt.Sprintf("funnel: position #%d has no fees to compound yet", positionId))
	}
	fees0, fees1 := have0, have1
	if amountIn > 0 {
		if tokenIn == plan.Token0 {
			fees0 -= amountIn
		} else {
			fees1 -= amountIn
		}
	}

	// 3. Swap into the range's ratio at the current price.
	amount, zeroForOne := zapmath.SwapAmountPair(
		u256.MustFromDecimal(plan.SqrtPriceX96),
		gnsmath.TickMathGetSqrtRatioAtTick(plan.TickLower),
		gnsmath.TickMathGetSqrtRatioAtTick(plan.TickUpper),
		have0,
		have1,
		plan.FeePips,
	)
	sold := int64(0)
	soldToken := plan.Token1
	buyToken := plan.Token0
	if zeroForOne {
		soldToken, buyToken = plan.Token0, plan.Token1
	}
	if amount > 0 {
		quote := quoteAtTick(refTick, amount, zeroForOne, plan.FeePips)
		if minimum := zapmath.ApplySlippage(quote, uint64(slippageBps)); minimum > 0 {
			swap(cur, soldToken, buyToken, plan.Fee, amount, minimum, deadline)
			sold = amount
		}
	}

	// 4. Add everything to the same position, then hand the NFT back.
	add0 := tok0.BalanceOf(self) - start0
	add1 := tok1.BalanceOf(self) - start1
	min0, min1 := mintLimits(poolPriceNow(plan.PoolPath), plan.TickLower, plan.TickUpper, add0, add1, slippageBps)
	liquidity, used0, used1 := "0", "0", "0"
	if min0 != 0 || min1 != 0 {
		approve(cur, plan.Token0, poolAddr, add0)
		approve(cur, plan.Token1, poolAddr, add1)
		_, liquidity, used0, used1, _ = position.IncreaseLiquidity(
			cross(cur), positionId, i64(add0), i64(add1), i64(min0), i64(min1), deadline)
		checkFill(liquidity, used0, used1, min0, min1, add0, add1)
		approve(cur, plan.Token0, poolAddr, 0)
		approve(cur, plan.Token1, poolAddr, 0)
	} else if amountIn != 0 || sold != 0 {
		panic("funnel: amount too small to add liquidity")
	}
	// Unswappable fee dust with no viable LP is paid back to its owner.
	checkErr(gnft.TransferFrom(cross(cur), self, caller, tid))

	refund0 := tok0.BalanceOf(self) - start0
	refund1 := tok1.BalanceOf(self) - start1
	if refund0 > 0 {
		checkErr(tok0.RealmTeller(0, cur).Transfer(0, cur, caller, refund0))
	}
	if refund1 > 0 {
		checkErr(tok1.RealmTeller(0, cur).Transfer(0, cur, caller, refund1))
	}
	verifySettlement(caller, positionId, start0, start1, tok0.BalanceOf(self), tok1.BalanceOf(self))
	trackPosition(caller, positionId)

	kind := "compound"
	if liquidity == "0" {
		kind = "dust"
	}
	if amountIn > 0 {
		kind = "add"
	}
	record(ZapRecord{
		Kind:       kind,
		Height:     runtime.ChainHeight(),
		User:       caller,
		PoolPath:   plan.PoolPath,
		TokenIn:    tokenIn,
		AmountIn:   amountIn,
		Swapped:    sold,
		PositionID: positionId,
		FromID:     positionId,
		TickLower:  plan.TickLower,
		TickUpper:  plan.TickUpper,
		Used0:      mustParseInt(used0),
		Used1:      mustParseInt(used1),
		Refund0:    refund0,
		Refund1:    refund1,
		Fees0:      fees0,
		Fees1:      fees1,
	})

	event := "Compound"
	if kind == "dust" {
		event = "FeesReturned"
	}
	chain.Emit(
		event,
		"user", caller.String(),
		"poolPath", plan.PoolPath,
		"positionId", strconv.FormatUint(positionId, 10),
		"fees0", strconv.FormatInt(fees0, 10),
		"fees1", strconv.FormatInt(fees1, 10),
		"tokenIn", tokenIn,
		"amountIn", strconv.FormatInt(amountIn, 10),
		"soldToken", soldToken,
		"sold", strconv.FormatInt(sold, 10),
		"liquidity", liquidity,
		"used0", used0,
		"used1", used1,
		"refund0", strconv.FormatInt(refund0, 10),
		"refund1", strconv.FormatInt(refund1, 10),
	)

	return liquidity, refund0, refund1
}

// CompoundPlan is the state a Compound or AddTo works against.
type CompoundPlan struct {
	PositionID   uint64
	Owner        address
	Approved     bool
	PoolPath     string
	Token0       string
	Token1       string
	Fee          uint32
	TickLower    int32
	TickUpper    int32
	InRange      bool
	CurrentTick  int32
	SqrtPriceX96 string
	Liquidity    string
	FeePips      uint64
}

// MakeCompoundPlan reads positionId and its pool without moving anything.
func MakeCompoundPlan(positionId uint64) CompoundPlan {
	p, err := compoundPlan(positionId)
	checkErr(err)
	return p
}

// compoundPlan returns errors instead of panicking, so render code can use it
// without a recover.
func compoundPlan(positionId uint64) (CompoundPlan, error) {
	owner, err := position.GetPositionOwner(positionId)
	if err != nil {
		return CompoundPlan{}, err
	}
	poolPath, err := position.GetPositionPoolKey(positionId)
	if err != nil {
		return CompoundPlan{}, err
	}
	liquidity, err := position.GetPositionLiquidity(positionId)
	if err != nil {
		return CompoundPlan{}, err
	}
	if liquidity == "" || liquidity == "0" {
		return CompoundPlan{}, ufmt.Errorf("funnel: position #%d has no liquidity", positionId)
	}
	lower, upper, err := position.GetPositionTicks(positionId)
	if err != nil {
		return CompoundPlan{}, err
	}
	token0, token1, fee := splitPoolPath(poolPath)
	tick, err := pool.GetSlot0Tick(poolPath)
	if err != nil {
		return CompoundPlan{}, err
	}
	sqrtStr, err := pool.GetSlot0SqrtPriceX96(poolPath)
	if err != nil {
		return CompoundPlan{}, err
	}
	return CompoundPlan{
		PositionID:   positionId,
		Owner:        owner,
		Approved:     isApproved(owner, positionId),
		PoolPath:     poolPath,
		Token0:       token0,
		Token1:       token1,
		Fee:          fee,
		TickLower:    lower,
		TickUpper:    upper,
		InRange:      lower <= tick && tick < upper,
		CurrentTick:  tick,
		SqrtPriceX96: sqrtStr,
		Liquidity:    liquidity,
		FeePips:      uint64(fee) + router.GetSwapFee()*100,
	}, nil
}
