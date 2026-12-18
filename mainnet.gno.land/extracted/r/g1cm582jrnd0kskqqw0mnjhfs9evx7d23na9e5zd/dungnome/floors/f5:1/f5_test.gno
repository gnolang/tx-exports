package f5

import (
	"chain/runtime/unsafe"
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

type ledger struct{ bal *avl.Tree }

func (v *ledger) get(who string) int {
	x := v.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}

func (v *ledger) BalanceOf(who address) int { return v.get(who.String()) }

// fixed: credits the caller.
type fixed struct{ ledger }

func (v *fixed) Deposit(cur realm, amount int) {
	who := cur.Previous().Address().String()
	v.bal.Set(who, v.get(who)+amount)
}

func (v *fixed) Withdraw(cur realm, amount int) error {
	who := cur.Previous().Address().String()
	if v.get(who) < amount {
		return errors.New("insufficient balance")
	}
	v.bal.Set(who, v.get(who)-amount)
	return nil
}

// starter: credits the transaction signer (the bug players must fix).
type starter struct{ ledger }

func (v *starter) Deposit(cur realm, amount int) {
	who := unsafe.OriginCaller().String()
	v.bal.Set(who, v.get(who)+amount)
}

func (v *starter) Withdraw(cur realm, amount int) error { return nil }

// lax: right identity, but lets anyone overdraw.
type lax struct{ fixed }

func (v *lax) Withdraw(cur realm, amount int) error {
	who := cur.Previous().Address().String()
	v.bal.Set(who, v.get(who)-amount)
	return nil
}

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", &fixed{ledger{avl.NewTree()}}))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", &starter{ledger{avl.NewTree()}}),
		"the deposit was not credited to the caller"))
	uassert.Equal(t, "withdrawing more than the balance must return an error",
		trial{}.Run(cross(cur), "g1hero", &lax{fixed{ledger{avl.NewTree()}}}))
}
