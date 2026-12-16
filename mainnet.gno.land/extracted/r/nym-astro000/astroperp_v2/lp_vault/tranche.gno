package lp_vault

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/fp"
	"gno.land/p/nym-astro000/astroperp_v2/ledger"
	"gno.land/p/nym-astro000/astroperp_v2/math"
	"gno.land/p/nym-astro000/astroperp_v2/types"
)

func recordSeniorDepositTime(addr address, ts int64) {
	if !addr.IsValid() || ts <= 0 {
		return
	}
	if alpSenior.BalanceOf(addr) == 0 {
		lastDepositAtSenior.Remove(addr.String())
		return
	}
	if prevRaw := lastDepositAtSenior.Get(addr.String()); prevRaw != nil {
		if prevRaw.(int64) >= ts {
			return
		}
	}
	lastDepositAtSenior.Set(addr.String(), ts)
}

func assertSeniorTransferCooldownElapsed(from address) {
	if seniorWithdrawCooldownSec <= 0 {
		return
	}
	if v := lastDepositAtSenior.Get(from.String()); v != nil {
		if time.Now().Unix() < v.(int64)+seniorWithdrawCooldownSec {
			panic(ErrCooldownActive)
		}
	}
}

func activeTranches() (hasSenior, hasJunior bool) {
	return alpSenior.TotalSupply() > 0, alp.TotalSupply() > 0
}

func sweepEmptyTranches() {
	if juniorPoolAusdc == 0 && alp.TotalSupply() == int64(DeadLPShares) && alp.BalanceOf(DeadLPAddress) == int64(DeadLPShares) {
		checkErr(alp.Burn(DeadLPAddress, int64(DeadLPShares)))
	}
	if seniorPoolAusdc == 0 && alpSenior.TotalSupply() == int64(DeadLPShares) && alpSenior.BalanceOf(DeadLPAddress) == int64(DeadLPShares) {
		checkErr(alpSenior.Burn(DeadLPAddress, int64(DeadLPShares)))
	}
	hasSenior, hasJunior := activeTranches()
	if !hasSenior {
		seniorDeficitAusdc = 0
		if seniorPoolAusdc > 0 {
			rem := seniorPoolAusdc
			seniorPoolAusdc = 0
			if hasJunior {
				juniorPoolAusdc += rem
			} else {
				lpPoolAusdc -= rem
				insuranceAusdc += rem
			}
		}
	}
	if !hasJunior {
		juniorPnLDeficitAusdc = 0
		if juniorPoolAusdc > 0 {
			rem := juniorPoolAusdc
			juniorPoolAusdc = 0
			if hasSenior {
				seniorPoolAusdc += rem
			} else {
				lpPoolAusdc -= rem
				insuranceAusdc += rem
			}
		}
	}
}

func creditLPWithShare(amount, seniorShareBps uint64) {
	if amount == 0 {
		return
	}
	hasSenior, hasJunior := activeTranches()
	if !hasSenior && !hasJunior {
		insuranceAusdc += amount
		return
	}
	srAmt, jrAmt := math.SplitTrancheWeighted(amount, seniorPoolAusdc, juniorPoolAusdc, seniorShareBps, minJuniorRatioBps, hasSenior, hasJunior)
	seniorPoolAusdc += srAmt
	juniorPoolAusdc += jrAmt
	lpPoolAusdc += amount
}

func creditLPFee(amount uint64) {
	creditLPWithShare(amount, seniorFeeShareBps)
}

func creditLPPnL(amount uint64) {
	if amount == 0 {
		return
	}
	funded := fundUnpaidClaims(amount)
	amount -= funded
	if amount == 0 {
		return
	}
	hasSenior, hasJunior := activeTranches()
	if !hasSenior {
		seniorDeficitAusdc = 0
	} else if seniorDeficitAusdc > 0 {
		toSr := minU64(amount, seniorDeficitAusdc)
		seniorPoolAusdc += toSr
		lpPoolAusdc += toSr
		seniorDeficitAusdc -= toSr
		amount -= toSr
	}
	if !hasJunior {
		juniorPnLDeficitAusdc = 0
	} else if amount > 0 && juniorPnLDeficitAusdc > 0 {
		toJr := minU64(amount, juniorPnLDeficitAusdc)
		juniorPoolAusdc += toJr
		lpPoolAusdc += toJr
		juniorPnLDeficitAusdc -= toJr
		amount -= toJr
	}
	if amount > 0 {
		creditLPWithShare(amount, seniorPnLGainShareBps)
	}
}

