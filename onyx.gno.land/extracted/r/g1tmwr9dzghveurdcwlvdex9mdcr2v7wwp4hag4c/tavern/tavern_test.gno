package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestQuestLifecycleAndEscrowPayout(cur realm, t *testing.T) {
	patron := testutils.TestAddress("patron")
	builder := testutils.TestAddress("builder")
	realmAddr := cur.Address()

	// Seed simulated escrow deposit matching OriginSend for local GnoVM testing.
	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 2_500_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_500_000)})
	testing.SetRealm(testing.NewUserRealm(patron))

	curHeight := runtime.ChainHeight()
	id := PostQuest(cross(cur), "Build GnoWeb RSS Feed", "Render Atom feed for realm posts", "gnoweb,rss", curHeight+100)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(builder))
	ClaimQuest(cross(cur), id, "I will ship this with unit tests")
	SubmitProof(cross(cur), id, "https://github.com/example/gnorss", "abcdef123456")

	testing.SetRealm(testing.NewUserRealm(patron))
	ApproveAndPayout(cross(cur), id)

	summary := GetQuestSummary(id)
	if !strings.Contains(summary, "status=PAID") {
		t.Fatalf("expected PAID status, got %s", summary)
	}
	rep := GetReputation(builder.String())
	if !strings.Contains(rep, "completed=1") || !strings.Contains(rep, "earned=2500000") || !strings.Contains(rep, "xp=350") {
		t.Fatalf("unexpected reputation: %s", rep)
	}

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(builder, "ugnot"); got != 2_500_000 {
		t.Fatalf("expected builder ugnot payout 2500000, got %d", got)
	}
	if rem := ro.GetCoin(realmAddr, "ugnot"); rem != 0 {
		t.Fatalf("expected zero remaining escrow, got %d", rem)
	}

	home := Render("")
	if !strings.Contains(home, "Build GnoWeb RSS Feed") || !strings.Contains(home, ":quest/1") {
		t.Fatalf("unexpected home render: %s", home)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "https://github.com/example/gnorss") {
		t.Fatalf("expected proof link in detail render, got %s", detail)
	}
	lb := Render("leaderboard")
	if !strings.Contains(lb, builder.String()) {
		t.Fatalf("expected builder on leaderboard, got %s", lb)
	}
}

func TestCancelExpiredQuestRefundsPatron(cur realm, t *testing.T) {
	patron := testutils.TestAddress("patron2")
	realmAddr := cur.Address()

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetRealm(testing.NewUserRealm(patron))

	id := PostQuest(cross(cur), "Temporary Quest", "Unclaimed quest", "docs", runtime.ChainHeight()+10)
	testing.SetOriginSend(nil)
	CancelExpiredQuest(cross(cur), id)

	summary := GetQuestSummary(id)
	if !strings.Contains(summary, "status=CANCELLED") {
		t.Fatalf("expected CANCELLED status, got %s", summary)
	}
	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(patron, "ugnot"); got != 1_000_000 {
		t.Fatalf("expected patron refund 1000000, got %d", got)
	}
}

func TestQuestAccessControlAndExpiry(cur realm, t *testing.T) {
	patron := testutils.TestAddress("patron3")
	builder := testutils.TestAddress("builder3")
	other := testutils.TestAddress("other3")
	realmAddr := cur.Address()

	testing.IssueCoins(realmAddr, chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 1_000_000)})
	testing.SetRealm(testing.NewUserRealm(patron))

	id := PostQuest(cross(cur), "Audit Guard Quest", "Verify invariants", "security", runtime.ChainHeight()+5)
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, "patron cannot claim own quest", func() {
		ClaimQuest(cross(cur), id, "self claim")
	})

	testing.SetRealm(testing.NewUserRealm(builder))
	ClaimQuest(cross(cur), id, "claiming")

	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "only assigned builder can submit proof", func() {
		SubmitProof(cross(cur), id, "https://github.com/ex/repo", "abc")
	})

	testing.SetRealm(testing.NewUserRealm(patron))
	uassert.AbortsWithMessage(t, cur, "cannot cancel active claimed quest before deadline", func() {
		CancelExpiredQuest(cross(cur), id)
	})

	testing.SkipHeights(10)
	CancelExpiredQuest(cross(cur), id)
	if !strings.Contains(GetQuestSummary(id), "status=CANCELLED") {
		t.Fatalf("expected CANCELLED after deadline expiry")
	}
}

