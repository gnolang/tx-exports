// Package rosca holds the arithmetic of a rotating savings circle (ROSCA,
// also known as hui, tanda, susu, chit fund or tontine-style "lending circle").
//
// It is pure: no state, no coins, no caller checks. Realms that run a circle
// keep their own state and call these functions to decide who gets the pot,
// how much they get, and how a winning bid is shared with everyone else.
// Keeping the math here means it can be tested on its own and reused by any
// realm that wants the same rules.
package rosca

// Bid is one offer to take the pot early in exchange for a discount.
// Seq is the order in which bids arrived; it breaks ties.
type Bid struct {
	Member   int   // index of the bidding member in the circle
	Discount int64 // ugnot the bidder gives up from the pot
	Seq      int
}

// SplitEven splits amount into n shares that differ by at most 1.
// The first amount%n shares get the extra unit, so the sum is always exact.
func SplitEven(amount int64, n int) []int64 {
	if n <= 0 {
		return nil
	}
	shares := make([]int64, n)
	if amount <= 0 {
		return shares
	}
	base := amount / int64(n)
	rem := amount % int64(n)
	for i := 0; i < n; i++ {
		shares[i] = base
		if int64(i) < rem {
			shares[i]++
		}
	}
	return shares
}

// HighestBid returns the winning bid: the largest discount, and on a tie the
// one that arrived first. ok is false when there are no bids.
func HighestBid(bids []Bid) (best Bid, ok bool) {
	for i, b := range bids {
		if i == 0 || b.Discount > best.Discount || (b.Discount == best.Discount && b.Seq < best.Seq) {
			best = b
			ok = true
		}
	}
	return best, ok
}

// MaxDiscount is the largest discount allowed on a pot, given a cap in basis
// points (3000 = 30%). It rounds down.
func MaxDiscount(pot int64, capBps int) int64 {
	if pot <= 0 || capBps <= 0 {
		return 0
	}
	if capBps > 10000 {
		capBps = 10000
	}
	return pot/10000*int64(capBps) + (pot%10000)*int64(capBps)/10000
}

// Cover takes up to owed from a member's deposit. It returns how much the
// deposit paid and how much is still missing.
func Cover(owed, deposit int64) (fromDeposit, shortfall int64) {
	if owed <= 0 {
		return 0, 0
	}
	if deposit <= 0 {
		return 0, owed
	}
	if deposit >= owed {
		return owed, 0
	}
	return deposit, owed - deposit
}

// Payout is what the winner receives after giving up the discount.
// The discount is clamped to [0, pot].
func Payout(pot, discount int64) (payout, shared int64) {
	if discount < 0 {
		discount = 0
	}
	if discount > pot {
		discount = pot
	}
	return pot - discount, discount
}

// DueAt is the unix time at which round n (1-based) closes.
func DueAt(start, period int64, n int) int64 {
	return start + period*int64(n)
}

// DueAfter is when round n closes, given when round n-1 was settled
// (0 if it has not been, or n is 1). A round always gets at least one full
// period after the previous one was settled: if nobody settles on time, the
// following rounds move back instead of opening already past due.
func DueAfter(start, period int64, n int, prevSettledAt int64) int64 {
	due := DueAt(start, period, n)
	if n > 1 && prevSettledAt > 0 && prevSettledAt+period > due {
		due = prevSettledAt + period
	}
	return due
}

// OpenRound reports which round is open at time now, 1-based. It returns 0
// before the circle starts and rounds+1 once the last round is past due.
func OpenRound(start, period, now int64, rounds int) int {
	if period <= 0 || now < start {
		return 0
	}
	n := int((now-start)/period) + 1
	if n > rounds {
		return rounds + 1
	}
	return n
}
