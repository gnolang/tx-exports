// Package sgvault is a demo vault for Sightglass. It takes GNOT deposits
// only while demo pool B passes its Sightglass check, so a bookkeeping slip
// in the pool closes the door before new money walks in. Withdrawals are
// never gated: a failing check stops money coming in, not going out.
//
// The vault also registers a check on itself: what it owes depositors is
// never more than the GNOT it holds.
package sgvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sgtwins"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

var (
	balances avl.Tree // address -> int64 ugnot owed
	owed     int64
	self     address
	Self     int // this vault's own check
)

func init(cur realm) {
	self = cur.Address()
	Self = sightglass.Register(cross(cur), "demo vault: holds what it owes",
		"The demo vault never owes depositors more GNOT than it holds.",
		func() (bool, string) {
			held := banker.NewReadonlyBanker().GetCoins(self).AmountOf("ugnot")
			return owed <= held, ufmt.Sprintf("owes %d, holds %d ugnot", owed, held)
		})
}

// Gate is the Sightglass check that must pass before a deposit is taken.
func Gate() int { return sgtwins.B }

// Deposit takes the GNOT sent with the call, unless the gate check fails.
// A refused deposit aborts the transaction, so the GNOT stays with the sender.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	if !sightglass.Healthy(Gate()) {
		_, msg := sightglass.Status(Gate())
		panic("deposit refused: Sightglass check " + ufmt.Sprintf("%d", Gate()) + " fails (" + msg + ")")
	}
	amount := int64(unsafe.OriginSend().AmountOf("ugnot"))
	if amount <= 0 {
		panic("send some ugnot with the call")
	}
	caller := cur.Previous().Address()
	balances.Set(caller.String(), balanceOf(caller)+amount)
	owed += amount
}

// Withdraw returns everything the caller has deposited. Never gated.
func Withdraw(cur realm) {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	amount := balanceOf(caller)
	if amount == 0 {
		panic("nothing to withdraw")
	}
	balances.Remove(caller.String())
	owed -= amount
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(self, caller, chain.Coins{{"ugnot", amount}})
}

func balanceOf(a address) int64 {
	v := balances.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Open reports whether deposits are open right now.
func Open() bool { return sightglass.Healthy(Gate()) }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Demo vault\n\n")
	ok, msg := sightglass.Status(Gate())
	if ok {
		b.WriteString("## Deposits: open\n\n")
	} else {
		b.WriteString("## Deposits: closed\n\n")
	}
	b.WriteString(ufmt.Sprintf("Gate: [Sightglass check %d](/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass:check/%d), demo pool B's books against its holdings, checked live just now: %s.\n\n", Gate(), Gate(), msg))
	b.WriteString(ufmt.Sprintf("This vault owes depositors %d ugnot in all ([its own check](/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass:check/%d)). Withdrawals are never gated.\n\n", owed, Self))
	b.WriteString("A demo built for Sightglass: test GNOT on the testnet, our own wallet.\n")
	return b.String()
}
