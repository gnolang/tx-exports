package tollbooth

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const (
	alice address = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   address = "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"
	agent address = "g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c"
)

func aborts(cur realm, t *testing.T, name string, f func()) {
	t.Helper()
	if !uassert.AbortsContains(t, cur, "", f, name) {
		t.Fatalf("%s: expected abort", name)
	}
}

func TestFlow(cur realm, t *testing.T) {
	// provider = bob
	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterProvider(cross(cur), "market", 1000)
	aborts(cur, t, "dup name", func() { RegisterProvider(cross(cur), "market", 5) })
	aborts(cur, t, "bad name", func() { RegisterProvider(cross(cur), "Bad Name", 5) })

	// owner = alice deposits
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(alice, chain.Coins{{Denom: "ugnot", Amount: 5_000_000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2_000_000}})
	Deposit(cross(cur))
	if BalanceOf(alice) != 2_000_000 {
		t.Fatal("deposit")
	}
	Authorize(cross(cur), agent, 5000, 8000)

	// agent pays 3 units = 3000
	testing.SetRealm(testing.NewUserRealm(agent))
	got := Charge(cross(cur), alice, "market", 3, "call-1")
	if got != 3000 || !IsPaid("market", "call-1", 3000) {
		t.Fatal("charge/IsPaid")
	}
	if IsPaid("market", "call-1", 3001) || IsPaid("market", "nope", 1) || IsPaid("ghost", "call-1", 1) {
		t.Fatal("false positive")
	}
	// guardrails: per-call, replay, daily
	aborts(cur, t, "per call", func() { Charge(cross(cur), alice, "market", 6, "call-2") })
	aborts(cur, t, "replay", func() { Charge(cross(cur), alice, "market", 1, "call-1") })
	Charge(cross(cur), alice, "market", 5, "call-3")
	aborts(cur, t, "daily cap", func() { Charge(cross(cur), alice, "market", 1, "call-4") })

	// unauthorized stranger
	testing.SetRealm(testing.NewUserRealm(bob))
	aborts(cur, t, "stranger", func() { Charge(cross(cur), alice, "market", 1, "call-5") })

	// revoke
	testing.SetRealm(testing.NewUserRealm(alice))
	Revoke(cross(cur), agent)
	testing.SetRealm(testing.NewUserRealm(agent))
	aborts(cur, t, "revoked", func() { Charge(cross(cur), alice, "market", 1, "call-6") })

	if !ledger.CheckInvariant() {
		t.Fatal("invariant")
	}
}

func TestDepositRejectsWrongDenom(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "other", Amount: 5}})
	aborts(cur, t, "denom", func() { Deposit(cross(cur)) })
}

func TestRender(t *testing.T) {
	for _, p := range []string{"", "u/" + string(alice), "p/market", "p/ghost", "zzz"} {
		if Render(p) == "" {
			t.Fatalf("empty render for %q", p)
		}
	}
	if !strings.Contains(Render("u/"+string(alice)), "data:image/svg+xml;base64,") {
		t.Fatal("user dashboard must embed svg")
	}
	if fmtGnot(1_500_000) != "1.5" || fmtGnot(5) != "0.000005" || fmtGnot(2_000_000) != "2" {
		t.Fatal("fmtGnot")
	}
}
