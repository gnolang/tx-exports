package imara

import (
	"chain"
	"chain/runtime"
	"math/bits"

	"gno.land/p/nt/avl/v0"
)

const spPrecision uint64 = 1000000000000000000
const spScaleFactor uint64 = 1000000000

// S is collateral per deposit weighted by P. Prior epoch/scale sums remain
// available to old snapshots; neither AVL tree is exposed outside this realm.
var (
	spP                       uint64 = spPrecision
	spEpoch                   uint64
	spScale                   uint64
	spTotal                   uint64
	spCollateral              uint64
	unallocatedRedemptionFees uint64
	spSums                    avl.Tree
	spDepositors              avl.Tree
)

func UnallocatedRedemptionFees() uint64 { return unallocatedRedemptionFees }

type spSnapshot struct {
	Deposit uint64
	P       uint64
	S       spSum128
	Epoch   uint64
	Scale   uint64
}

func sumKey(epoch, scale uint64) string { return u(epoch) + ":" + u(scale) }
func spSum(epoch, scale uint64) spSum128 {
	v := spSums.Get(sumKey(epoch, scale))
	if v == nil {
		return spSum128{}
	}
	return v.(spSum128)
}

func depositor(who address) spSnapshot {
	v := spDepositors.Get(string(who))
	if v == nil {
		return spSnapshot{}
	}
	return v.(spSnapshot)
}

// Quotient and low-word subtraction recover the exact remainder without a
// second product/division. All quotients go through mathx-backed mulDiv.
func productRemainder(a, b, d, quotient uint64) uint64 {
	_, lo := bits.Mul64(a, b)
	_, used := bits.Mul64(quotient, d)
	return lo - used
}

// floor(a*b/d/scale), including when the intermediate a*b/d would overflow.
func mulDivScaled(a, b, d, scale uint64) uint64 {
	if d == 0 || scale == 0 {
		panic(ErrMath)
	}
	q, r := a/d, a%d
	base := mulDiv(q, b, scale)
	remainder := productRemainder(q, b, scale, base)
	tail := mulDiv(r, b, d)
	return add(base, add(remainder, tail)/scale)
}

func scaledEntitlement(deposit, value, p, scales uint64) uint64 {
	if scales == 0 {
		return mulDiv(deposit, value, p)
	}
	if scales == 1 {
		return mulDivScaled(deposit, value, p, spScaleFactor)
	}
	if scales == 2 {
		return mulDivScaled(deposit, value, p, spPrecision)
	}
	if scales == 3 {
		return mulDivScaled(deposit, value, p, spPrecision) / spScaleFactor
	}
	return 0
}

func compounded(s spSnapshot, p, epoch, scale uint64) uint64 {
	if s.Deposit == 0 || s.Epoch != epoch || scale < s.Scale {
		return 0
	}
	return scaledEntitlement(s.Deposit, p, s.P, scale-s.Scale)
}

func pendingGain(s spSnapshot) uint64 {
	if s.Deposit == 0 {
		return 0
	}
	gain := sumEntitlement(s.Deposit, sumSubtract(spSum(s.Epoch, s.Scale), s.S), s.P, 0)
	for i := uint64(1); i <= 5; i++ {
		gain = add(gain, sumEntitlement(s.Deposit, spSum(s.Epoch, s.Scale+i), s.P, i))
	}
	return gain
}

func SPDepositOf(who address) uint64 { return compounded(depositor(who), spP, spEpoch, spScale) }
func SPGainOf(who address) uint64    { return pendingGain(depositor(who)) }
func SPTotals() (deposits, collateral, epoch, scale, product uint64) {
	return spTotal, spCollateral, spEpoch, spScale, spP
}

func snapshot(who address, amount uint64) {
	if amount == 0 {
		spDepositors.Remove(string(who))
		return
	}
	spDepositors.Set(string(who), spSnapshot{amount, spP, spSum(spEpoch, spScale), spEpoch, spScale})
}

// Rounding remainders stay in the pool; new deposits do not receive past S.
func distributeSP(collateral uint64) {
	if collateral == 0 {
		return
	}
	if spTotal == 0 {
		unallocatedRedemptionFees = add(unallocatedRedemptionFees, collateral)
		return
	}
	delta := weightedSum(collateral, spP, spTotal)
	next := sumAdd(spSum(spEpoch, spScale), delta)
	spSums.Set(sumKey(spEpoch, spScale), next)
	spCollateral = add(spCollateral, collateral)
}

func addSum(a, b uint64) (uint64, bool) {
	if b > (1<<64-1)-a {
		return 0, false
	}
	return a + b, true
}

