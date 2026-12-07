package leash

import (
	"chain"
	"chain/banker"
	"strconv"
	"time"

	"gno.land/p/nym-leash001/allowance"
)

// Spend pays amount of tokenKey from the owner's vault to `to`, within the caller's allowance.
func Spend(cur realm, tokenKey string, to address, amount int64, memo string, deadline int64) {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUser)
	}
	mustPositive(amount)
	agent := cur.Previous().Address()
	v := allowances.Get(allowKey(agent, tokenKey))
	if v == nil {
		panic(ErrNoAllowance)
	}
	a := v.(*Allowance)
	now := time.Now().Unix()
	if a.ExpiresAt != 0 && now >= a.ExpiresAt {
		panic(ErrExpired)
	}
	if deadline != 0 && now > deadline {
		panic(ErrDeadline)
	}
	// Paying the vault itself would debit the owner while the coins stay locked in the realm.
	if to == cur.Address() || !allowedRecipient(a.Recipients, to) {
		panic(ErrRecipient)
	}
	w, err := allowance.Check(a.Window, now, a.PeriodSec, a.PerPeriod, a.PerTxCap, amount)
	switch err {
	case nil:
	case allowance.ErrOverTxCap:
		panic(ErrOverTxCap)
	case allowance.ErrOverLimit:
		panic(ErrOverLimit)
	default:
		// SetAllowance rejects the inputs behind the other errors.
		panic(err)
	}
	newBal := debitedBalance(a.Owner, tokenKey, amount)

	a.Window = w
	setBalance(a.Owner, tokenKey, newBal)
	if tokenKey == ugnot {
		bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(ugnot, amount)))
	} else {
		checkErr(mustToken(tokenKey).RealmTeller(0, cur).Transfer(0, cur, to, amount))
	}
	chain.Emit("Spent",
		"owner", a.Owner.String(),
		"agent", agent.String(),
		"token", tokenKey,
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"memo", memo,
		"windowSpent", strconv.FormatInt(w.Spent, 10),
		"windowEnd", strconv.FormatInt(allowance.End(w, now, a.PeriodSec), 10),
	)
}

func allowedRecipient(recipients []address, to address) bool {
	if len(recipients) == 0 {
		return true
	}
	for _, r := range recipients {
		if r == to {
			return true
		}
	}
	return false
}
