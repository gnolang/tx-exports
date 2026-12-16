package tabkeeper2

import (
	"chain"
	"strings"
	"testing"
)

var (
	host  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	alice = address("g1vd5xzunv09047h6lta047h6lta047h6lhsyveh")
	bob   = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	carol = address("g1wdjkuer9wg647h6lta047h6lta047h6l5p6k3k")
)

func reset() { tabs = nil }

func asUser(cur realm, who address) {
	testing.SetRealm(testing.NewUserRealm(who))
}

func TestOpenAndSettle(cur realm, t *testing.T) {
	reset()
	asUser(cur, host)
	id := OpenTab(cross(cur), "Friday round", 3000000, 3)
	if id != 0 || TabCount() != 1 {
		t.Fatalf("id=%d count=%d", id, TabCount())
	}
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1vc0hc4qpnwzgtrns0gsd7ywaqq4ht6gqh48zt9/tabkeeper2"), chain.Coins{{"ugnot", 3000000}})
	for _, guest := range []address{alice, bob, carol} {
		asUser(cur, guest)
		testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
		PayShare(cross(cur), id)
	}
	if !tabs[id].Settled || tabs[id].Paid != 3 {
		t.Fatalf("not settled: %+v", tabs[id])
	}
}

func TestCancelRefunds(cur realm, t *testing.T) {
	reset()
	asUser(cur, host)
	id := OpenTab(cross(cur), "Lunch", 2000000, 2)
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1vc0hc4qpnwzgtrns0gsd7ywaqq4ht6gqh48zt9/tabkeeper2"), chain.Coins{{"ugnot", 1000000}})
	asUser(cur, alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	PayShare(cross(cur), id)
	asUser(cur, host)
	CancelTab(cross(cur), id)
	if !tabs[id].Closed {
		t.Fatal("tab not closed")
	}
}

func TestShareMath(cur realm, t *testing.T) {
	reset()
	asUser(cur, host)
	id := OpenTab(cross(cur), "Math", 5000000, 5)
	if tabs[id].Share != 1000000 {
		t.Fatalf("share=%d", tabs[id].Share)
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	asUser(cur, host)
	OpenTab(cross(cur), "Demo tab", 4000000, 4)
	out := Render("")
	if !strings.Contains(out, "Demo tab") || !strings.Contains(out, "0/4") {
		t.Fatalf("render missing tab: %s", out)
	}
}