// Product loss is rounded down, so a snapshot never overstates principal.
func offsetProduct(p, total, debt uint64) (uint64, uint64) {
	if debt > total || total == 0 {
		panic(ErrSPInsufficient)
	}
	if debt == total {
		return spPrecision, 0
	}
	next := mulDiv(p, total-debt, total)
	remainder := productRemainder(p, total-debt, total, next)
	scales := uint64(0)
	for i := 0; i < 3 && next < spScaleFactor; i++ {
		tail := mulDiv(remainder, spScaleFactor, total)
		next = add(mulDiv(next, spScaleFactor, 1), tail)
		remainder = productRemainder(remainder, spScaleFactor, total, tail)
		scales++
	}
	if next < spScaleFactor {
		panic(ErrMath)
	}
	return next, scales
}

func offsetSP(cur realm, debt, collateral uint64) {
	p, scales := offsetProduct(spP, spTotal, debt)
	distributeSP(collateral)
	spTotal -= debt
	burn(cur, spAddress, debt)
	if spTotal == 0 {
		spEpoch++
		spScale = 0
		spP = spPrecision
	} else {
		spP = p
		spScale += scales
	}
}

func spEvent(name string, who address, amount, gain uint64) {
	chain.Emit(name, "owner", string(who), "amount", u(amount), "gain_ugnot", u(gain), "total", u(spTotal), "epoch", u(spEpoch), "scale", u(spScale), "P", u(spP))
}

func DepositSP(cur realm, amount uint64) {
	noSend(cur)
	positive(amount)
	who := cur.Previous().Address()
	requireIMD(who, amount)
	deposit, gain := SPDepositOf(who), SPGainOf(who)
	next := add(deposit, amount)
	total := add(spTotal, amount)
	if gain > spCollateral {
		panic(ErrMath)
	}
	snapshot(who, next)
	spTotal = total
	spCollateral -= gain
	moveIMD(cur, who, spAddress, amount)
	spEvent("sp_deposit", who, amount, gain)
	sendGNOT(cur, who, gain)
}

// liquidationWaiting reports whether the riskiest trove can be liquidated now.
// While it can, deposits stay put so that nobody leaves just before a loss
// and pushes it onto the depositors who stayed. With no price, or when the
// only unsafe trove cannot be liquidated yet, deposits are never locked.
//
// It looks at the lower of the published price and the posters' fresh value:
// in a fast fall the published price lags, but the loss is already known.
func liquidationWaiting() bool {
	price, ok := lowerPrice()
	if !ok || troveIndex.Size() == 0 {
		return false
	}
	_, value := troveIndex.GetByIndex(0)
	t := GetTrove(value.(address))
	if icr(t.Collateral, t.Debt, price) >= mcrBps {
		return false
	}
	return !(spTotal < t.Debt && troves.Size() == 1)
}

// SPStaleHoldBlocks: while the price is unavailable and loans exist, pool
// deposits stay in for up to about 24 hours (Kene, 28 Dec 2026), so the pool
// cannot empty just before liquidations restart. Claiming GNOT gains is never held.
const SPStaleHoldBlocks int64 = 24 * BlocksPerHour

func spStaleHold() bool {
	if troves.Size() == 0 {
		return false
	}
	if _, ok, _ := OraclePrice(); ok {
		return false
	}
	since := priceSource.UnavailableSince()
	return since > 0 && runtime.ChainHeight()-since < SPStaleHoldBlocks
}

func WithdrawSP(cur realm, amount uint64) uint64 {
	noSend(cur)
	positive(amount)
	if liquidationWaiting() {
		panic(ErrPendingLiquidation)
	}
	if spStaleHold() {
		panic(ErrPriceStale)
	}
	who := cur.Previous().Address()
	deposit, gain := SPDepositOf(who), SPGainOf(who)
	if amount > deposit {
		amount = deposit
	}
	if amount == 0 && gain == 0 {
		panic(ErrAmountZero)
	}
	if amount > spTotal || gain > spCollateral {
		panic(ErrMath)
	}
	snapshot(who, deposit-amount)
	spTotal -= amount
	spCollateral -= gain
	moveIMD(cur, spAddress, who, amount)
	spEvent("sp_withdraw", who, amount, gain)
	sendGNOT(cur, who, gain)
	return amount
}

func ClaimSPGains(cur realm) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	deposit, gain := SPDepositOf(who), SPGainOf(who)
	if gain == 0 {
		panic(ErrAmountZero)
	}
	if gain > spCollateral {
		panic(ErrMath)
	}
	snapshot(who, deposit)
	spCollateral -= gain
	spEvent("sp_claim", who, 0, gain)
	sendGNOT(cur, who, gain)
	return gain
}
