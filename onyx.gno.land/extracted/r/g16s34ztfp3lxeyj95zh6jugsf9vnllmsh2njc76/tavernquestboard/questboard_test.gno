package tavernquestboard

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// Deterministic valid bech32 addresses with no private keys behind them.
// They only ever receive test coins inside `gno test`.
var (
	posterAddr   = address("g1qyqszqgpqyqszqgpqyqszqgpqyqszqgpp0aavc")
	hunterAddr   = address("g1qgpqyqszqgpqyqszqgpqyqszqgpqyqszstmc8w")
	hunter2Addr  = address("g1qszqgpqyqszqgpqyqszqgpqyqszqgpqy3tau2n")
	strangerAddr = address("g1qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcr3m6ed0")
)

// reset clears board state between tests. Bank balances are not reset by the
// harness, so tests assert balance deltas, never absolute balances.
//
// Harness notes (gno v1.8): testing.SetOriginSend / testing.SetRealm stage
// the caller for the frame that calls them, so every test stages inline,
// immediately before the crossing call, in this order: origin send first,
// then realm. testing.IssueCoins mirrors what a real -send would credit to
// the realm before PostQuest runs.
func reset() {
	quests = nil
	totalEscrowed = 0
	totalPaid = 0
	totalRefunded = 0
}

func bal(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, denom)
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(denom, n))
}

// mustPanic asserts fn aborts. Crossing-function panics are realm aborts:
// defer/recover cannot catch them, revive() can (the same mechanism
// gno.land/p/nt/uassert's AbortsWithMessage relies on).
func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func eqI64(t *testing.T, want, got int64, what string) {
	t.Helper()
	if want != got {
		t.Fatalf("%s: want %d, got %d", what, want, got)
	}
}