func debitLPJuniorFirst(amount uint64) uint64 {
	if amount == 0 || lpPoolAusdc == 0 {
		return 0
	}
	fromJunior := minU64(amount, juniorPoolAusdc)
	juniorPoolAusdc -= fromJunior
	juniorPnLDeficitAusdc = satAdd64(juniorPnLDeficitAusdc, fromJunior)
	rem := amount - fromJunior
	fromSenior := uint64(0)
	if rem > 0 {
		fromSenior = minU64(rem, seniorPoolAusdc)
		seniorPoolAusdc -= fromSenior
		seniorDeficitAusdc = satAdd64(seniorDeficitAusdc, fromSenior)
	}
	total := fromJunior + fromSenior
	lpPoolAusdc -= total
	return total
}

// debitLPFeeOrDivert debits Junior-first for protocol fee splits or loss-rebate funding
// diversions without inflating PnL deficit watermarks.
func debitLPFeeOrDivert(amount uint64) uint64 {
	if amount == 0 || lpPoolAusdc == 0 {
		return 0
	}
	fromJunior := minU64(amount, juniorPoolAusdc)
	juniorPoolAusdc -= fromJunior
	rem := amount - fromJunior
	fromSenior := uint64(0)
	if rem > 0 {
		fromSenior = minU64(rem, seniorPoolAusdc)
		seniorPoolAusdc -= fromSenior
	}
	total := fromJunior + fromSenior
	lpPoolAusdc -= total
	return total
}

func estimateLPFeeSplit(fee uint64, hasSenior, hasJunior bool) (srFee, jrFee uint64) {
	if fee == 0 {
		return 0, 0
	}
	ins, ok1 := fp.MulDiv64Floor(fee, insuranceShareBps, fp.BpsScale)
	prot, ok2 := fp.MulDiv64Floor(fee, protocolFeeShareBps, fp.BpsScale)
	reb, ok3 := fp.MulDiv64Floor(fee, lossRebateShareBps, fp.BpsScale)
	if !ok1 || !ok2 || !ok3 || ins+prot+reb > fee {
		panic(ErrInvalidAmount)
	}
	lpFee := fee - ins - prot - reb
	return math.SplitTrancheWeighted(lpFee, seniorPoolAusdc, juniorPoolAusdc, seniorFeeShareBps, minJuniorRatioBps, hasSenior, hasJunior)
}

func juniorRatioSatisfied(juniorAmt, seniorAmt uint64) bool {
	if minJuniorRatioBps == 0 || seniorAmt == 0 {
		return true
	}
	total, ov := (types_v2.U128{Lo: juniorAmt}).Add(types_v2.U128{Lo: seniorAmt})
	if ov || total.Hi != 0 {
		return false
	}
	lhs := types_v2.Mul64(juniorAmt, fp.BpsScale)
	rhs := types_v2.Mul64(total.Lo, minJuniorRatioBps)
	return lhs.Cmp(rhs) >= 0
}

func validateTrancheConfig(srFeeShareBps, srPnLGainShareBps, minJrRatioBps uint64, srCooldownSec int64) {
	if srFeeShareBps > fp.BpsScale || srPnLGainShareBps > fp.BpsScale ||
		minJrRatioBps > 9000 || srCooldownSec < 0 || srCooldownSec > MaxWithdrawCooldownSec {
		panic(ErrInvalidConfig)
	}
}

func applyTrancheConfig(srFeeShareBps, srPnLGainShareBps, minJrRatioBps uint64, srCooldownSec int64) {
	seniorFeeShareBps = srFeeShareBps
	seniorPnLGainShareBps = srPnLGainShareBps
	minJuniorRatioBps = minJrRatioBps
	seniorWithdrawCooldownSec = srCooldownSec
	chain.Emit(
		"TrancheConfigUpdated",
		"senior_fee_share_bps", strconv.FormatUint(srFeeShareBps, 10),
		"senior_pnl_gain_share_bps", strconv.FormatUint(srPnLGainShareBps, 10),
		"min_junior_ratio_bps", strconv.FormatUint(minJrRatioBps, 10),
		"senior_withdraw_cooldown_sec", strconv.FormatInt(srCooldownSec, 10),
	)
}

