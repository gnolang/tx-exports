package tavernquests

import (
	"chain"
	"chain/banker"
	"testing"
)

// Test actors (valid bech32 addresses, also used by the upstream
// disperse example filetests).
var (
	posterAddr   = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	workerAddr   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	strangerAddr = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

// expectPanic fails the test unless f panics. Realm functions are called
// via cross(cur) in these tests, so their panics surface as crossing
// aborts — recover() cannot catch those; the revive() builtin can (the
// same mechanism gno.land/p/nt/uassert uses for crossing assertions).
func expectPanic(t *testing.T, what string, f func()) {
	t.Helper()
	if r := revive(f); r == nil {
		t.Fatalf("expected panic (%s), got none", what)
	}
}

func pkgAddr() address {
	return chain.PackageAddress("gno.land/r/tavernquests")
}

// postQuestAs simulates a user posting a quest: the bounty is issued to
// the realm address (where a real -send envelope would land it) and set
// as the origin send, then PostQuest is called as the poster.
func postQuestAs(cur realm, bounty int64, title string) uint64 {
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	testing.IssueCoins(pkgAddr(), chain.NewCoins(chain.NewCoin("ugnot", bounty)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", bounty)))
	return PostQuest(cross(cur), title, "test quest")
}

func balanceOf(cur realm, addr address) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoin(addr, "ugnot")
}

func TestPostQuest(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 5_000_000, "Write the docs")
	if id != 1 {
		t.Fatalf("first quest id = %d, want 1", id)
	}
	if QuestCount() != 1 {
		t.Fatalf("QuestCount = %d, want 1", QuestCount())
	}
	q := quests[0]
	if q.Status != StatusOpen {
		t.Fatalf("status = %q, want %q", q.Status, StatusOpen)
	}
	if q.Bounty != 5_000_000 {
		t.Fatalf("bounty = %d, want 5000000", q.Bounty)
	}
	if q.Poster != posterAddr {
		t.Fatalf("poster = %s, want %s", q.Poster, posterAddr)
	}
	if EscrowTotal() != 5_000_000 {
		t.Fatalf("EscrowTotal = %d, want 5000000", EscrowTotal())
	}
}

func TestLifecyclePaysWorker(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 3_000_000, "Build a thing")

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)
	if quests[0].Status != StatusClaimed || quests[0].Claimant != workerAddr {
		t.Fatalf("after claim: status=%q claimant=%s", quests[0].Status, quests[0].Claimant)
	}

	SubmitWork(cross(cur), id, "https://example.com/pr/1")
	if quests[0].Status != StatusSubmitted {
		t.Fatalf("after submit: status=%q, want %q", quests[0].Status, StatusSubmitted)
	}

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveAndPay(cross(cur), id)
	if quests[0].Status != StatusPaid {
		t.Fatalf("after approve: status=%q, want %q", quests[0].Status, StatusPaid)
	}
	if got := balanceOf(cur, workerAddr); got != 3_000_000 {
		t.Fatalf("worker balance = %d, want 3000000", got)
	}
	if EscrowTotal() != 0 {
		t.Fatalf("EscrowTotal = %d, want 0", EscrowTotal())
	}
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 2_000_000, "Never mind")
	before := balanceOf(cur, posterAddr)

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CancelQuest(cross(cur), id)

	if quests[0].Status != StatusCancelled {
		t.Fatalf("status = %q, want %q", quests[0].Status, StatusCancelled)
	}
	if got := balanceOf(cur, posterAddr); got != before+2_000_000 {
		t.Fatalf("poster balance = %d, want %d", got, before+2_000_000)
	}
}

func TestRejectThenResubmit(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_000_000, "Logo design")

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)
	SubmitWork(cross(cur), id, "https://example.com/draft1")

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	RejectWork(cross(cur), id)
	if quests[0].Status != StatusClaimed || quests[0].Proof != "" {
		t.Fatalf("after reject: status=%q proof=%q", quests[0].Status, quests[0].Proof)
	}

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	SubmitWork(cross(cur), id, "https://example.com/draft2")

	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ApproveAndPay(cross(cur), id)
	if got := balanceOf(cur, workerAddr); got != 1_000_000 {
		t.Fatalf("worker balance = %d, want 1000000", got)
	}
}

