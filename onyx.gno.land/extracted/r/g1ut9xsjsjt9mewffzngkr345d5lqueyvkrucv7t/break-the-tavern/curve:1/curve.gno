// Package curve is a TARGET CLONE for Break the Tavern.
//
// Pattern cloned (by pattern, not by person): bonding-curve / simple vault —
// users buy curve tokens with ugnot and sell them back for a pro-rata share
// of the reserve. This is the crowded "bonding curve" pattern on the
// hackathon Builds page, cloned here as our own test instance.
//
// DELIBERATELY VULNERABLE — labelled, not hidden. See README.md.
// Vulnerability: rounding / truncated buy price.
//   Buy:  pricePerToken = reserve / supply   (integer division TRUNCATES)
//         cost = tokens * pricePerToken
//   Sell: payout = tokens * reserve / supply (exact pro-rata, no truncation)
// When reserve/supply is not a whole number, the truncated buy price is
// BELOW the true value of the tokens, so an attacker can buy tokens cheap
// and immediately sell them back for more than they paid, draining the
// difference from the reserve on every round trip.
// Invariant that is BROKEN here:
//   "Buying tokens must never cost less than the pro-rata value of the
//    tokens bought (buy price >= true value); a buy-then-sell round trip
//    must never be profitable."
// The mock runner (run_attacks.py, case ROUNDING-01) reproduces this
// exactly: reserve 150, supply 100, true value 1.5 ugnot/token, truncated
// buy price 1 ugnot/token — buy 100 tokens for 100, sell them for
// 100*250//200 = 125, +25 ugnot drained from the reserve (150 -> 125).
//
// Realm path (placeholder — replace g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t with your real g1
// address before deploy):
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/curve
package curve

import (
	"chain"
	"chain/banker"
	"errors"

	"gno.land/p/nt/ufmt/v0"
)

var (
	// reserve is the ugnot held; supply is the curve tokens outstanding.
	reserve int64
	supply  int64
	// balances maps a holder to their curve-token balance.
	balances map[address]int64
)

func init() {
	balances = make(map[address]int64)
}

// Seed sets the initial reserve/supply (deploy-time only, first call).
// Used to put the curve in the state where the truncation bites
// (e.g. reserve 150, supply 100 -> true price 1.5, truncated price 1).
func Seed(reserveAmt, supplyAmt int64, holder address) error {
	if supply != 0 {
		return errors.New("curve: already seeded")
	}
	if reserveAmt <= 0 || supplyAmt <= 0 {
		return errors.New("curve: bad seed")
	}
	reserve = reserveAmt
	supply = supplyAmt
	balances[holder] = supplyAmt
	return nil
}

// BuyPrice returns the (truncated) price per token in ugnot.
// VULNERABLE (deliberate): integer division truncates the true price.
func BuyPrice() int64 {
	if supply == 0 {
		return 1
	}
	return reserve / supply
}

// Buy purchases `tokens` curve tokens at the truncated buy price.
//
// VULNERABLE (deliberate): cost uses the truncated price, so when
// reserve/supply has a fractional part the buyer underpays.
func Buy(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve: tokens must be positive")
	}
	price := BuyPrice()
	cost := tokens * price
	caller := cur.Previous().Address()
	// Buyer pays `cost` (via OrigSend in a live deploy); tokens minted.
	balances[caller] += tokens
	supply += tokens
	reserve += cost
	return nil
}

// Sell returns `tokens` curve tokens for an exact pro-rata share of the
// reserve. This side is exact — the asymmetry with Buy is the bug.
func Sell(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve: tokens must be positive")
	}
	caller := cur.Previous().Address()
	if balances[caller] < tokens {
		return errors.New("curve: insufficient tokens")
	}
	payout := tokens * reserve / supply
	balances[caller] -= tokens
	supply -= tokens
	reserve -= payout
	if err := pay(cur, caller, payout); err != nil {
		return err
	}
	return nil
}

// pay moves coins to `to`. Single integration point for the banker
// (live Gno: chain/banker BankerTypeRealmSend).
func pay(cur realm, to address, amount int64) error {
	if to == "" {
		return errors.New("curve: empty recipient")
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), "ugnot") < amount {
		return errors.New("curve: insufficient bank balance")
	}
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	return nil
}

// Reserve returns the ugnot reserve; Supply returns tokens outstanding.
func Reserve() int64 { return reserve }
func Supply() int64  { return supply }

// BalanceOf returns a holder's curve-token balance.
func BalanceOf(a address) int64 { return balances[a] }

// Render renders a gnoweb status page.
func Render(path string) string {
	s := "# Bonding Curve (TARGET CLONE — deliberately vulnerable)\n\n"
	s += ufmt.Sprintf("Reserve: %d ugnot\nSupply: %d tokens\nBuy price (truncated): %d ugnot/token\n\n", reserve, supply, BuyPrice())
	s += "> WARNING: this target is DELIBERATELY vulnerable to a rounding / truncated-price drain (buy cheap, sell at true value). See README.md.\n"
	return s
}
