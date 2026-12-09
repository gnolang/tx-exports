package tankardv2

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

var (
	alice   = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob     = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	carol   = address("g1d3kq2ztzpqfl4xgqsa5w0pqf9st9x5qv26xjses")
	dave    = address("g1ycmjjxmkt0gpy3p5lyfg6ffy6hx9dr6vwtt3q4")
	creator = address("g1ju8hqqcxsrcuvjwre5r5qgx4rh5rd8nzr5q4we")
)

var realmAddr = chain.PackageAddress("gno.land/r/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankardv2")

func fund(u address, amount int64) {
	testing.IssueCoins(u, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func bal(u address) int64 { return banker.NewReadonlyBanker().GetCoin(u, "ugnot") }

func expectAbort(t *testing.T, rlm realm, u address, name string, f func(realm)) {
	t.Helper()
	if r := revive(func() {
		testing.SetRealm(testing.NewUserRealm(u))
		f(cross(rlm))
	}); r == nil {
		t.Fatalf("expected abort: %s", name)
	}
}

func openMarket(cur realm, t *testing.T, challenge int64) uint64 {
	t.Helper()
	fund(creator, 5000000)
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: CreatorBond}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: CreatorBond}})
	return CreateMarket(cross(cur), "Will it rain in Tortuga on Friday?", "Yes,No", "weather", "weather.example", time.Now().Add(time.Hour).Unix(), 1000, challenge)
}

func betAs(cur realm, u address, mid uint64, outcome int, amount int64) {
	fund(u, amount)
	testing.SetRealm(testing.NewUserRealm(u))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
	Bet(cross(cur), mid, outcome)
}

func propose(cur realm, u address, mid uint64, outcome int, bond int64) {
	fund(u, bond)
	testing.SetRealm(testing.NewUserRealm(u))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bond}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: bond}})
	Propose(cross(cur), mid, outcome, "checked the harbor almanac")
}

func dispute(cur realm, u address, mid uint64, outcome int, bond int64) {
	fund(u, bond)
	testing.SetRealm(testing.NewUserRealm(u))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: bond}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: bond}})
	Dispute(cross(cur), mid, outcome, "the almanac is wrong")
}

func TestPermissionlessCreateNeedsBond(cur realm, t *testing.T) {
	expectAbort(t, cur, creator, "no bond", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5}})
		CreateMarket(cur, "Q will it be?", "Yes,No", "c", "s", time.Now().Add(time.Hour).Unix(), 1000, 600)
	})
	expectAbort(t, cur, creator, "bad window", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: CreatorBond}})
		CreateMarket(cur, "Q will it be?", "Yes,No", "c", "s", time.Now().Add(time.Hour).Unix(), 1000, 10)
	})
}

func TestUndisputedSettlement(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 3000000)
	betAs(cur, bob, mid, 1, 1000000)

	expectAbort(t, cur, carol, "propose before close", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: ProposeBond}})
		Propose(cur, mid, 0, "early")
	})
	testing.SkipHeights(800)

	expectAbort(t, cur, carol, "bond too small", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 5}})
		Propose(cur, mid, 0, "cheap")
	})
	cBefore := bal(creator)
	propose(cur, carol, mid, 0, ProposeBond)
	if PhaseName(GetMarket(mid), GetSettle(mid)) != "proposed" {
		t.Fatal("should be proposed")
	}
	expectAbort(t, cur, dave, "finalize in window", func(cur realm) { Finalize(cur, mid) })
	expectAbort(t, cur, carol, "self dispute", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: ProposeBond}})
		Dispute(cur, mid, 1, "x")
	})

	testing.SkipHeights(200) // past the 600s window
	carolBefore := bal(carol)
	testing.SetRealm(testing.NewUserRealm(dave))
	Finalize(cross(cur), mid)

	m := GetMarket(mid)
	if m.Status != pm.Resolved || m.WinningOutcome != 0 {
		t.Fatalf("not resolved: %v", m.Status)
	}
	// losing pool 1 GNOT, fee 20000: creator 5000, proposer 5000, house 10000
	if bal(creator) != cBefore+CreatorBond+5000 {
		t.Fatalf("creator refund+cut wrong: %d", bal(creator)-cBefore)
	}
	if bal(carol) != carolBefore+ProposeBond+5000 {
		t.Fatalf("proposer bond+cut wrong: %d", bal(carol)-carolBefore)
	}
	before := bal(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Claim(cross(cur), mid)
	if want := int64(3000000 + 980000); got != want {
		t.Fatalf("alice payout %d want %d", got, want)
	}
	if bal(alice) != before+got {
		t.Fatal("payout did not land")
	}
	expectAbort(t, cur, bob, "loser claim", func(cur realm) { Claim(cur, mid) })
	expectAbort(t, cur, alice, "double claim", func(cur realm) { Claim(cur, mid) })

	p := ProfileOf(alice)
	if p.Won < 1 || p.Net <= 0 {
		t.Fatalf("alice profile: %+v", p)
	}
	if ProfileOf(bob).Lost < 1 {
		t.Fatal("bob should have a loss")
	}
}

