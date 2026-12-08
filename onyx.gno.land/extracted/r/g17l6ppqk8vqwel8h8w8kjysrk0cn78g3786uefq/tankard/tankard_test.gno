package tankard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // random users
	bob   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	carol = address("g1d3kq2ztzpqfl4xgqsa5w0pqf9st9x5qv26xjses")
)

var realmAddr = chain.PackageAddress("gno.land/r/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard")

// createBinary makes a market as admin closing in 1 hour.
func createBinary(cur realm, t *testing.T) uint64 {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(admin))
	return CreateMarket(cross(cur), "Will BTC close above $100k tomorrow?", "Yes,No", "crypto", "coinmarketcap.com", time.Now().Add(time.Hour).Unix(), 1000)
}

func issue(t *testing.T, u address, amount int64) {
	t.Helper()
	testing.IssueCoins(u, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// betAs simulates a maketx call with -send: the user's coins land on the
// realm, and OriginSend reports them.
func betAs(cur realm, t *testing.T, u address, mid uint64, outcome int, amount int64) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(u))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: amount}}) // the deposit
	Bet(cross(cur), mid, outcome)
}

func balanceOf(u address) int64 {
	return banker.NewReadonlyBanker().GetCoin(u, "ugnot")
}

// expectAbort asserts f aborts when crossed into the realm as user u.
// Panics in crossing functions are transaction aborts and need revive, not
// recover. SetRealm is frame-scoped, so it must run in the same frame that
// evaluates cross().
func expectAbort(t *testing.T, rlm realm, u address, name string, f func(realm)) {
	t.Helper()
	if r := revive(func() {
		testing.SetRealm(testing.NewUserRealm(u))
		f(cross(rlm))
	}); r == nil {
		t.Fatalf("expected abort: %s", name)
	}
}

func TestCreateMarketAdminOnly(cur realm, t *testing.T) {
	expectAbort(t, cur, alice, "non-admin create", func(cur realm) {
		CreateMarket(cur, "Q?", "Yes,No", "c", "s", time.Now().Add(time.Hour).Unix(), 1000)
	})
}

func TestFullLifecycle(cur realm, t *testing.T) {
	mid := createBinary(cur, t)
	m := GetMarket(mid)
	if m == nil || m.Question == "" {
		t.Fatal("market not stored")
	}

	issue(t, alice, 5000000)
	issue(t, bob, 5000000)
	issue(t, carol, 2000000)

	betAs(cur, t, alice, mid, 0, 3000000) // 3 on Yes
	betAs(cur, t, bob, mid, 1, 1000000)   // 1 on No
	betAs(cur, t, carol, mid, 0, 1000000) // 1 on Yes

	if m.TotalPool() != 5000000 {
		t.Fatalf("pool: got %d, want 5000000", m.TotalPool())
	}
	if m.DistinctBettors != 3 {
		t.Fatalf("bettors: got %d, want 3", m.DistinctBettors)
	}

	expectAbort(t, cur, admin, "early resolve", func(cur realm) {
		Resolve(cur, mid, 0, "too early")
	})

	testing.SkipHeights(800) // past close

	expectAbort(t, cur, alice, "non-admin resolve", func(cur realm) {
		Resolve(cur, mid, 0, "not the barkeep")
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	Resolve(cross(cur), mid, 0, "BTC closed at 104k")

	// losing pool 1 GNOT -> fee 2% = 20000
	if TreasuryTotal() != 20000 {
		t.Fatalf("treasury: got %d, want 20000", TreasuryTotal())
	}

	expectAbort(t, cur, bob, "loser claim", func(cur realm) {
		Claim(cur, mid)
	})

	beforeAlice := balanceOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Claim(cross(cur), mid)
	want := int64(3000000 + 980000*3000000/4000000)
	if got != want {
		t.Fatalf("alice payout: got %d, want %d", got, want)
	}
	if balanceOf(alice) != beforeAlice+want {
		t.Fatalf("alice balance: got %d, want %d", balanceOf(alice), beforeAlice+want)
	}

	expectAbort(t, cur, alice, "double claim", func(cur realm) {
		Claim(cur, mid)
	})

	testing.SetRealm(testing.NewUserRealm(carol))
	gotCarol := Claim(cross(cur), mid)
	wantCarol := int64(1000000 + 980000*1000000/4000000)
	if gotCarol != wantCarol {
		t.Fatalf("carol payout: got %d, want %d", gotCarol, wantCarol)
	}

	top := TopWinners(10)
	if len(top) == 0 || top[0].Address != alice || top[0].NetWon != 735000 {
		t.Fatalf("leaderboard wrong: %+v", top)
	}

	testing.SetRealm(testing.NewUserRealm(admin))
	w := WithdrawTreasury(cross(cur))
	if w != 20000 {
		t.Fatalf("withdraw: got %d, want 20000", w)
	}
}

func TestVoidRefunds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	mid := CreateMarket(cross(cur), "Will it rain in Tortuga on Friday?", "Yes,No", "weather", "weather.example", time.Now().Add(time.Hour).Unix(), 1000)

	issue(t, alice, 2000000)
	issue(t, bob, 2000000)
	betAs(cur, t, alice, mid, 0, 2000000)
	betAs(cur, t, bob, mid, 1, 2000000)

	testing.SetRealm(testing.NewUserRealm(admin))
	Void(cross(cur), mid, "oracle went missing")

	before := balanceOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Claim(cross(cur), mid)
	if got != 2000000 {
		t.Fatalf("alice refund: got %d, want 2000000", got)
	}
	if balanceOf(alice) != before+2000000 {
		t.Fatal("refund did not land")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if got := Claim(cross(cur), mid); got != 2000000 {
		t.Fatalf("bob refund: got %d, want 2000000", got)
	}
	// void pays no fee
	if m := GetMarket(mid); m.FeeCollected != 0 {
		t.Fatal("void collected a fee")
	}
}

func TestBetValidation(cur realm, t *testing.T) {
	mid := createBinary(cur, t)
	issue(t, alice, 10000000)

	expectAbort(t, cur, alice, "below min", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 999}})
		Bet(cur, mid, 0)
	})
	expectAbort(t, cur, alice, "bad outcome", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
		Bet(cur, mid, 5)
	})
	expectAbort(t, cur, alice, "wrong denom", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "foo", Amount: 1000}})
		Bet(cur, mid, 0)
	})
	testing.SkipHeights(800) // past close
	expectAbort(t, cur, alice, "after close", func(cur realm) {
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
		Bet(cur, mid, 0)
	})
}

func TestRenderAndViews(cur realm, t *testing.T) {
	mid := createBinary(cur, t)
	issue(t, alice, 5000000)
	betAs(cur, t, alice, mid, 0, 2000000)

	board := Render("")
	if !strings.Contains(board, "Tankard") || !strings.Contains(board, "BTC") {
		t.Fatalf("board missing content: %s", board)
	}
	if !strings.Contains(Render("/leaderboard"), "leaderboard") {
		t.Fatal("leaderboard render")
	}
	j := BoardJSON()
	if !strings.Contains(j, `"question":"Will BTC close above $100k tomorrow?"`) {
		t.Fatalf("board json: %s", j)
	}
	pj := PositionsJSON(mid, alice)
	if !strings.Contains(pj, `"positions":[2000000,0]`) {
		t.Fatalf("positions json: %s", pj)
	}
	if m := GetMarket(mid); m.Status != pm.Open {
		t.Fatal("market should be open")
	}
}
