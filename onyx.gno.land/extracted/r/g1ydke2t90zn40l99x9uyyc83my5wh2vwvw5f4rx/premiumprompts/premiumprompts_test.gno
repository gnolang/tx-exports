package premiumprompts

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const (
	author address = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	buyer  address = "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"
)

func aborts(cur realm, t *testing.T, name string, f func()) {
	t.Helper()
	if !uassert.AbortsContains(t, cur, "", f, name) {
		t.Fatalf("%s: expected abort", name)
	}
}

func TestPublishBuyRead(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(author))
	id := Publish(cross(cur), "Cold email", "SECRET BODY", 5000)

	testing.SetRealm(testing.NewUserRealm(buyer))
	aborts(cur, t, "locked read", func() { Read(cross(cur), id) })
	aborts(cur, t, "no balance", func() { Buy(cross(cur), id) })

	testing.IssueCoins(buyer, chain.Coins{{Denom: "ugnot", Amount: 20_000}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 20_000}})
	Deposit(cross(cur))
	Buy(cross(cur), id)
	aborts(cur, t, "double buy", func() { Buy(cross(cur), id) })
	if Read(cross(cur), id) != "SECRET BODY" {
		t.Fatal("read after buy")
	}
	if BalanceOf(buyer) != 15_000 || BalanceOf(author) != 5000 || !ledger.CheckInvariant() {
		t.Fatal("balances")
	}
	if strings.Contains(Render(""), "SECRET") {
		t.Fatal("render must not leak body")
	}
	aborts(cur, t, "bad id", func() { Read(cross(cur), 99) })
}
