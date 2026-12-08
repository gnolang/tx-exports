package vault

import (
	"chain"
	"testing"

	"gno.land/p/nt/avl/v0"
)

const alice = address("g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh")
const bob = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")

func TestL6_withdraw_returns_only_the_callers_deposit(cur realm, t *testing.T) {
	balances = avl.Tree{}
	total = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 12345}})
	testing.IssueCoins(vaultAddress, chain.Coins{{"ugnot", 12345}})
	Deposit(cross(cur))
	if BalanceOf(alice) != 12345 || Total() != 12345 || BankBalance() != 12345 {
		t.Fatal("deposit accounting does not match custody")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	r := revive(func() { Withdraw(cross(cur)) })
	if r != ErrAmountZero || BalanceOf(alice) != 12345 || BankBalance() != 12345 {
		t.Fatal("another caller must not withdraw Alice's deposit")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Withdraw(cross(cur))
	if Total() != 0 || BalanceOf(alice) != 0 || BankBalance() != 0 {
		t.Fatal("withdraw must clear accounting and native custody together")
	}
}

func TestL6_indirect_realm_deposit_is_refused(cur realm, t *testing.T) {
	balances = avl.Tree{}
	total = 0
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/indirect"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	r := revive(func() { Deposit(cross(cur)) })
	if r != ErrNotUserCall || Total() != 0 {
		t.Fatal("non-user-call must be rejected before accounting")
	}
}

func TestL6_empty_wrong_denom_multiple_coins_and_zero_are_refused(cur realm, t *testing.T) {
	balances = avl.Tree{}
	total = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	bad := []chain.Coins{
		{}, {{"other", 1}}, {{"other", 1}, {"ugnot", 1}}, {{"ugnot", 0}},
	}
	for _, sent := range bad {
		testing.SetOriginSend(sent)
		r := revive(func() { Deposit(cross(cur)) })
		if r != ErrBadSend || Total() != 0 || BalanceOf(alice) != 0 {
			t.Fatal("invalid send changed accounting or returned the wrong error")
		}
	}
}
