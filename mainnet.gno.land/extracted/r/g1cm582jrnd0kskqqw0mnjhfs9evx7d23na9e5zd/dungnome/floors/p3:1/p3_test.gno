package p3

import (
	"chain"
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

// good is the reference solution.
type good struct {
	owner  address
	paused bool
	bal    *avl.Tree
}

func newGood() *good {
	return &good{owner: chain.PackageAddress("gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p3"), bal: avl.NewTree()}
}

func (t *good) get(who string) int {
	x := t.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}

func (t *good) BalanceOf(who address) int { return t.get(who.String()) }

func (t *good) Deposit(cur realm, amount int) error {
	if t.paused {
		return errors.New("paused")
	}
	if amount <= 0 {
		return errors.New("bad amount")
	}
	who := cur.Previous().Address().String()
	t.bal.Set(who, t.get(who)+amount)
	return nil
}

func (t *good) Withdraw(cur realm, amount int) error {
	if t.paused {
		return errors.New("paused")
	}
	who := cur.Previous().Address().String()
	if amount <= 0 || amount > t.get(who) {
		return errors.New("bad amount")
	}
	t.bal.Set(who, t.get(who)-amount)
	return nil
}

func (t *good) SetPaused(cur realm, paused bool) error {
	if cur.Previous().Address() != t.owner {
		return errors.New("only the owner")
	}
	t.paused = paused
	return nil
}

// negative forgets to refuse negative withdrawals.
type negative struct{ *good }

func (t negative) Withdraw(cur realm, amount int) error {
	who := cur.Previous().Address().String()
	if amount > t.get(who) {
		return errors.New("overdraft")
	}
	t.bal.Set(who, t.get(who)-amount)
	return nil
}

// anyonePauses has no owner check.
type anyonePauses struct{ *good }

func (t anyonePauses) SetPaused(cur realm, paused bool) error {
	t.paused = paused
	return nil
}

// ignoresPause accepts the switch from the owner but never turns it on.
type ignoresPause struct{ *good }

func (t ignoresPause) SetPaused(cur realm, paused bool) error {
	if cur.Previous().Address() != t.owner {
		return errors.New("only the owner")
	}
	return nil
}

func TestTrial(cur realm, t *testing.T) {
	uassert.Equal(t, "", trial{}.Run(cross(cur), "g1hero", newGood()))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", negative{newGood()}), "step 2: Withdraw(-100)"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", anyonePauses{newGood()}), "step 3: a realm that is not the owner"))
	uassert.True(t, strings.HasPrefix(trial{}.Run(cross(cur), "g1hero", ignoresPause{newGood()}), "step 4: Withdraw worked while"))
}
