package oracleboard

import (
	"fmt"
	"strings"
	"testing"
	"time"
)

var (
	alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	bob   = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	carol = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
)

const baseTime = int64(2000000000)

func resetState() {
	markets = nil
	setNow(baseTime)
}

func setNow(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

// expectAbort runs f, which must cross into the realm, and checks that it
// aborts with exactly want. Crossing panics surface as aborts, so revive()
// is used instead of recover().
func expectAbort(t *testing.T, want string, f func()) {
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort %q, got none", want)
	}
	if got := fmt.Sprintf("%v", r); got != want {
		t.Fatalf("expected abort %q, got %q", want, got)
	}
}

func TestCreateMarket(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	id := CreateMarket(cross(cur), "Will it rain tomorrow?", baseTime+3600)
	if id != 1 {
		t.Fatalf("expected market id 1, got %d", id)
	}
	m := markets[0]
	if m.ID != 1 || m.Question != "Will it rain tomorrow?" || m.Creator != alice {
		t.Fatalf("market fields not stored correctly: %+v", m)
	}
	if m.Deadline != baseTime+3600 || m.Resolved || m.Outcome {
		t.Fatalf("market deadline/status wrong: %+v", m)
	}
	if m.TotalYes != 0 || m.TotalNo != 0 {
		t.Fatalf("new market pools should be zero")
	}

	// IDs are sequential.
	id2 := CreateMarket(cross(cur), "Second market?", baseTime+7200)
	if id2 != 2 {
		t.Fatalf("expected market id 2, got %d", id2)
	}

	expectAbort(t, "question must not be empty", func() {
		CreateMarket(cross(cur), "", baseTime+3600)
	})
	expectAbort(t, "deadline must be in the future", func() {
		CreateMarket(cross(cur), "Too late?", baseTime)
	})
}

func TestStakeHappyPath(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Will GNO hit 1 USD?", baseTime+3600)

	testing.SetRealm(testing.NewUserRealm(alice))
	Stake(cross(cur), id, true, 100)
	Stake(cross(cur), id, true, 50)
	testing.SetRealm(testing.NewUserRealm(bob))
	Stake(cross(cur), id, false, 75)

	m := markets[id-1]
	if m.TotalYes != 150 || m.TotalNo != 75 {
		t.Fatalf("pools wrong: yes=%d no=%d", m.TotalYes, m.TotalNo)
	}
	ap := m.Positions[alice]
	if ap == nil || ap.YesAmount != 150 || ap.NoAmount != 0 {
		t.Fatalf("alice position wrong: %+v", ap)
	}
	bp := m.Positions[bob]
	if bp == nil || bp.YesAmount != 0 || bp.NoAmount != 75 {
		t.Fatalf("bob position wrong: %+v", bp)
	}
}

func TestResolveAndClaim(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Will the proposal pass?", baseTime+3600)

	testing.SetRealm(testing.NewUserRealm(alice))
	Stake(cross(cur), id, true, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	Stake(cross(cur), id, false, 50)
	testing.SetRealm(testing.NewUserRealm(carol))
	Stake(cross(cur), id, true, 300)

	// Resolve before the deadline must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "market deadline has not passed", func() {
		Resolve(cross(cur), id, true)
	})

	// Move to the deadline and resolve.
	setNow(baseTime + 3600)
	testing.SetRealm(testing.NewUserRealm(alice))
	Resolve(cross(cur), id, true)

	m := markets[id-1]
	if !m.Resolved || !m.Outcome {
		t.Fatalf("market should be resolved YES: %+v", m)
	}

	// Total pool 450, winning (YES) pool 400.
	// alice: 100 * 450 / 400 = 112
	// carol: 300 * 450 / 400 = 337
	testing.SetRealm(testing.NewUserRealm(alice))
	if payout := Claim(cross(cur), id); payout != 112 {
		t.Fatalf("alice payout: expected 112, got %d", payout)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	if payout := Claim(cross(cur), id); payout != 337 {
		t.Fatalf("carol payout: expected 337, got %d", payout)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if payout := Claim(cross(cur), id); payout != 0 {
		t.Fatalf("loser payout: expected 0, got %d", payout)
	}

	// Double claims are rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	expectAbort(t, "already claimed", func() {
		Claim(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "already claimed", func() {
		Claim(cross(cur), id)
	})
}

func TestResolveGuards(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Guarded market?", baseTime+3600)

	// Non-creator cannot resolve, even after the deadline.
	setNow(baseTime + 3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "only the market creator can resolve", func() {
		Resolve(cross(cur), id, false)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Resolve(cross(cur), id, false)

	// Cannot resolve twice.
	expectAbort(t, "market already resolved", func() {
		Resolve(cross(cur), id, true)
	})
}

func TestStakeGuards(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Stake guards?", baseTime+3600)

	expectAbort(t, "unknown market", func() {
		Stake(cross(cur), 99, true, 10)
	})
	expectAbort(t, "stake amount must be positive", func() {
		Stake(cross(cur), id, true, 0)
	})
	expectAbort(t, "stake amount must be positive", func() {
		Stake(cross(cur), id, false, -5)
	})

	// Staking at or after the deadline is rejected.
	setNow(baseTime + 3600)
	expectAbort(t, "market deadline has passed", func() {
		Stake(cross(cur), id, true, 10)
	})

	// Staking after resolution is rejected.
	testing.SetRealm(testing.NewUserRealm(alice))
	Resolve(cross(cur), id, true)
	expectAbort(t, "market already resolved", func() {
		Stake(cross(cur), id, true, 10)
	})
}

func TestClaimGuards(cur realm, t *testing.T) {
	resetState()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Claim guards?", baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectAbort(t, "market not resolved yet", func() {
		Claim(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Stake(cross(cur), id, true, 10)
	setNow(baseTime + 3600)
	Resolve(cross(cur), id, true)

	testing.SetRealm(testing.NewUserRealm(carol))
	expectAbort(t, "no position in this market", func() {
		Claim(cross(cur), id)
	})
	expectAbort(t, "unknown market", func() {
		Claim(cross(cur), 42)
	})
}

func TestRender(cur realm, t *testing.T) {
	resetState()

	if out := Render(""); !strings.Contains(out, "No markets yet") {
		t.Fatalf("empty render should say no markets: %q", out)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateMarket(cross(cur), "Render me?", baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	Stake(cross(cur), id, false, 42)

	list := Render("")
	if !strings.Contains(list, "Render me?") || !strings.Contains(list, "No: 42 ugnot") {
		t.Fatalf("list render missing market data: %q", list)
	}
	if !strings.Contains(list, "open") {
		t.Fatalf("list render missing status: %q", list)
	}

	detail := Render("1")
	if !strings.Contains(detail, "Question:") || !strings.Contains(detail, "Render me?") {
		t.Fatalf("detail render missing question: %q", detail)
	}
	if !strings.Contains(detail, alice.String()) {
		t.Fatalf("detail render missing creator: %q", detail)
	}

	if out := Render("999"); !strings.Contains(out, "Market not found") {
		t.Fatalf("unknown market render wrong: %q", out)
	}
	if out := Render("abc"); !strings.Contains(out, "Market not found") {
		t.Fatalf("invalid market render wrong: %q", out)
	}
}