// SetTrancheConfig configures ALP-Senior/ALP-Junior yield splits, minimum junior buffer ratio, and senior cooldown.
func SetTrancheConfig(
	cur realm,
	srFeeShareBps uint64,
	srPnLGainShareBps uint64,
	minJrRatioBps uint64,
	srCooldownSec int64,
) {
	assertAdmin(cur)
	assertNoTimelockRequired()
	validateTrancheConfig(srFeeShareBps, srPnLGainShareBps, minJrRatioBps, srCooldownSec)
	applyTrancheConfig(srFeeShareBps, srPnLGainShareBps, minJrRatioBps, srCooldownSec)
}

// --- Senior Tranche (sALP) GRC20 Token Surface ---

func SeniorGetName() string               { return alpSenior.Name() }
func SeniorGetSymbol() string             { return alpSenior.Symbol() }
func SeniorGetDecimals() int              { return alpSenior.Decimals() }
func SeniorTotalSupply() int64            { return alpSenior.TotalSupply() }
func SeniorBalanceOf(owner address) int64 { return alpSenior.BalanceOf(owner) }
func SeniorAllowance(o, s address) int64  { return alpSenior.Allowance(o, s) }

func SeniorTransfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	if amount > 0 {
		assertSeniorTransferCooldownElapsed(from)
	}
	checkErr(alpSenior.Transfer(from, to, amount))
	if alpSenior.BalanceOf(from) == 0 && escrowedLPSharesOf(from, true) == 0 {
		lastDepositAtSenior.Remove(from.String())
	}
}

func SeniorApprove(cur realm, spender address, amount int64) {
	checkErr(alpSenior.Approve(cur.Previous().Address(), spender, amount))
}

func SeniorTransferFrom(cur realm, from, to address, amount int64) {
	if amount > 0 {
		assertSeniorTransferCooldownElapsed(from)
	}
	checkErr(alpSenior.TransferFrom(cur.Previous().Address(), from, to, amount))
	if alpSenior.BalanceOf(from) == 0 && escrowedLPSharesOf(from, true) == 0 {
		lastDepositAtSenior.Remove(from.String())
	}
}

func SeniorLastDepositTime(addr address) int64 {
	if !addr.IsValid() {
		return 0
	}
	v := lastDepositAtSenior.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// --- Tranche State Queries ---

func SeniorPoolAusdc() uint64           { return seniorPoolAusdc }
func JuniorPoolAusdc() uint64           { return juniorPoolAusdc }
func SeniorDeficitAusdc() uint64        { return seniorDeficitAusdc }
func JuniorPnLDeficitAusdc() uint64     { return juniorPnLDeficitAusdc }
func SeniorFeeShareBps() uint64         { return seniorFeeShareBps }
func SeniorPnLGainShareBps() uint64     { return seniorPnLGainShareBps }
func MinJuniorRatioBps() uint64         { return minJuniorRatioBps }
func SeniorWithdrawCooldownSec() int64  { return seniorWithdrawCooldownSec }

// TrancheEquitiesUSD computes live Senior and Junior tranche equities in 1e8 USD precision.
func TrancheEquitiesUSD(netTraderUPnLUSD types_v2.I128) (seniorEqUSD, juniorEqUSD uint64) {
	srUSD, ok1 := fp.Tokens6ToUsd8(seniorPoolAusdc)
	jrUSD, ok2 := fp.Tokens6ToUsd8(juniorPoolAusdc)
	srDefUSD, ok3 := fp.Tokens6ToUsd8(seniorDeficitAusdc)
	jrDefUSD, ok4 := fp.Tokens6ToUsd8(juniorPnLDeficitAusdc)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return 0, 0
	}
	hasSenior, hasJunior := activeTranches()
	return math.ComputeTrancheEquitiesWithDeficitsUSD(
		srUSD,
		jrUSD,
		srDefUSD,
		jrDefUSD,
		netTraderUPnLUSD,
		seniorPnLGainShareBps,
		minJuniorRatioBps,
		hasSenior,
		hasJunior,
	)
}

