package sealed

import (
	"crypto/sha256"
	"encoding/hex"
	"math/bits"
	"math/overflow"
	"sort"
	"strconv"
)

// bidsByPrice sorts highest price first. Equal prices are ordered by
// address only so the iteration is deterministic: equal prices are always
// treated as one group and split pro-rata, so this order never decides who
// gets tokens.
type bidsByPrice []*Bid

func (l bidsByPrice) Len() int { return len(l) }
func (l bidsByPrice) Less(i, j int) bool {
	if l[i].Price != l[j].Price {
		return l[i].Price > l[j].Price
	}
	return l[i].Bidder.String() < l[j].Bidder.String()
}
func (l bidsByPrice) Swap(i, j int) { l[i], l[j] = l[j], l[i] }

// want is how much of the sale a bid can count for: its amount, capped at
// the supply. (v1 let a bid ask for more than exists and so take a bigger
// pro-rata share of a tied level just by over-asking.)
func (a *Auction) want(b *Bid) int64 {
	if b.Amount > a.Supply {
		return a.Supply
	}
	return b.Amount
}

// settle fixes the auction's results. It reads every bid and writes only to
// the auction: a bid's fill is derived later from the stored cut-off.
func (a *Auction) settle(now int64) {
	if a.settled {
		panic("sealed: auction already settled")
	}
	if now < a.RevealEnd {
		panic("sealed: too early to settle, the reveal window closes at " + formatTime(a.RevealEnd))
	}

	var valid bidsByPrice
	var forfeits int64
	a.bids.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Bid)
		switch {
		case !b.Revealed:
			forfeits += forfeitOf(b.Deposit)
		case b.Price >= a.ReservePrice:
			valid = append(valid, b)
		}
		return false
	})
	sort.Sort(valid)

	remaining := a.Supply
	var sold, clearing int64
	for i := 0; i < len(valid) && remaining > 0; {
		// One price level: every bid at this exact price.
		price := valid[i].Price
		j := i
		var demand int64
		for j < len(valid) && valid[j].Price == price {
			demand = mustAdd(demand, a.want(valid[j]))
			j++
		}

		if demand <= remaining {
			// The whole level fits.
			remaining -= demand
			sold += demand
			a.hasFullFill = true
			a.fullFillMin = price
		} else {
			// Supply runs out inside this level: split it pro-rata to the
			// amounts asked, and hand the units lost to rounding down to the
			// largest remainders (see splitLevel). The whole remaining supply
			// is sold.
			a.partialPrice = price
			a.partialSupply = remaining
			a.partialDemand = demand
			a.splitLevel(valid[i:j])
			sold += remaining
			remaining = 0
		}
		clearing = price
		i = j
	}

	raised, ok := overflow.Mul64(clearing, sold)
	if !ok {
		panic("sealed: proceeds overflow")
	}
	a.clearingPrice = clearing
	a.sold = sold
	a.raised = raised
	a.forfeits = forfeits
	a.settled = true

	// No-show forfeits go to the winners, in proportion to tokens won, never
	// to the seller. Whatever is not shared (everything when nobody won,
	// otherwise rounding dust) is burned: it stays in the realm for good.
	var shared int64
	for _, b := range valid {
		shared += a.forfeitShareOf(b)
	}
	a.burned = forfeits - shared
}

// splitLevel allocates partialSupply among the bids of the split level by
// largest remainder: each gets floor(want*supply/demand), then the few units
// lost to rounding go one each to the bids with the largest remainders.
//
// Exact ties in remainder are broken by tieRank, a hash of every revealed
// salt. Salts were fixed inside the commitments before anyone revealed, so
// no bidder can steer it, and neither commit time nor reveal time matters.
// (v1 left these units unsold, which could sell nothing at all when more
// bidders tied than units were left.)
func (a *Auction) splitLevel(level []*Bid) {
	var given int64
	cands := make(candList, 0, len(level))
	seed := a.tieSeed()
	for _, b := range level {
		q, r := mulDivRem(a.want(b), a.partialSupply, a.partialDemand)
		given += q
		cands = append(cands, cand{b, r, tieRank(seed, b.Bidder)})
	}
	left := a.partialSupply - given // always < len(level)
	sort.Sort(cands)
	for k := int64(0); k < left; k++ {
		a.bonusUnit.Set(cands[k].b.Bidder.String(), true)
	}
}

// cand is one bid of the split level: its pro-rata remainder and tie rank.
type cand struct {
	b    *Bid
	rem  uint64
	rank string
}

