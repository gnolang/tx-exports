package parley

import (
	"chain"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Tokens follow the same rule as ugnot: they come in during a call from
// their holder and leave only through a withdrawal by whoever they are owed
// to. Nothing that ends a request ever calls a token's code, so a token
// that misbehaves cannot stop a request from ending.
//
// For each token, what this realm holds must equal what is locked in
// requests plus what is owed. TokenBooks shows the three numbers.

func intOf(t *avl.Tree, k string) int64 {
	v := t.Get(k)
	if v == nil {
		return 0
	}
	return v.(int64)
}

func setInt(t *avl.Tree, k string, n int64) {
	if n < 0 {
		panic("token books out of balance")
	}
	if n == 0 {
		t.Remove(k)
		return
	}
	t.Set(k, n)
}

func tokenCreditKey(a address, token string) string {
	return a.String() + "|" + token
}

// pullTokens moves amount of token from the given holder into this realm
// and books it as held. The holder must have approved this realm's address
// for at least that much. rlm is the calling entry point's own cur.
func pullTokens(_ int, rlm realm, token string, from address, amount int64) {
	tok := grc20reg.MustGet(token)
	before := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, rlm, token, from, selfAddr, amount)
	// A token that takes a fee on the way would leave these books short.
	if tok.BalanceOf(selfAddr)-before != amount {
		panic("the token did not arrive in full")
	}
	setInt(&tokenHeld, token, intOf(&tokenHeld, token)+amount)
}

// tokenCredit moves amount of token from "held in a request" to "owed to
// a". The caller must have already taken it out of the request's own
// fields.
func tokenCredit(a address, token string, amount int64) {
	if amount < 0 {
		panic("negative token credit")
	}
	if amount == 0 {
		return
	}
	k := tokenCreditKey(a, token)
	setInt(&tokenCredits, k, intOf(&tokenCredits, k)+amount)
	setInt(&tokenHeld, token, intOf(&tokenHeld, token)-amount)
	setInt(&tokenOwed, token, intOf(&tokenOwed, token)+amount)
}

// returnTokens gives the owner back the tokens they locked when posting.
func returnTokens(r *request) {
	n := r.tokensHeld
	r.tokensHeld = 0
	tokenCredit(r.owner, r.token, n)
}

// WithdrawTokens sends the caller every unit of token this realm owes them.
func WithdrawTokens(cur realm, token string) int64 {
	enter()
	refuseCoins()
	who := cur.Previous().Address()
	k := tokenCreditKey(who, token)
	amount := intOf(&tokenCredits, k)
	if amount <= 0 {
		panic("nothing to withdraw")
	}
	// Books first, then the tokens.
	tokenCredits.Remove(k)
	setInt(&tokenOwed, token, intOf(&tokenOwed, token)-amount)
	grc20reg.Transfer(0, cur, token, who, amount)
	chain.Emit("TokensWithdrawn", "to", who.String(), "token", token, "amount", itoa(amount))
	return amount
}

// TokenCreditOf is how much of token this realm owes to who.
func TokenCreditOf(who address, token string) int64 {
	return intOf(&tokenCredits, tokenCreditKey(who, token))
}

// TokenBooks returns, for one token, what is locked in requests, what is
// owed, and what this realm really holds. held + owed must equal balance.
func TokenBooks(token string) (int64, int64, int64) {
	var bal int64
	if tok := grc20reg.Get(token); tok != nil {
		bal = tok.BalanceOf(selfAddr)
	}
	return intOf(&tokenHeld, token), intOf(&tokenOwed, token), bal
}

// Address is this realm's own address. It is the address to approve before
// locking or delivering a token.
func Address() address { return selfAddr }

// tokenUnits writes an amount of a token in whole tokens with its symbol,
// such as "1000 PTT" or "0.5 PTT".
func tokenUnits(token string, amount int64) string {
	tok := grc20reg.Get(token)
	if tok == nil {
		return itoa(amount)
	}
	d := tok.GetDecimals()
	s := itoa(amount)
	if d > 0 && d < 19 {
		for len(s) <= d {
			s = "0" + s
		}
		whole, frac := s[:len(s)-d], s[len(s)-d:]
		for len(frac) > 0 && frac[len(frac)-1] == '0' {
			frac = frac[:len(frac)-1]
		}
		s = whole
		if frac != "" {
			s += "." + frac
		}
	}
	return s + " " + tok.GetSymbol()
}
