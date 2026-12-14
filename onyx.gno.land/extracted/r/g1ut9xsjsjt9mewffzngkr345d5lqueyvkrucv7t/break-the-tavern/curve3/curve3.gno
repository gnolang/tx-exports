// Package curve3 is a TARGET CLONE for Break the Tavern.
//
// Same pattern and same deliberately vulnerable logic as realms/curve —
// bonding-curve / simple vault with a TRUNCATED buy price (Buy charges
// tokens * (reserve // supply), Sell pays the exact pro-rata value).
// The truncation bug is unchanged.
//
// Deployment history (each fix is live wiring, never the vulnerability):
//   curve  — Seed is non-crossing, unreachable via MsgCall (Gno v1.8.1).
//   curve2 — Seed is crossing; Buy does not read the send envelope, and
//            Gno v1.8.1 rejects any MsgCall that sends coins to a function
//            that never reads them (UnobservedSendError), so the buyer
//            cannot actually pay and the round trip cannot be replayed.
//   curve3 — Seed is crossing AND Buy reads the send envelope and
//            requires payment >= cost, which is what the comment and the
//            Python mock always assumed ("buyer pays cost via OrigSend").
//
// Vulnerability: rounding / truncated buy price.
//   Buy:  pricePerToken = reserve / supply   (integer division TRUNCATES)
//         cost = tokens * pricePerToken; buyer must send cost
//   Sell: payout = tokens * reserve / supply (exact pro-rata, no truncation)
// Invariant that is BROKEN here:
//   "Buying tokens must never cost less than the pro-rata value of the
//    tokens bought; a buy-then-sell round trip must never be profitable."
//
// Realm path:
//   gno.land/r/g1ut9xsjsjt9mewffzngkr345d5lqueyvkrucv7t/break-the-tavern/curve3
package curve3

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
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
		return errors.New("curve3: already seeded")
	}
	if reserveAmt <= 0 || supplyAmt <= 0 {
		return errors.New("curve3: bad seed")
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

// Buy purchases `tokens` curve tokens at the truncated buy price. The
// buyer must send at least `cost` ugnot with the call; reading the send
// envelope is what makes the call payable under Gno v1.8.1.
// VULNERABLE (deliberate): cost uses the truncated price.
func Buy(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve3: tokens must be positive")
	}
	price := BuyPrice()
	cost := tokens * price
	var paid int64
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom == "ugnot" {
			paid += coin.Amount
		}
	}
	if paid < cost {
		return errors.New("curve3: underpaid")
	}
	caller := cur.Previous().Address()
	balances[caller] += tokens
	supply += tokens
	reserve += cost
	return nil
}

// Sell returns `tokens` curve tokens for an exact pro-rata share of the
// reserve. This side is exact — the asymmetry with Buy is the bug.
func Sell(cur realm, tokens int64) error {
	if tokens <= 0 {
		return errors.New("curve3: tokens must be positive")
	}
	caller := cur.Previous().Address()
	if balances[caller] < tokens {
		return errors.New("curve3: insufficient tokens")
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
		return errors.New("curve3: empty recipient")
	}
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if bank.GetCoin(cur.Address(), "ugnot") < amount {
		return errors.New("curve3: insufficient bank balance")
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
	s := "# Bonding Curve v3 (TARGET CLONE — deliberately vulnerable)\n\n"
	s += ufmt.Sprintf("Reserve: %d ugnot\nSupply: %d tokens\nBuy price (truncated): %d ugnot/token\n", reserve, supply, BuyPrice())
	s += "> WARNING: this target is DELIBERATELY vulnerable to a rounding / truncated-price drain (buy cheap, sell at true value). Buy() collects payment and Sell() pays out; the price asymmetry is the bug.\n"
	return s
}