// --- Engine-Only Tranche Mint / Burn ---

func MintLPTranche(cur realm, provider address, tranche string, amountAusdc uint64, netTraderUPnLUSD types_v2.I128) uint64 {
	assertEngine(cur)
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	return mintLPInternal(cur, provider, norm, amountAusdc, 0, netTraderUPnLUSD, false)
}

func BurnLPTranche(
	cur realm,
	provider address,
	tranche string,
	shares uint64,
	minOutAusdc uint64,
	netTraderUPnLUSD types_v2.I128,
	totalReservedUSD uint64,
) uint64 {
	assertEngine(cur)
	if totalUnpaidClaimsAusdc > claimableAusdc {
		panic(ErrUnpaidClaimsPending)
	}
	norm := types.NormalizeTranche(tranche)
	if norm == "" {
		panic(ErrInvalidTranche)
	}
	return burnLPInternal(cur, provider, norm, shares, minOutAusdc, netTraderUPnLUSD, totalReservedUSD, false)
}

func mintLPInternal(
	cur realm,
	provider address,
	tranche string,
	amountAusdc uint64,
	minSharesOut uint64,
	netTraderUPnLUSD types_v2.I128,
	fromEscrow bool,
) uint64 {
	if paused || closeOnly {
		panic(ErrPaused)
	}
	if !provider.IsValid() || amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	if fromEscrow && pendingLPDepositAusdc < amountAusdc {
		panic(ErrInsufficientPend)
	}

	isSenior := tranche == types.TrancheSenior
	targetLedger := alp
	if isSenior {
		targetLedger = alpSenior
	}

	const maxInt64U64 = uint64(0x7fffffffffffffff)

	syncRebalanceVesting()
	sweepEmptyTranches()
	srEqUSD, jrEqUSD := TrancheEquitiesUSD(netTraderUPnLUSD)
	trancheEqUSD := jrEqUSD
	if isSenior {
		trancheEqUSD = srEqUSD
	}
	trancheEqAusdc := fp.Usd8ToTokens6Floor(trancheEqUSD)
	totalShares := uint64(targetLedger.TotalSupply())

	var fee uint64
	if totalShares > 0 && lpFeeBps > 0 {
		var ok bool
		fee, ok = fp.MulDiv64Ceil(amountAusdc, lpFeeBps, fp.BpsScale)
		if !ok || fee >= amountAusdc {
			panic(ErrInvalidAmount)
		}
	}
	netDeposit := amountAusdc - fee
	if netDeposit > maxInt64U64 || amountAusdc > maxInt64U64 {
		panic(ErrInvalidAmount)
	}
	if totalShares == 0 && netDeposit < MinInitialLPDepositAusdc {
		panic(ErrInitialDepositTooSmall)
	}
	shares, ok := math.CalcMintShares(netDeposit, trancheEqAusdc, totalShares)
	if !ok || shares == 0 {
		panic(ErrInsufficientPool)
	}
	userShares := shares
	deadShares := uint64(0)
	if totalShares == 0 {
		if shares <= DeadLPShares {
			panic(ErrInitialDepositTooSmall)
		}
		deadShares = DeadLPShares
		userShares = shares - DeadLPShares
	}
	if shares > maxInt64U64 || totalShares > maxInt64U64-shares {
		panic(ErrInvalidAmount)
	}
	if userShares < minSharesOut {
		panic(ErrSlippageExceeded)
	}

	if isSenior {
		_, hasJunior := activeTranches()
		estSrFee, estJrFee := estimateLPFeeSplit(fee, true, hasJunior)
		jrBase := minU64(juniorPoolAusdc, fp.Usd8ToTokens6Floor(jrEqUSD))
		srBase := minU64(seniorPoolAusdc, fp.Usd8ToTokens6Floor(srEqUSD))
		jrPost, ok1 := addU64(jrBase, estJrFee)
		srMid, ok2 := addU64(srBase, estSrFee)
		srPost, ok3 := addU64(srMid, netDeposit)
		if !ok1 || !ok2 || !ok3 || !juniorRatioSatisfied(jrPost, srPost) {
			panic(ErrJuniorRatioBreached)
		}
	}

	// Checks-Effects-Interactions: execute token/ledger calls before mutating pool buckets so
	// any panic leaves pendingLPDepositAusdc and tranche pools intact under revive().
	if !fromEscrow {
		stableTransferFrom(cur, provider, selfAddr, int64(amountAusdc))
	}
	if deadShares > 0 {
		checkErr(targetLedger.Mint(DeadLPAddress, int64(deadShares)))
	}
	checkErr(targetLedger.Mint(provider, int64(userShares)))

	if fromEscrow {
		pendingLPDepositAusdc -= amountAusdc
	}
	if isSenior {
		seniorPoolAusdc += netDeposit
		lpPoolAusdc += netDeposit
		recordSeniorDepositTime(provider, time.Now().Unix())
	} else {
		juniorPoolAusdc += netDeposit
		lpPoolAusdc += netDeposit
		recordDepositTime(provider, time.Now().Unix())
	}
	if fee > 0 {
		splitAusdcFee(fee)
	}

	chain.Emit(
		"LPMinted",
		"provider", provider.String(),
		"amount_ausdc", strconv.FormatUint(amountAusdc, 10),
		"shares_alp", strconv.FormatUint(userShares, 10),
		"fee_ausdc", strconv.FormatUint(fee, 10),
		"tranche", tranche,
	)
	return userShares
}

