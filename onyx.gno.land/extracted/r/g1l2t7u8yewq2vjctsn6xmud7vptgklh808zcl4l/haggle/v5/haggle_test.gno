package haggle

import (
	"chain"
	"strconv"
	"strings"
	"testing"
)

var (
	seller = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	buyer  = address("g14ch5q26mhx3jk5cxl88t278nper264ces4m8nt")
)

const pkgPath = "gno.land/r/g1l2t7u8yewq2vjctsn6xmud7vptgklh808zcl4l/haggle/v5"

func reset() {
	listings = nil
	openCount, dealCount, tradeVolume = 0, 0, 0
}

func TestDeal(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	id := ListItem(cross(cur), "Old guitar", 700, 1000, 50)
	if id != 1 {
		t.Fatalf("want id 1, got %d", id)
	}

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 900)))
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin("ugnot", 900)))
	res := Haggle(cross(cur), 1, 500, 100)
	if !strings.HasPrefix(res, "deal at ") {
		t.Fatalf("expected a deal, got %q", res)
	}
	l := listings[0]
	tk := l.Talks[0]
	// round 4: ask 850, bid 800 ; round 5: ask 800, bid 900 -> deal at 850
	if tk.Price != 850 || l.Status != Sold {
		t.Fatalf("want price 850 sold, got %d %s\n%v", tk.Price, l.Status, tk.Rounds)
	}
	if tk.Price < l.Floor || tk.Price > tk.Ceiling {
		t.Fatalf("price outside limits")
	}
	if !VerifyLog(1, 1) {
		t.Fatalf("log hash should verify")
	}
	if !strings.Contains(Render(""), "**1** listings, **0** open, **1** deals, **850** ugnot traded") {
		t.Fatalf("bad stats:\n%s", Render(""))
	}
	if !strings.Contains(Render("1"), "deal at **850 ugnot**") {
		t.Fatalf("render missing deal:\n%s", Render("1"))
	}
}

func TestNoDeal(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Rare card", 2000, 3000, 100)

	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin("ugnot", 1500)))
	res := Haggle(cross(cur), 1, 1000, 100)
	if !strings.HasPrefix(res, "no deal") {
		t.Fatalf("expected no deal, got %q", res)
	}
	if !strings.Contains(Render("1"), "buyer refunded 1500 ugnot") {
		t.Fatalf("render missing refund:\n%s", Render("1"))
	}
	if listings[0].Status != Open {
		t.Fatalf("listing should stay open")
	}
}

func TestRenderEmpty(t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No listings yet") {
		t.Fatalf("bad empty render")
	}
}

func TestCancel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	ListItem(cross(cur), "Old lamp", 100, 200, 10)
	Cancel(cross(cur), 1)
	if listings[0].Status != Cancelled {
		t.Fatalf("listing should be cancelled")
	}
	if !strings.Contains(Render(""), "cancelled") {
		t.Fatalf("home should show cancelled:\n%s", Render(""))
	}
}

func TestBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	mustPanic(t, "markdown in name", func() { ListItem(cross(cur), "bike | [x](y)", 100, 200, 10) })
	mustPanic(t, "newline in name", func() { ListItem(cross(cur), "bike\n# hi", 100, 200, 10) })
	mustPanic(t, "huge step", func() { ListItem(cross(cur), "bike", 100, 200, 9_000_000_000_000_000_000) })
	mustPanic(t, "ask below floor", func() { ListItem(cross(cur), "bike", 300, 200, 10) })
	ListItem(cross(cur), "Old bike", 100, 200, 10)
	mustPanic(t, "self haggle", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 150)))
		Haggle(cross(cur), 1, 100, 10)
	})
	testing.SetRealm(testing.NewUserRealm(buyer))
	mustPanic(t, "no coins", func() {
		testing.SetOriginSend(chain.Coins{})
		Haggle(cross(cur), 1, 100, 10)
	})
	mustPanic(t, "wrong listing", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 150)))
		Haggle(cross(cur), 9, 100, 10)
	})
	mustPanic(t, "cancel by buyer", func() { Cancel(cross(cur), 1) })
}

// mustPanic checks that f aborts. revive catches aborts that cross realms.
func mustPanic(t *testing.T, name string, f func()) {
	if ex := revive(f); ex == nil {
		t.Errorf("%s: expected an abort", name)
	}
}

func TestPagingAndTryCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(seller))
	for i := 0; i < 25; i++ {
		ListItem(cross(cur), "Item "+strconv.Itoa(i+1), 2000, 3000, 100)
	}
	home := Render("")
	if !strings.Contains(home, "**25** listings, **25** open") || !strings.Contains(home, "Item 25") ||
		strings.Contains(home, "| Item 5 |") || !strings.Contains(home, "Showing the newest 20") {
		t.Fatalf("bad paging:\n%s", home)
	}
	// many buyers haggle (and fail) on listing 1
	for i := 0; i < 8; i++ {
		b := testing.NewUserRealm(address("g1" + strings.Repeat(string(rune('a'+i)), 38)))
		testing.SetRealm(b)
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
		testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin("ugnot", 1500)))
		Haggle(cross(cur), 1, 1000, 100)
	}
	page := Render("1")
	if !strings.Contains(page, "3 older negotiations not shown") || !strings.Contains(page, "## Negotiation 8") ||
		strings.Contains(page, "## Negotiation 3\n") {
		t.Fatalf("bad listing paging:\n%s", page)
	}
	// one buyer gets maxTries attempts per listing, then is stopped
	testing.SetRealm(testing.NewUserRealm(buyer))
	for i := 0; i < maxTries; i++ {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
		testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin("ugnot", 1500)))
		Haggle(cross(cur), 3, 1000, 100)
	}
	mustPanic(t, "try cap", func() {
		testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1500)))
		Haggle(cross(cur), 3, 1000, 100)
	})
	// that buyer can still haggle on a different listing
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2500)))
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.NewCoins(chain.NewCoin("ugnot", 2500)))
	if res := Haggle(cross(cur), 4, 2000, 100); !strings.HasPrefix(res, "deal at ") {
		t.Fatalf("other listing should still work, got %q", res)
	}
	testing.SetRealm(testing.NewUserRealm(seller))
	Cancel(cross(cur), 2)
	if !strings.Contains(Render(""), "**23** open") {
		t.Fatalf("open count should drop after cancel")
	}
}
