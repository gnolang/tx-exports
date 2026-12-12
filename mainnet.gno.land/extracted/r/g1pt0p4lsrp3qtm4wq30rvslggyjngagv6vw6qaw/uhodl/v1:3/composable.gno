package uhodl

import (
	"chain/banker"
	"strconv"
	"time"
)

// Other realms can pay into Uhodl goals and plans.
//
// A user's deposit is measured from the coins attached to their transaction.
// A realm can't attach coins that way, so it sends them first and then asks
// Uhodl to credit them:
//
//	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), uhodl.Address(), coins)
//	uhodl.DepositSent(cross(cur), goalID)
//
// Uhodl keeps an exact count of the coins it should hold (`held`). Coins above
// that count arrived without being credited, and DepositSent credits them to
// the goal, as a gift from the calling realm. Both steps run in one
// transaction, so nobody can slip in between.

// held is every ugnot the realm should hold: locked savings, the community
// pool, the reward pool and reserved returns.
var held int64

// Address returns the address realms send coins to before DepositSent.
func Address() address {
	return selfAddr
}

// selfAddr is this realm's address, set in init (render.gno).
var selfAddr address

// DepositSent credits goal id with the coins sent to Uhodl since they were
// last counted. Use it from another realm after sending coins to Address().
func DepositSent(cur realm, id uint64) {
	prev := cur.Previous()
	g := mustGetGoal(id)
	if g.Status != Active {
		panic("this goal is closed")
	}
	now := time.Now()
	if !now.Before(g.UnlockAt) {
		panic("this goal is already unlocked")
	}
	amount := unaccounted()
	if amount < MinDeposit {
		panic("send at least 0.1 GNOT to Uhodl before calling DepositSent (found " + strconv.FormatInt(amount, 10) + "ugnot)")
	}
	addDeposit(g, prev.Address(), amount, now)
	realmDeposits++
	realmDeposited += amount
}

// unaccounted returns the ugnot Uhodl holds beyond what it has counted.
func unaccounted() int64 {
	bal := banker.NewReadonlyBanker().GetCoins(selfAddr).AmountOf(denom)
	if bal <= held {
		return 0
	}
	return bal - held
}

var (
	realmDeposits  int   // deposits made by other realms
	realmDeposited int64 // ugnot paid in by other realms
)

// Held returns every ugnot Uhodl knows it owes: locked savings, the community
// pool, the reward pool and reserved returns. The realm's bank balance should
// equal it; anything above it is a payment waiting for DepositSent.
func Held() int64 { return held }