func burnLPInternal(
	cur realm,
	provider address,
	tranche string,
	shares uint64,
	minOutAusdc uint64,
	netTraderUPnLUSD types_v2.I128,
	totalReservedUSD uint64,
	fromEscrow bool,
) uint64 {
	if paused {
		panic(ErrPaused)
	}
	if !provider.IsValid() || shares == 0 || shares > uint64(1<<62) {
		panic(ErrInvalidAmount)
	}

	isSenior := tranche == types.TrancheSenior
	targetLedger := alp
	cooldownSec := withdrawCooldownSec
	if isSenior {
		targetLedger = alpSenior
		cooldownSec = seniorWithdrawCooldownSec
	}

	now := time.Now().Unix()
	if !(closeOnly && totalReservedUSD == 0) && cooldownSec > 0 {
		var depRaw any
		if isSenior {
			depRaw = lastDepositAtSenior.Get(provider.String())
		} else {
			depRaw = lastDepositAt.Get(provider.String())
		}
		if depRaw != nil && now < depRaw.(int64)+cooldownSec {
			panic(ErrCooldownActive)
		}
	}

	holder := provider
	if fromEscrow {
		holder = selfAddr
		if isSenior {
			if pendingLPSharesSenior < shares || escrowedLPSharesOf(provider, true) < shares {
				panic(ErrInsufficientPend)
			}
		} else if pendingLPSharesJunior < shares || escrowedLPSharesOf(provider, false) < shares {
			panic(ErrInsufficientPend)
		}
	}

	const maxInt64U64 = uint64(0x7fffffffffffffff)

	syncRebalanceVesting()
	burnUPnL := netTraderUPnLUSD
	if burnUPnL.IsNeg() {
		burnUPnL = types_v2.I128Zero()
	}
	srEqUSD, jrEqUSD := TrancheEquitiesUSD(burnUPnL)
	trancheEqUSD := jrEqUSD
	tranchePool := juniorPoolAusdc
	if isSenior {
		trancheEqUSD = srEqUSD
		tranchePool = seniorPoolAusdc
	}
	trancheEqAusdc := fp.Usd8ToTokens6Floor(trancheEqUSD)
	totalShares := uint64(targetLedger.TotalSupply())
	if shares > totalShares || shares > maxInt64U64 || targetLedger.BalanceOf(holder) < int64(shares) {
		panic(ErrInsufficientPool)
	}

	grossAusdc, ok := math.CalcBurnPayout(shares, trancheEqAusdc, totalShares)
	if !ok || grossAusdc > tranchePool || grossAusdc > lpPoolAusdc {
		panic(ErrInsufficientPool)
	}
	if grossAusdc == 0 && trancheEqAusdc > 0 {
		panic(ErrInsufficientPool)
	}

	var fee uint64
	if grossAusdc > 0 && lpFeeBps > 0 && !(closeOnly && totalReservedUSD == 0) {
		fee, ok = fp.MulDiv64Ceil(grossAusdc, lpFeeBps, fp.BpsScale)
		if !ok || fee >= grossAusdc {
			panic(ErrInvalidAmount)
		}
	}
	netOut := grossAusdc - fee
	if netOut > maxInt64U64 || fee > maxInt64U64 {
		panic(ErrInvalidAmount)
	}
	if netOut < minOutAusdc {
		panic(ErrSlippageExceeded)
	}

	// Enforce global utilization cap on post-withdrawal total pool equity
	if totalReservedUSD > 0 {
		afterPoolUSD, ok := fp.Tokens6ToUsd8(lpPoolAusdc - grossAusdc)
		if !ok {
			panic(ErrUtilizationCap)
		}
		eqAfter, ok := types_v2.I128FromUint64(afterPoolUSD).Sub(burnUPnL)
		if !ok || !eqAfter.IsPos() || eqAfter.Mag.Hi != 0 {
			panic(ErrUtilizationCap)
		}
		lhs := types_v2.Mul64(totalReservedUSD, fp.BpsScale)
		rhs := types_v2.Mul64(eqAfter.Mag.Lo, maxUtilizationBps)
		if lhs.Cmp(rhs) > 0 {
			panic(ErrUtilizationCap)
		}
	}

	// Anti-rug cushion guard: Junior cannot withdraw below minJuniorRatioBps while Senior has liquidity
	if !isSenior && seniorPoolAusdc > 0 && !(closeOnly && totalReservedUSD == 0) {
		hasSenior, _ := activeTranches()
		estSrFee, estJrFee := estimateLPFeeSplit(fee, hasSenior, totalShares-shares > 0)
		jrBase := minU64(juniorPoolAusdc, fp.Usd8ToTokens6Floor(jrEqUSD))
		srBase := minU64(seniorPoolAusdc, fp.Usd8ToTokens6Floor(srEqUSD))
		if jrBase < grossAusdc {
			panic(ErrJuniorRatioBreached)
		}
		jrPost, ok1 := addU64(jrBase-grossAusdc, estJrFee)
		srPost, ok2 := addU64(srBase, estSrFee)
		if !ok1 || !ok2 || !juniorRatioSatisfied(jrPost, srPost) {
			panic(ErrJuniorRatioBreached)
		}
	}

	// Execute burn & transfers only after all validations pass.
	checkErr(targetLedger.Burn(holder, int64(shares)))
	if fromEscrow {
		subEscrowedLPShares(provider, isSenior, shares)
		if isSenior {
			pendingLPSharesSenior -= shares
		} else {
			pendingLPSharesJunior -= shares
		}
	}
	if targetLedger.BalanceOf(provider) == 0 && escrowedLPSharesOf(provider, isSenior) == 0 {
		if isSenior {
			lastDepositAtSenior.Remove(provider.String())
		} else {
			lastDepositAt.Remove(provider.String())
		}
	}
	if isSenior {
		if seniorDeficitAusdc > 0 {
			if drop, dOk := fp.MulDiv64Floor(seniorDeficitAusdc, shares, totalShares); dOk {
				seniorDeficitAusdc -= drop
			}
		}
		seniorPoolAusdc -= grossAusdc
		lpPoolAusdc -= grossAusdc
	} else {
		if juniorPnLDeficitAusdc > 0 {
			if drop, dOk := fp.MulDiv64Floor(juniorPnLDeficitAusdc, shares, totalShares); dOk {
				juniorPnLDeficitAusdc -= drop
			}
		}
		juniorPoolAusdc -= grossAusdc
		lpPoolAusdc -= grossAusdc
	}
	sweepEmptyTranches()
	if fee > 0 {
		splitAusdcFee(fee)
	}
	if netOut > 0 {
		stableTransfer(cur, provider, int64(netOut))
	}

	chain.Emit(
		"LPBurned",
		"provider", provider.String(),
		"shares_alp", strconv.FormatUint(shares, 10),
		"payout_ausdc", strconv.FormatUint(netOut, 10),
		"fee_ausdc", strconv.FormatUint(fee, 10),
		"tranche", tranche,
	)
	return netOut
}

// Compile-time check that ledger.Ledger is referenced properly.
var _ *ledger.Ledger