// candList sorts largest remainder first, then lowest tie rank.
type candList []cand

func (l candList) Len() int { return len(l) }
func (l candList) Less(i, j int) bool {
	if l[i].rem != l[j].rem {
		return l[i].rem > l[j].rem
	}
	return l[i].rank < l[j].rank
}
func (l candList) Swap(i, j int) { l[i], l[j] = l[j], l[i] }

// tieSeed hashes every revealed bid's address and salt, in address order.
func (a *Auction) tieSeed() string {
	msg := "sealed/tiebreak/v2|" + strconv.FormatUint(uint64(a.ID), 10)
	a.bids.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Bid)
		if b.Revealed {
			msg += "|" + b.Bidder.String() + ":" + b.Salt
		}
		return false
	})
	sum := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(sum[:])
}

func tieRank(seed string, bidder address) string {
	sum := sha256.Sum256([]byte(seed + "|" + bidder.String()))
	return hex.EncodeToString(sum[:])
}

// fillOf is how many token units a bid receives.
func (a *Auction) fillOf(b *Bid) int64 {
	if !a.settled || !b.Revealed || b.Price < a.ReservePrice {
		return 0
	}
	if a.hasFullFill && b.Price >= a.fullFillMin {
		return a.want(b)
	}
	if a.partialDemand > 0 && b.Price == a.partialPrice {
		q, _ := mulDivRem(a.want(b), a.partialSupply, a.partialDemand)
		if a.bonusUnit.Has(b.Bidder.String()) {
			q++
		}
		return q
	}
	return 0
}

// forfeitShareOf is a winning bid's cut of the no-show forfeits:
// forfeits * tokensWon / tokensSold, rounded down.
func (a *Auction) forfeitShareOf(b *Bid) int64 {
	if !a.settled || a.forfeits == 0 || a.sold == 0 {
		return 0
	}
	filled := a.fillOf(b)
	if filled == 0 {
		return 0
	}
	q, _ := mulDivRem(filled, a.forfeits, a.sold)
	return q
}

// Outcome is what one bid ends up with after settlement.
type Outcome struct {
	Filled       int64  // token units won
	Cost         int64  // ugnot paid: Filled * clearing price
	Refund       int64  // ugnot of the deposit returned
	ForfeitShare int64  // ugnot bonus: this winner's share of no-show forfeits
	Forfeit      int64  // ugnot lost for not revealing
	Status       string // human-readable result
}

// Payout is everything the bidder receives in ugnot at Claim.
func (o Outcome) Payout() int64 { return o.Refund + o.ForfeitShare }

func (a *Auction) outcomeOf(b *Bid) Outcome {
	if !b.Revealed {
		if !a.settled && !a.closedAt(nowUnix()) {
			return Outcome{Refund: b.Deposit, Status: "Sealed"}
		}
		f := forfeitOf(b.Deposit)
		return Outcome{Refund: b.Deposit - f, Forfeit: f, Status: "No reveal (-" + strconv.Itoa(ForfeitPercent) + "%)"}
	}
	if !a.settled {
		return Outcome{Refund: b.Deposit, Status: "Revealed"}
	}
	filled := a.fillOf(b)
	// Safe: filled <= amount and clearing <= price, and price*amount <= deposit.
	cost := filled * a.clearingPrice
	o := Outcome{Filled: filled, Cost: cost, Refund: b.Deposit - cost, ForfeitShare: a.forfeitShareOf(b)}
	switch {
	case b.Price < a.ReservePrice:
		o.Status = "Below reserve"
	case filled == 0:
		o.Status = "Outbid"
	case filled < b.Amount:
		o.Status = "Partial fill"
	default:
		o.Status = "Won"
	}
	return o
}

// forfeitOf is ForfeitPercent of a deposit, rounded down, without overflow.
func forfeitOf(deposit int64) int64 {
	return deposit/100*ForfeitPercent + (deposit%100)*ForfeitPercent/100
}

// mulDivRem returns floor(x*y/d) and the remainder, using 128-bit math so it
// cannot overflow. Requires 0 <= x <= d and d > 0.
func mulDivRem(x, y, d int64) (int64, uint64) {
	hi, lo := bits.Mul64(uint64(x), uint64(y))
	q, r := bits.Div64(hi, lo, uint64(d))
	return int64(q), r
}

func mustAdd(a, b int64) int64 {
	c, ok := overflow.Add64(a, b)
	if !ok {
		panic("sealed: amount overflow")
	}
	return c
}
