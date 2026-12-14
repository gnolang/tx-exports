package demo_grc20

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func expectPanicDemo(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected panic, got none", label)
	}
}

func TestDemoGRC20FaucetAndTransfers(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	if Name() != "Smelt Demo Token" || Symbol() != "SMLT" || Decimals() != 6 {
		t.Fatalf("unexpected token metadata: %s / %s / %d", Name(), Symbol(), Decimals())
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	if got := BalanceOf(alice); got != faucetAmount {
		t.Fatalf("alice expected %d after faucet, got %d", faucetAmount, got)
	}

	expectPanicDemo(t, "double faucet claim", func() {
		Faucet(cross(cur))
	})

	Transfer(cross(cur), bob, 250)
	if BalanceOf(alice) != 750 || BalanceOf(bob) != 250 {
		t.Fatalf("unexpected balances after transfer: alice=%d bob=%d", BalanceOf(alice), BalanceOf(bob))
	}

	Approve(cross(cur), bob, 100)
	if Allowance(alice, bob) != 100 {
		t.Fatalf("expected allowance 100, got %d", Allowance(alice, bob))
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	TransferFrom(cross(cur), alice, bob, 60)
	if BalanceOf(alice) != 690 || BalanceOf(bob) != 310 || Allowance(alice, bob) != 40 {
		t.Fatalf("unexpected post-TransferFrom state: alice=%d bob=%d allow=%d", BalanceOf(alice), BalanceOf(bob), Allowance(alice, bob))
	}

	rendered := Render("")
	for _, want := range []string{"Smelt Demo Token", "SMLT", "Faucet", "Transfer"} {
		if !strings.Contains(rendered, want) {
			t.Errorf("Render() missing %q:\n%s", want, rendered)
		}
	}
}
