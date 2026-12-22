package sealedlot

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot"
	"gno.land/p/nt/testutils/v0"
)

var (
	sellerAddr = testutils.TestAddress("seller")
	aliceAddr  = testutils.TestAddress("alice")
	bobAddr    = testutils.TestAddress("bob")
)

func realmAddr() address {
	return realmAddress()
}

func ugnot(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

// send makes the next call carry deposit ugnot to the realm. The caller is
// set with testing.SetRealm in the test body: a realm switch made inside a
// helper ends when the helper returns.
func send(deposit int64) {
	if deposit > 0 {
		testing.SetOriginSend(chain.Coins{{"ugnot", deposit}})
		testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", deposit}})
	} else {
		testing.SetOriginSend(nil)
	}
}

func TestFullAuctionMovesCoins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	send(0)
	id := Open(cross(cur), "First edition", 1000, 5, 5)

	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	send(9000)
	Bid(cross(cur), id, sealedlot.Commitment(id, aliceAddr, 7000, "a-salt"))
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	send(4000)
	Bid(cross(cur), id, sealedlot.Commitment(id, bobAddr, 4000, "b-salt"))

	if !strings.Contains(Render(""), "solvent") {
		t.Fatalf("the home page should report the realm as solvent")
	}
	if got := Owed(); got != 13000 {
		t.Fatalf("the realm should owe the 13000 held in deposits, got %d", got)
	}

	testing.SkipHeights(6)
	testing.SetRealm(testing.NewUserRealm(aliceAddr))
	send(0)
	Reveal(cross(cur), id, 7000, "a-salt")
	testing.SetRealm(testing.NewUserRealm(bobAddr))
	send(0)
	Reveal(cross(cur), id, 4000, "b-salt")

	testing.SkipHeights(5)
	Settle(cross(cur), id)

	page := Render("lot/" + itoa(id))
	if !strings.Contains(page, "won and paid 0.004 GNOT") {
		t.Fatalf("alice should win at bob's 4000 ugnot:\n%s", page)
	}

	for _, c := range []struct {
		who  address
		want int64
	}{{sellerAddr, 4000}, {aliceAddr, 5000}, {bobAddr, 4000}} {
		before := ugnot(c.who)
		testing.SetRealm(testing.NewUserRealm(c.who))
		send(0)
		got := Withdraw(cross(cur))
		if got != c.want || ugnot(c.who)-before != c.want {
			t.Fatalf("%s should withdraw %d, got %d (balance moved %d)", c.who, c.want, got, ugnot(c.who)-before)
		}
	}
	if Owed() != 0 || ugnot(realmAddr()) != 0 {
		t.Fatalf("after all withdrawals the realm owes %d and holds %d", Owed(), ugnot(realmAddr()))
	}
}

func TestDepositAcceptsOnlyUgnot(t *testing.T) {
	if n, err := depositOf(chain.Coins{{"ugnot", 500}}); err != nil || n != 500 {
		t.Fatalf("a ugnot deposit should pass, got %d %v", n, err)
	}
	if _, err := depositOf(chain.Coins{{"ugnot", 500}, {"foo", 10}}); err != errDenom {
		t.Fatalf("a deposit with another coin must be refused, got %v", err)
	}
}

func TestTitleCannotInjectMarkdown(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	send(0)
	Open(cross(cur), "evil](http://x) | <script>", 0, 5, 5)
	home := Render("")
	if strings.Contains(home, "<script>") || strings.Contains(home, "](http://x)") {
		t.Fatalf("a title must not add links or tags to the page:\n%s", home)
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}

var _ = runtime.ChainHeight
