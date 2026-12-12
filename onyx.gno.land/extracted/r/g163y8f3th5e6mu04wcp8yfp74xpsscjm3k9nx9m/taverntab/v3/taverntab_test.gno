package taverntab

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	host = address("g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m")
	mina = address("g1r9m6506ufc8uzqleeqfxl90x2ksrjhxh5fu8zu")
	jun  = address("g1c95ztnfg705qccua0z2l9gy3r2d5u90a5tt28m")
)

var (
	hostRealm = testing.NewUserRealm(host)
	minaRealm = testing.NewUserRealm(mina)
	junRealm  = testing.NewUserRealm(jun)
)

func reset() {
	tabs = avl.Tree{}
	nextID = 0
}

func fundRealm(ugnot int64) {
	testing.IssueCoins(chain.PackageAddress(RealmPath), chain.Coins{{"ugnot", ugnot}})
}

func TestOpenTab(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Friday night")
	if id != 1 {
		t.Fatalf("id = %d, want 1", id)
	}
	if TabCount() != 1 {
		t.Fatalf("count = %d, want 1", TabCount())
	}
	out := Render("")
	if !strings.Contains(out, "Friday night") {
		t.Fatalf("index missing the tab:\n%s", out)
	}
	page := Render("tab/1")
	for _, want := range []string{"Friday night", "The bill", "g163y8", "Add a round"} {
		if !strings.Contains(page, want) {
			t.Fatalf("tab page missing %q:\n%s", want, page)
		}
	}
}

func TestJoinAndSplit(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Team dinner")

	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")

	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 25000000, "two rounds of ale") // 25 GNOT, 2 people

	tab := mustTab(id)
	if len(tab.Members) != 2 {
		t.Fatalf("members = %d, want 2", len(tab.Members))
	}
	nets := tab.positions()
	// host paid 25, owes half -> +12.5; mina owes 12.5
	if nets[0].Amount != 12500000 || nets[1].Amount != -12500000 {
		t.Fatalf("nets = %+v", nets)
	}
	page := Render("tab/1")
	if !strings.Contains(page, "Who pays whom") || !strings.Contains(page, "12.50 GNOT") {
		t.Fatalf("page missing settlement:\n%s", page)
	}
}

func TestLateJoinerDoesNotInheritOldRounds(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Owners only")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")

	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 20000000, "first round") // split 2 ways

	testing.SetRealm(junRealm)
	JoinTab(cross(cur), id, "Jun")
	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 9000000, "nightcap") // split 3 ways

	nets := mustTab(id).positions()
	// host: paid 29, share 10+3 = 13 -> +16; mina: share 10+3=13, paid 0 -> -13; jun: share 3 -> -3
	if nets[0].Amount != 16000000 || nets[1].Amount != -13000000 || nets[2].Amount != -3000000 {
		t.Fatalf("nets = %+v", nets)
	}
}

func TestSettleMovesCoinsAndClearsDebt(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Round of GNOT")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")

	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 10000000, "pitcher") // mina owes 5 GNOT

	testing.SetRealm(minaRealm)
	fundRealm(5000000)
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000000}})
	Settle(cross(cur), id, host)

	tab := mustTab(id)
	if len(tab.Payments) != 1 {
		t.Fatalf("payments = %d, want 1", len(tab.Payments))
	}
	if left := len(tab.transfers()); left != 0 {
		t.Fatalf("still %d transfers after settling: %+v", left, tab.transfers())
	}
	page := Render("tab/1")
	if !strings.Contains(page, "All square") {
		t.Fatalf("page should say all square:\n%s", page)
	}
}

func TestSettleRejectsOverpayment(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Cap test")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")
	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 10000000, "pitcher") // owes 5

	testing.SetRealm(minaRealm)
	fundRealm(6000000)
	testing.SetOriginSend(chain.Coins{{"ugnot", 6000000}})
	uassert.AbortsContains(t, cur, "you owe", func() {
		Settle(cross(cur), id, host)
	})
}

func TestCloseNeedsEvenBalances(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Not done")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")
	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 4000000, "snacks")

	uassert.AbortsContains(t, cur, "open balances", func() {
		CloseTab(cross(cur), id)
	})
}

func TestCloseOnlyWhenSquare(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Paid up")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")
	testing.SetRealm(hostRealm)
	AddRound(cross(cur), id, 4000000, "snacks")

	testing.SetRealm(minaRealm)
	fundRealm(2000000)
	testing.SetOriginSend(chain.Coins{{"ugnot", 2000000}})
	Settle(cross(cur), id, host)

	testing.SetRealm(hostRealm)
	CloseTab(cross(cur), id)
	if !mustTab(id).Closed {
		t.Fatalf("tab should be closed")
	}
	if !strings.Contains(Render("tab/1"), "closed") {
		t.Fatalf("render should show closed")
	}
}

func TestOnlyHostCanClose(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(hostRealm)
	id := OpenTab(cross(cur), "Host only")
	testing.SetRealm(minaRealm)
	JoinTab(cross(cur), id, "Mina")

	uassert.AbortsContains(t, cur, "only the host", func() {
		CloseTab(cross(cur), id)
	})
}
