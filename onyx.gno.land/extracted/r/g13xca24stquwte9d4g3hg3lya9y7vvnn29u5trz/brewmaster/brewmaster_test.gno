package brewmaster

import (
	"strings"
	"testing"

	"chain"
)

var (
	alice = address("g1alice00000000000000000000000000000000")
	bob   = address("g1bob0000000000000000000000000000000000")
	carol = address("g1carol00000000000000000000000000000000")
	erin  = address("g1erin000000000000000000000000000000000")
)

func resetState() {
	players = map[address]*Player{}
	joined = nil
	totalSrv = 0
}

func mustPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	r := revive(fn) // revive() captures the value passed to panic()
	if r == nil {
		t.Fatalf("expected panic containing %q, got none", want)
	}
	if !strings.Contains(r.(string), want) {
		t.Fatalf("panic %q does not contain %q", r.(string), want)
	}
}

func TestBuyIngredient(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000}})
	BuyIngredient(cross(cur), "hops", 2)
	if players[alice].Inventory["hops"] != 2 {
		t.Fatalf("inventory hops = %d, want 2", players[alice].Inventory["hops"])
	}
	if players[alice].Spent != 2000 {
		t.Fatalf("spent = %d, want 2000", players[alice].Spent)
	}

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999}})
	mustPanic(t, "send exactly 1000ugnot", func() {
		BuyIngredient(cross(cur), "hops", 1)
	})

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	mustPanic(t, "unknown ingredient", func() {
		BuyIngredient(cross(cur), "dragonfruit", 1)
	})
}

func TestStartBrew(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(bob))

	mustPanic(t, "not enough", func() { StartBrew(cross(cur), "ale") })

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	BuyIngredient(cross(cur), "hops", 1)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 800}})
	BuyIngredient(cross(cur), "barley", 1)

	StartBrew(cross(cur), "ale")
	p := players[bob]
	if p.Inventory["hops"] != 0 || len(p.Cellar) != 1 || p.Cellar[0].Recipe != "ale" {
		t.Fatalf("unexpected state after brew: %+v", p)
	}
	if p.Cellar[0].ReadyAt <= 0 {
		t.Fatalf("brew must mature in the future, ReadyAt=%d", p.Cellar[0].ReadyAt)
	}
}

func TestServeOrderFullLoop(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(carol))

	pkgAddr := chain.PackageAddress("gno.land/r/g13xca24stquwte9d4g3hg3lya9y7vvnn29u5trz/brewmaster")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 1000000}})

	for _, ing := range ingredients {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: ing.Price * 4}})
		BuyIngredient(cross(cur), ing.Name, 4)
	}
	_, want := orderFor(players[carol])
	StartBrew(cross(cur), want.Name)

	mustPanic(t, "still maturing", func() { ServeOrder(cross(cur)) })

	players[carol].Cellar[0].ReadyAt = 0
	msg := ServeOrder(cross(cur))
	if !strings.Contains(msg, "loved the") {
		t.Fatalf("serve message: %s", msg)
	}
	p := players[carol]
	if p.Served != 1 || p.Reputation != want.Rep || p.Earned != want.Tip || len(p.Cellar) != 0 {
		t.Fatalf("unexpected state after serve: %+v", p)
	}
}

func TestOrderIsDeterministic(cur realm, t *testing.T) {
	defer resetState()
	a, b := MyOrder(carol), MyOrder(carol)
	if a != b || !strings.Contains(a, "wants") {
		t.Fatalf("order not deterministic: %q vs %q", a, b)
	}
}

func TestRenderAndLeaderboard(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(erin))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	BuyIngredient(cross(cur), "hops", 1)
	players[erin].Reputation = 5

	out := Render("")
	for _, want := range []string{"Gnome's Brewmaster", "leaderboard", shortAddr(erin)} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render missing %q", want)
		}
	}
	if !strings.Contains(MyTavern(erin), "Reputation 5") {
		t.Fatalf("MyTavern: %s", MyTavern(erin))
	}
}
