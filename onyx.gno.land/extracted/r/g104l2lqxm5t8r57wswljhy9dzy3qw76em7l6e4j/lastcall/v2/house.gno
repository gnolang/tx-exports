package lastcall

import (
	"chain"
	"chain/banker"
	"math/bits"

	"gno.land/p/g104l2lqxm5t8r57wswljhy9dzy3qw76em7l6e4j/optmath/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// "Be the house": anyone can deposit GNOT into the vault and receive house
// shares. Shareholders own the house's equity: they earn the spread on every
// trade and take the loss when traders win. A share is worth
//
//	equity / totalShares, with equity = vault balance − what the house owes,
//
// where an open position is owed at its fair (mid) value. Withdrawals are
// paid only from free liquidity, so the reserve that guarantees every
// trader's max payout (invariant I1) can never be withdrawn.

var (
	shares      = avl.NewTree() // addr -> int64 shares
	totalShares int64
	retired     bool // set once by Retire: no new buys, no new listings
)

// Book is the house's side of every open position.
type Book struct {
	Equity      int64   // ugnot: vault balance minus everything owed
	Liabilities int64   // ugnot: open positions at mid, plus settled and refunds owed
	Delta       float64 // GNOT the house gains if ALE rises by 1 point now
}

// houseBook marks the house to market. It prices only the series that have
// open interest, so its cost grows with activity, not with listings.
func houseBook() Book {
	var markDown int64 // reserved minus fair value of open series
	var delta float64
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			if s.OpenQty == 0 || !isTradable(s) || s.Refundable {
				return false
			}
			markDown += (s.MaxPayout() - midValue(s)) * s.OpenQty
			g := optmath.SpreadGreeks(s.IsCall, spotALE(), float64(s.K), float64(s.L), sigma, float64(ticksLeft(s)))
			delta -= g.Delta * float64(pointValue*s.OpenQty) / 1e6
			return false
		})
		return false
	})
	owed := totalReserved - markDown
	return Book{Equity: vaultBalance() - owed, Liabilities: owed, Delta: delta}
}

// hasOpenRisk reports whether any unexpired series has open interest that
// is still exposed to the next price.
func hasOpenRisk() bool {
	risky := false
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			s := getSeries(id)
			risky = s.OpenQty > 0 && !s.Refundable
			return risky
		})
		return risky
	})
	return risky
}

// requireFairMark allows share flows only when the mark is fair: while the
// bar is open (nobody can know the next price yet), or when no open position
// depends on the next price at all.
func requireFairMark() {
	if !abandoned && hasOpenRisk() {
		requireBarOpen()
	}
}

// Deposit buys house shares with the attached ugnot at the current share
// value, rounded down in favor of the other shareholders.
func Deposit(cur realm) {
	sent := requireUserPayment(cur)
	if sent <= 0 {
		panic("attach some ugnot to deposit")
	}
	if retired {
		panic("the bar is closing for good: deposits are closed")
	}
	requireFairMark()
	lp := cur.Previous().Address()

	// The attached coins are already in the vault: value the house without them.
	equity := houseBook().Equity - sent
	minted := sent
	if totalShares > 0 {
		if equity <= 0 {
			panic("the house has no equity left: deposits are closed")
		}
		minted = mulDiv(sent, totalShares, equity)
	}
	if minted <= 0 {
		panic("deposit too small for one share")
	}

	// Effects.
	shares.Set(lp.String(), sharesOf(lp)+minted)
	totalShares += minted
	assertSolvent()
	chain.Emit("Deposit", "lp", lp.String(), "amount", itoa(sent), "shares", itoa(minted))
}

// Withdraw burns house shares and pays their value, rounded down. It is
// refused if it would dip into the reserve held for traders.
func Withdraw(cur realm, n int64) {
	requireNoCoins()
	lp := cur.Previous().Address()
	held := sharesOf(lp)
	if n <= 0 || n > held {
		panic(ufmt.Sprintf("you hold %d shares", held))
	}
	requireFairMark()
	equity := houseBook().Equity
	amount := int64(0)
	if equity > 0 {
		amount = mulDiv(n, equity, totalShares)
	}
	if free := vaultBalance() - totalReserved; amount > free {
		panic(ufmt.Sprintf("only %d ugnot is free right now (the rest backs open bets): withdraw fewer shares or wait for expiries", free))
	}

	// Effects.
	if held == n {
		shares.Remove(lp.String())
	} else {
		shares.Set(lp.String(), held-n)
	}
	totalShares -= n

	// Interaction.
	pay(banker.NewBanker(banker.BankerTypeRealmSend, cur), lp, amount)
	assertSolvent()
	chain.Emit("Withdraw", "lp", lp.String(), "shares", itoa(n), "amount", itoa(amount))
}

// Retire closes the bar for good: no new buys, deposits or listings. Open
// bets still trade back, settle and pay, and shareholders withdraw as bets
// expire. It is how a version of the market is wound down.
func Retire(cur realm) {
	requireNoCoins()
	if cur.Previous().Address() != adminAddr {
		panic("only the admin can retire the bar")
	}
	retired = true
	chain.Emit("Retire", "tick", itoa(currentTick))
}

func sharesOf(a address) int64 {
	if v := shares.Get(a.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// mulDiv returns a·b/c rounded down, without overflowing in a·b.
func mulDiv(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("mulDiv: negative input")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("mulDiv: overflow")
	}
	q, _ := bits.Div64(hi, lo, uint64(c))
	if q > 1<<63-1 {
		panic("mulDiv: overflow")
	}
	return int64(q)
}

// sharePrice is the ugnot value of one share, scaled by 1e6 (1e6 = par).
func sharePrice(b Book) int64 {
	if totalShares == 0 {
		return 1_000_000
	}
	if b.Equity <= 0 {
		return 0
	}
	return mulDiv(b.Equity, 1_000_000, totalShares)
}
