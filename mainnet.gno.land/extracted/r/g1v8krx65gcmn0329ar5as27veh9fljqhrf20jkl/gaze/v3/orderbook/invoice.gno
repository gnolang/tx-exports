package orderbook

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
)

// A level carries its fractional invoice in ten-thousandths of a coin. The
// maker receives ceil(total shares * price / Bps) at an ask, and spends
// floor(total shares * price / Bps) at a bid. Only the difference from what
// has already been paid changes hands. Remainders belong to the current
// cycle, not to a taker, and never move to the next cycle.
//
// For asks the carry is a credit against the next purchase; for bids it is
// the unpaid part of the price. Both start at zero and stay below Bps.
func askInvoice(shares *uint256.Uint, price, credit int64) (*uint256.Uint, int64) {
	n := math.Mul(shares, math.I64(price))
	adjusted := math.Add(n, math.I64(Bps-1-credit))
	return math.Div(adjusted, math.I64(Bps)), Bps - 1 - math.ToInt64(math.Mod(adjusted, math.I64(Bps)))
}

func bidInvoice(shares *uint256.Uint, price, unpaid int64) (*uint256.Uint, int64) {
	n := math.Add(math.Mul(shares, math.I64(price)), math.I64(unpaid))
	return math.Div(n, math.I64(Bps)), math.ToInt64(math.Mod(n, math.I64(Bps)))
}

// askLot takes the largest affordable quantity. Always cap a caller's ceiling
// by the actual book before multiplying. A fill may not transfer free shares.
func askLot(depth, budget *uint256.Uint, price, credit int64) (*uint256.Uint, *uint256.Uint, int64) {
	if budget.IsZero() || depth.IsZero() {
		return zero(), zero(), credit
	}
	cost, next := askInvoice(depth, price, credit)
	if cost.IsZero() {
		return zero(), zero(), credit
	}
	if cost.Lte(budget) {
		return depth.Clone(), cost, next
	}
	// ceil((q*price-credit)/Bps) <= budget iff q*price <= budget*Bps+credit.
	available := math.Add(math.Mul(budget, math.I64(Bps)), math.I64(credit))
	q := math.Div(available, math.I64(price))
	cost, next = askInvoice(q, price, credit)
	return q, cost, next
}

// bidLot stops at the first share that exhausts the available collateral.
// No extra shares may be sold for the same final coin after depletion.
func bidLot(depth, offered *uint256.Uint, price, unpaid int64) (*uint256.Uint, *uint256.Uint, int64) {
	if offered.IsZero() || depth.IsZero() {
		return zero(), zero(), unpaid
	}
	needed := math.Sub(math.Mul(depth, math.I64(Bps)), math.I64(unpaid))
	capacity := math.Div(math.Add(needed, math.I64(price-1)), math.I64(price))
	q := math.Min(offered, capacity)
	paid, next := bidInvoice(q, price, unpaid)
	if paid.IsZero() {
		return zero(), zero(), unpaid
	}
	return q, paid, next
}

// An ask can have inventory but no executable shares: the preceding payment
// already rounded up enough to cover it all. The provider can still withdraw
// or add inventory. No taker receives the remainder free.
func (p *AskPool) executable() bool {
	return p.Account.Inventory.Gt(math.I64(p.Account.Remainder / p.PriceBps))
}

func (p *AskPool) index() {
	markLevel(p.MarketId, p.IsYes, true, p.PriceBps, p.executable())
}

// QuoteFillAsk returns the exact send for this size, or zero when it cannot
// fill. Another fill at this price can change the required payment.
func QuoteFillAsk(marketId string, isYes bool, priceBps, sharesWanted int64) *uint256.Uint {
	q := math.Amount("sharesWanted", sharesWanted)
	p := existingAskPool(marketId, isYes, priceBps)
	if p == nil || q.Gt(p.Account.Inventory) {
		return zero()
	}
	cost, _ := askInvoice(q, priceBps, p.Account.Remainder)
	return cost
}

// QuoteAskLevel previews the shares bought and collateral spent at one level
// of an ask sweep, without advancing its invoice.
func QuoteAskLevel(marketId string, isYes bool, priceBps int64, budget *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	p := existingAskPool(marketId, isYes, priceBps)
	if p == nil {
		return zero(), zero()
	}
	q, cost, _ := askLot(p.Account.Inventory, budget, priceBps, p.Account.Remainder)
	return q, cost
}

// QuoteBidLevel previews the shares sold and collateral received at one level
// of a bid sweep. SellToBid requires the entire requested share amount to fit.
func QuoteBidLevel(marketId string, isYes bool, priceBps int64, offered *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	p := existingBidPool(marketId, isYes, priceBps)
	if p == nil {
		return zero(), zero()
	}
	q, pay, _ := bidLot(p.Account.Inventory, offered, priceBps, p.Account.Remainder)
	return q, pay
}