func TestFullLifecyclePaid(cur realm, t *testing.T) {
	reset()
	hunterBefore := bal(hunterAddr)
	realmBefore := bal(self)

	// Poster pins a 2 GNOT quest.
	testing.IssueCoins(self, ugnot(2000000))
	testing.SetOriginSend(ugnot(2000000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Slay the flaky test", "Make CI green three runs in a row.", 86400)
	if id != 1 {
		t.Fatalf("first quest id: want 1, got %d", id)
	}
	eqI64(t, 2000000, EscrowHeld(), "escrow after post")
	eqI64(t, realmBefore+2000000, bal(self), "realm balance after post")

	// Hunter claims it.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)
	if quests[0].Status != StatusClaimed || quests[0].Hunter != hunterAddr {
		t.Fatalf("quest not claimed by hunter: %+v", quests[0])
	}

	// Hunter submits proof.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), id, "https://example.com/ci-green")
	if quests[0].Status != StatusSubmitted || quests[0].ReviewBy <= quests[0].SubmittedAt {
		t.Fatalf("proof not recorded with a review window: %+v", quests[0])
	}

	// Poster releases; hunter receives the full bounty, realm keeps nothing.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ReleaseQuest(cross(cur), id)
	if quests[0].Status != StatusPaid {
		t.Fatalf("quest not paid: %+v", quests[0])
	}
	eqI64(t, hunterBefore+2000000, bal(hunterAddr), "hunter balance after release")
	eqI64(t, realmBefore, bal(self), "realm balance after release")
	eqI64(t, 0, EscrowHeld(), "escrow after release")
	eqI64(t, 2000000, totalPaid, "totalPaid")
}

func TestCancelRefundsPoster(cur realm, t *testing.T) {
	reset()
	posterBefore := bal(posterAddr)

	testing.IssueCoins(self, ugnot(500000))
	testing.SetOriginSend(ugnot(500000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Changed my mind", "No longer needed.", 3600)

	// A stranger cannot cancel someone else's quest.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	mustPanic(t, "stranger cancel", func() { CancelQuest(cross(cur), id) })

	// The poster can, while it is unclaimed, and is refunded in full.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CancelQuest(cross(cur), id)
	if quests[0].Status != StatusRefunded {
		t.Fatalf("quest not refunded: %+v", quests[0])
	}
	eqI64(t, posterBefore+500000, bal(posterAddr), "poster balance after cancel")
	eqI64(t, 0, EscrowHeld(), "escrow after cancel")
}

func TestClaimedQuestCannotBeCancelled(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(self, ugnot(100000))
	testing.SetOriginSend(ugnot(100000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Committed escrow", "Once claimed, the purse is locked.", 3600)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)

	// Poster cannot yank the bounty back from under the hunter.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "cancel claimed quest", func() { CancelQuest(cross(cur), id) })
	eqI64(t, 100000, EscrowHeld(), "escrow still held after failed cancel")
}

func TestRefundExpired(cur realm, t *testing.T) {
	reset()
	posterBefore := bal(posterAddr)

	testing.IssueCoins(self, ugnot(750000))
	testing.SetOriginSend(ugnot(750000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Nobody came", "Auto-refund after the deadline.", 3600)

	// Too early: refund must panic while the quest is live.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	mustPanic(t, "early RefundExpired", func() { RefundExpired(cross(cur), id) })

	// Deadline passes with no hunter. Anyone may trigger the refund, and
	// the coins go to the poster, not the trigger.
	quests[0].Deadline = 1
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	RefundExpired(cross(cur), id)
	if quests[0].Status != StatusRefunded {
		t.Fatalf("quest not refunded on expiry: %+v", quests[0])
	}
	eqI64(t, posterBefore+750000, bal(posterAddr), "poster balance after expiry refund")
	eqI64(t, 0, EscrowHeld(), "escrow after expiry refund")
}

func TestReleaseExpiredPaysHunterWhenPosterSilent(cur realm, t *testing.T) {
	reset()
	hunterBefore := bal(hunterAddr)

	testing.IssueCoins(self, ugnot(1000000))
	testing.SetOriginSend(ugnot(1000000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Ghost poster", "Proof in, poster silent.", 86400)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), id, "done: https://example.com/work")

	// Review window still open: early release must panic.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	mustPanic(t, "early ReleaseExpired", func() { ReleaseExpired(cross(cur), id) })

	// Review window ends with no poster action. Anyone may settle, and the
	// hunter is paid in full.
	quests[0].ReviewBy = 1
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	ReleaseExpired(cross(cur), id)
	if quests[0].Status != StatusPaid {
		t.Fatalf("quest not paid on expiry: %+v", quests[0])
	}
	eqI64(t, hunterBefore+1000000, bal(hunterAddr), "hunter balance after expiry release")
	eqI64(t, 0, EscrowHeld(), "escrow after expiry release")
}

func TestRejectAndResubmit(cur realm, t *testing.T) {
	reset()
	hunterBefore := bal(hunterAddr)

	testing.IssueCoins(self, ugnot(300000))
	testing.SetOriginSend(ugnot(300000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Draw the tavern sign", "PNG, transparent background.", 86400)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), id, "https://example.com/sign-v1.png")

	// Poster rejects with a reason; quest returns to the hunter, no coins move.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	RejectProof(cross(cur), id, "Background is not transparent.")
	if quests[0].Status != StatusClaimed || quests[0].Rejections != 1 || quests[0].Proof != "" {
		t.Fatalf("rejection not recorded: %+v", quests[0])
	}
	eqI64(t, 300000, EscrowHeld(), "escrow unchanged by rejection")

	// Hunter fixes and resubmits; poster releases.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), id, "https://example.com/sign-v2.png")

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ReleaseQuest(cross(cur), id)
	eqI64(t, hunterBefore+300000, bal(hunterAddr), "hunter paid after resubmit")
}

func TestAbandonAndReclaim(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(self, ugnot(100000))
	testing.SetOriginSend(ugnot(100000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Second hunter wins", "First hunter gives up.", 3600)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)

	// Only the claiming hunter may abandon.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunter2Addr))
	mustPanic(t, "abandon by non-hunter", func() { AbandonQuest(cross(cur), id) })

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AbandonQuest(cross(cur), id)
	if quests[0].Status != StatusOpen || quests[0].Hunter != "" {
		t.Fatalf("quest not back on the board: %+v", quests[0])
	}

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunter2Addr))
	AcceptQuest(cross(cur), id)
	if quests[0].Hunter != hunter2Addr {
		t.Fatalf("quest not reclaimed by second hunter: %+v", quests[0])
	}
}

func TestGuards(cur realm, t *testing.T) {
	reset()

	// PostQuest without coins panics.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "post without bounty", func() {
		PostQuest(cross(cur), "Free quest", "No bounty attached.", 3600)
	})

	// PostQuest with the wrong denom panics.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 100)))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "post with wrong denom", func() {
		PostQuest(cross(cur), "Wrong coin", "Only ugnot escrows here.", 3600)
	})

	// Empty title and too-short duration panic.
	testing.SetOriginSend(ugnot(1000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "empty title", func() {
		PostQuest(cross(cur), "", "Description.", 3600)
	})
	testing.SetOriginSend(ugnot(1000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "duration too short", func() {
		PostQuest(cross(cur), "Too fast", "Description.", 10)
	})
	if QuestCount() != 0 {
		t.Fatalf("failed posts must not create quests, count=%d", QuestCount())
	}

	// A real quest for the caller guards below.
	testing.IssueCoins(self, ugnot(100000))
	testing.SetOriginSend(ugnot(100000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "Guarded quest", "Caller checks everywhere.", 3600)

	// Poster cannot claim their own quest.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "poster self-claim", func() { AcceptQuest(cross(cur), id) })

	// Coins attached to a non-payable call panic (nothing gets stuck).
	testing.SetOriginSend(ugnot(5))
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	mustPanic(t, "coins on AcceptQuest", func() { AcceptQuest(cross(cur), id) })

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), id)

	// Only the hunter submits proof; only the poster releases.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	mustPanic(t, "proof by stranger", func() { SubmitProof(cross(cur), id, "trust me") })

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), id, "https://example.com/proof")

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	mustPanic(t, "release by hunter", func() { ReleaseQuest(cross(cur), id) })

	// Unknown quest IDs panic instead of touching state.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	mustPanic(t, "unknown quest", func() { ReleaseQuest(cross(cur), 999) })
	eqI64(t, 100000, EscrowHeld(), "escrow intact after guard panics")
}

func TestAccountingInvariant(cur realm, t *testing.T) {
	reset()
	realmBefore := bal(self)

	// Three quests: one paid, one refunded, one still in escrow.
	for _, amt := range []int64{100000, 200000, 400000} {
		testing.IssueCoins(self, ugnot(amt))
		testing.SetOriginSend(ugnot(amt))
		testing.SetRealm(testing.NewUserRealm(posterAddr))
		PostQuest(cross(cur), "Quest", "Accounting check.", 3600)
	}

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	AcceptQuest(cross(cur), 1)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(hunterAddr))
	SubmitProof(cross(cur), 1, "proof")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	ReleaseQuest(cross(cur), 1)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	CancelQuest(cross(cur), 2)

	eqI64(t, 700000, totalEscrowed, "totalEscrowed")
	eqI64(t, 100000, totalPaid, "totalPaid")
	eqI64(t, 200000, totalRefunded, "totalRefunded")
	eqI64(t, 400000, EscrowHeld(), "EscrowHeld")
	if totalEscrowed != totalPaid+totalRefunded+EscrowHeld() {
		t.Fatalf("accounting invariant broken: %s", Stats())
	}
	// The realm's real balance covers exactly the unsettled escrow.
	eqI64(t, realmBefore+400000, bal(self), "realm balance covers held escrow")
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	board := Render("")
	if !strings.Contains(board, "Tavern Quest Board") || !strings.Contains(board, "board is empty") {
		t.Fatalf("empty board render unexpected:\n%s", board)
	}
	if !strings.Contains(Render("help"), "How the Tavern Quest Board works") {
		t.Fatalf("help page missing")
	}
	if !strings.Contains(Render("hall"), "Hall of Hunters") {
		t.Fatalf("hall page missing")
	}

	// A hostile title must be escaped, never raw Markdown.
	testing.IssueCoins(self, ugnot(1500000))
	testing.SetOriginSend(ugnot(1500000))
	testing.SetRealm(testing.NewUserRealm(posterAddr))
	id := PostQuest(cross(cur), "[click](https://evil.example) #1", "Desc with | pipe.", 3600)

	board = Render("")
	if strings.Contains(board, "[click](https://evil.example)") {
		t.Fatalf("markdown injection not escaped:\n%s", board)
	}
	if !strings.Contains(board, "1.5 GNOT") || !strings.Contains(board, "Open quests") {
		t.Fatalf("board missing bounty/section:\n%s", board)
	}
	detail := Render("quest/1")
	if !strings.Contains(detail, "Quest #1") || !strings.Contains(detail, "escrowed") {
		t.Fatalf("quest detail render unexpected:\n%s", detail)
	}
	if !strings.Contains(QuestInfo(999), "not found") {
		t.Fatalf("QuestInfo for missing quest should say not found")
	}
	_ = id
}