func TestExpireClaim(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_000_000, "Slow quest")

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)

	// White-box: force the claim window into the past.
	quests[0].ClaimDeadline = -1
	ExpireClaim(cross(cur), id)

	if quests[0].Status != StatusOpen {
		t.Fatalf("status = %q, want %q", quests[0].Status, StatusOpen)
	}
	if quests[0].Claimant != address("") {
		t.Fatalf("claimant = %s, want empty", quests[0].Claimant)
	}
}

func TestGetQuestFormat(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_500_000, "Format check")
	got := GetQuest(id)
	want := "1|open|" + posterAddr.String() + "||1500000|"
	if len(got) <= len(want) || got[:len(want)] != want {
		t.Fatalf("GetQuest = %q, want prefix %q", got, want)
	}
}

// --- Negative paths (phase 2) -------------------------------------------

func TestUnderMinBountyPanics(cur realm, t *testing.T) {
	quests = nil

	expectPanic(t, "bounty below 1 GNOT minimum", func() {
		postQuestAs(cur, 999_999, "Too cheap")
	})
	if QuestCount() != 0 {
		t.Fatalf("QuestCount = %d, want 0 after rejected post", QuestCount())
	}
}

func TestPosterCannotClaimOwnQuest(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_000_000, "Mine")
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	expectPanic(t, "poster claiming own quest", func() {
		ClaimQuest(cross(cur), id)
	})
}

func TestDoubleClaimPanics(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_000_000, "Popular quest")
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	expectPanic(t, "second claim on claimed quest", func() {
		ClaimQuest(cross(cur), id)
	})
	if quests[0].Claimant != workerAddr {
		t.Fatalf("claimant = %s, want original worker %s", quests[0].Claimant, workerAddr)
	}
}

func TestNonClaimantSubmitPanics(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 1_000_000, "Guarded quest")
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	expectPanic(t, "submit by non-claimant", func() {
		SubmitWork(cross(cur), id, "https://example.com/stolen")
	})
	if quests[0].Status != StatusClaimed {
		t.Fatalf("status = %q, want %q", quests[0].Status, StatusClaimed)
	}
}

func TestUnauthorizedApprovePanics(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 2_000_000, "Approve guard")
	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)
	SubmitWork(cross(cur), id, "https://example.com/pr/9")

	// The worker (not the poster) tries to approve their own work.
	expectPanic(t, "approve by non-poster", func() {
		ApproveAndPay(cross(cur), id)
	})
	if quests[0].Status != StatusSubmitted {
		t.Fatalf("status = %q, want %q", quests[0].Status, StatusSubmitted)
	}
	if got := balanceOf(cur, workerAddr); got != 0 {
		t.Fatalf("worker balance = %d, want 0 (no payout on rejected approve)", got)
	}
}

func TestExpireThenCancelRefunds(cur realm, t *testing.T) {
	quests = nil

	id := postQuestAs(cur, 2_000_000, "Abandoned quest")
	before := balanceOf(cur, posterAddr)

	testing.SetRealm(testing.NewUserRealm(workerAddr))
	ClaimQuest(cross(cur), id)

	// Claim window lapses; a stranger expires the claim, reopening it.
	quests[0].ClaimDeadline = -1
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	ExpireClaim(cross(cur), id)
	if quests[0].Status != StatusOpen {
		t.Fatalf("after expire: status = %q, want %q", quests[0].Status, StatusOpen)
	}

	// Poster can now cancel the reopened quest and recover the escrow.
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CancelQuest(cross(cur), id)
	if got := balanceOf(cur, posterAddr); got != before+2_000_000 {
		t.Fatalf("poster balance = %d, want %d (escrow refunded)", got, before+2_000_000)
	}
}

func TestRenderHome(cur realm, t *testing.T) {
	quests = nil

	postQuestAs(cur, 1_000_000, "Render me")
	out := Render("")
	if out == "" {
		t.Fatal("Render(\"\") returned empty string")
	}
	detail := Render("q/1")
	if detail == "" {
		t.Fatal("Render(\"q/1\") returned empty string")
	}
}
