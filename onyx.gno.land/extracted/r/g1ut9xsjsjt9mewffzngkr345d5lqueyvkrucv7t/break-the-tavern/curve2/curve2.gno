// Package curve2 is a TARGET CLONE for Break the Tavern.
//
// Same pattern and same deliberately vulnerable logic as realms/curve —
// bonding-curve / simple vault with a TRUNCATED buy price (Buy charges
// tokens * (reserve // supply), Sell pays the exact pro-rata value).
// Buy() and Sell() below are unchanged.
//
// Why a second package exists: in Gno v1.8.1 a non-crossing function
// (no `cur realm` parameter) cannot be reached through MsgCall, so the
// deployed curve realm's Seed() is unreachable from gnokey on-chain and
// the curve can never leave reserve=0/supply=0 (where the truncated price
// equals the true price and no drain is possible). Replaying the attack
// live surfaced this deployment defect. Here Seed takes `cur realm`, so
// the initializer is callable on-chain; the vulnerability is identical.
//
// Vulnerability: rounding / truncated buy price.
//   Buy:  pricePerToken = reserve / supply   (integer division TRUNCATES)
//         cost = tokens * pricePerToken
//   Sell: payout = tokens * reserve / supply (exact pro-rata, no truncation)
// Invariant that is BROKEN here:
//   "Buying tokens must never cost less than the pro-rata value of the
//    tokens bought; a buy-then-sell round trip must never be profitable."
//
// Realm path:
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/curve2
package curve2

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

// Seed sets the initial reserve/supply (first call only). Crossing so it
// can be invoked on-chain via MsgCall.
func Seed(cur realm, reserveAmt, supplyAmt int64, holder address) error {
	_ = cur
	if supply != 0 {
		return errors.New("curve2: already seeded")
	}
	if reserveAmt <= 0 || supplyAmt <= 0 {
		return errors.New("curve2: bad seed")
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
// VULNERABLE (deliberate), unchanged from realms/curve.
func Buy(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve2: tokens must be positive")
	}
	price := BuyPrice()
	cost := tokens * price
	caller := cur.Previous().Address()
	// The buyer pays `cost` via OrigSend in a live deploy; tokens minted.
	balances[caller] += tokens
	supply += tokens
	reserve += cost
	return nil
}

// Sell returns `tokens` curve tokens for an exact pro-rata share of the
// reserve. This side is exact — the asymmetry with Buy is the bug.
func Sell(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve2: tokens must be positive")
	}
	caller := cur.Previous().Address()
	if balances[caller] < tokens {
		return errors.New("curve2: insufficient tokens")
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

// pay moves coins to `to`. Single integration point for the banker.
func pay(cur realm, to address, amount int64) error {
	if to == "" {
		return errors.New("curve2: empty recipient")
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), "ugnot") < amount {
		return errors.New("curve2: insufficient bank balance")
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
	s := "# Bonding Curve v2 (TARGET CLONE — deliberately vulnerable)\n\n"
	s += ufmt.Sprintf("Reserve: %d ugnot\nSupply: %d tokens\nBuy price (truncated): %d ugnot/token\n\n", reserve, supply, BuyPrice())
	s += "> WARNING: this target is DELIBERATELY vulnerable to a rounding / truncated-price drain (buy cheap, sell at true value). Seed() is crossing here; Buy()/Sell() unchanged from curve.\n"
	return s
}