func TestDisputeProposerRight(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 2000000)
	betAs(cur, bob, mid, 1, 2000000)
	testing.SkipHeights(800)
	propose(cur, carol, mid, 0, ProposeBond)
	expectAbort(t, cur, dave, "dispute with small bond", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Dispute(cur, mid, 1, "x")
	})
	expectAbort(t, cur, dave, "dispute same outcome", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: ProposeBond}})
		Dispute(cur, mid, 0, "x")
	})
	dispute(cur, dave, mid, 1, ProposeBond)
	if PhaseName(GetMarket(mid), GetSettle(mid)) != "disputed" {
		t.Fatal("should be disputed")
	}
	expectAbort(t, cur, alice, "non-admin rule", func(cur realm) { Rule(cur, mid, 0, "nope") })
	expectAbort(t, cur, dave, "finalize disputed", func(cur realm) { Finalize(cur, mid) })

	carolBefore := bal(carol)
	daveBefore := bal(dave)
	testing.SetRealm(testing.NewUserRealm(admin))
	Rule(cross(cur), mid, 0, "the almanac was right")
	// fee on 2 GNOT losing pool = 40000, solver cut 10000
	if bal(carol) != carolBefore+2*ProposeBond+10000 {
		t.Fatalf("proposer should take both bonds+cut, got %d", bal(carol)-carolBefore)
	}
	if bal(dave) != daveBefore {
		t.Fatal("disputer should lose the bond")
	}
	if m := GetMarket(mid); m.Status != pm.Resolved || m.WinningOutcome != 0 {
		t.Fatal("should resolve for the proposal")
	}
}

func TestDisputeDisputerRight(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 2000000)
	betAs(cur, bob, mid, 1, 2000000)
	testing.SkipHeights(800)
	propose(cur, carol, mid, 0, ProposeBond)
	dispute(cur, dave, mid, 1, 2*ProposeBond)
	daveBefore := bal(dave)
	testing.SetRealm(testing.NewUserRealm(admin))
	Rule(cross(cur), mid, 1, "No it did not rain")
	if bal(dave) != daveBefore+ProposeBond+2*ProposeBond+10000 {
		t.Fatalf("disputer should win both bonds+cut, got %d", bal(dave)-daveBefore)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if got := Claim(cross(cur), mid); got <= 2000000 {
		t.Fatalf("bob should win: %d", got)
	}
}

func TestCourtVoidReturnsBonds(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 1000000)
	betAs(cur, bob, mid, 1, 1000000)
	testing.SkipHeights(800)
	propose(cur, carol, mid, 0, ProposeBond)
	dispute(cur, dave, mid, 1, ProposeBond)
	c0, d0 := bal(carol), bal(dave)
	testing.SetRealm(testing.NewUserRealm(admin))
	RuleVoid(cross(cur), mid, "question was ambiguous")
	if bal(carol) != c0+ProposeBond || bal(dave) != d0+ProposeBond {
		t.Fatal("bonds not returned")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if Claim(cross(cur), mid) != 1000000 {
		t.Fatal("alice refund wrong")
	}
}

func TestVoidExpiredNoProposal(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 1000000)
	testing.SkipHeights(800)
	expectAbort(t, cur, dave, "void too early", func(cur realm) { VoidExpired(cur, mid) })
	testing.SkipHeights(130000) // past 7 days
	t0 := TreasuryTotal()
	testing.SetRealm(testing.NewUserRealm(dave))
	VoidExpired(cross(cur), mid)
	if GetMarket(mid).Status != pm.Void {
		t.Fatal("should be void")
	}
	if TreasuryTotal() != t0+CreatorBond {
		t.Fatal("creator bond should be forfeited")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if Claim(cross(cur), mid) != 1000000 {
		t.Fatal("refund wrong")
	}
}

func TestEmptyWinningPoolVoids(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 1000000)
	testing.SkipHeights(800)
	propose(cur, carol, mid, 1, ProposeBond) // nobody backed "No"
	testing.SkipHeights(200)
	testing.SetRealm(testing.NewUserRealm(dave))
	Finalize(cross(cur), mid)
	if GetMarket(mid).Status != pm.Void {
		t.Fatal("stranded pot must void")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if Claim(cross(cur), mid) != 1000000 {
		t.Fatal("refund wrong")
	}
}

func TestViewsAndRender(cur realm, t *testing.T) {
	mid := openMarket(cur, t, 600)
	betAs(cur, alice, mid, 0, 2000000)
	betAs(cur, bob, mid, 1, 1000000)
	mj := MarketJSON(mid, alice)
	for _, k := range []string{`"phase":"betting"`, `"challengeSecs":600`, `"proposal":null`, `"history":[`, `"myStake":2000000`} {
		if !strings.Contains(mj, k) {
			t.Fatalf("market json missing %s: %s", k, mj)
		}
	}
	if !strings.Contains(BoardJSON(), `"markets":[`) || !strings.Contains(ActivityJSON(), `"kind":"bet"`) {
		t.Fatal("board/activity json")
	}
	if !strings.Contains(LeaderboardJSON(5), `"leaders"`) || !strings.Contains(ProfileJSON(alice), `"profile"`) {
		t.Fatal("leader/profile json")
	}
	if !strings.Contains(Render(""), "Tavern Court") || !strings.Contains(Render("market/"+uitoa(mid)), "Settlement") {
		t.Fatal("render")
	}
	if !strings.Contains(Render("court"), "Court") || !strings.Contains(Render("leaders"), "regulars") {
		t.Fatal("render court/leaders")
	}
	if !strings.Contains(MarketJSON(9999, alice), "error") {
		t.Fatal("missing market")
	}
}
