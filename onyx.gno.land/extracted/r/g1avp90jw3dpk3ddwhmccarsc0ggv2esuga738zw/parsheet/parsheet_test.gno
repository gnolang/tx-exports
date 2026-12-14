package parsheet

import (
	"chain"
	"strings"
	"testing"
	"time"
)

// Deterministic test addresses (valid bech32, no funds anywhere).
const (
	publisher = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	auditor   = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	other     = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	pkgPath   = "gno.land/r/g1avp90jw3dpk3ddwhmccarsc0ggv2esuga738zw/parsheet"
	// Classic 3-reel, 20 stops/reel, 5 symbols. Hand-checked:
	// RTP 9390 bps, hit 2571 bps, 8000 combinations.
	classicReels = "1,2,3,6,8;1,2,4,6,7;1,3,3,5,8"
	classicPay3  = "500,80,30,10,4"
	classicPay2  = "0,0,0,1,0"
	reportHash   = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
)

func reset() {
	games = nil
	escrows = nil
	attested = map[string]bool{}
}

func expectPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	// revive is Gno's mechanism for catching a crossing-call abort;
	// recover() does not catch panics that cross a realm boundary.
	if revive(fn) == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func TestComputeMathPreviewExact(t *testing.T) {
	rtp, hit, total := ComputeMathPreview(classicReels, classicPay3, classicPay2)
	if rtp != 9390 || hit != 2571 || total != 8000 {
		t.Fatalf("got rtp=%d hit=%d total=%d, want 9390/2571/8000", rtp, hit, total)
	}
	// Empty pay2 means no pair pays: cherry-pair ways (1380) drop out.
	rtp2, _, _ := ComputeMathPreview(classicReels, classicPay3, "")
	if rtp2 != 9390-1725 {
		t.Fatalf("no-pair rtp=%d, want %d", rtp2, 9390-1725)
	}
}

func TestRegisterAndVersion(cur realm, t *testing.T) {
	defer reset()
	testing.SetRealm(testing.NewUserRealm(publisher))
	id, rtp, verified := RegisterGame(cross(cur), "Tavern Classic", classicReels, classicPay3, classicPay2, 9390, 0)
	if id != 1 || rtp != 9390 || !verified {
		t.Fatalf("id=%d rtp=%d verified=%v", id, rtp, verified)
	}
	// Inflated claim on weaker paytable: computed 7730, claimed 9600.
	id2, rtp2, verified2 := RegisterGame(cross(cur), "Inflated Demo", classicReels, "400,60,25,8,3", classicPay2, 9600, 0)
	if id2 != 2 || rtp2 != 7730 || verified2 {
		t.Fatalf("id2=%d rtp2=%d verified2=%v, want 2/7730/false", id2, rtp2, verified2)
	}
	if !strings.Contains(Render("game/2"), "MISMATCH") {
		t.Fatalf("render should flag mismatch:\n%s", Render("game/2"))
	}
	if !strings.Contains(Render(""), "Tavern Classic") {
		t.Fatalf("board should list games")
	}
	// New version by same publisher links to parent.
	id3, _, _ := RegisterGame(cross(cur), "Tavern Classic", classicReels, classicPay3, classicPay2, 9400, id)
	if games[id3-1].Version != 2 || games[id3-1].ParentID != id {
		t.Fatalf("version link wrong: %+v", games[id3-1])
	}
	// Someone else cannot publish a version of my game.
	testing.SetRealm(testing.NewUserRealm(other))
	expectPanic(t, "foreign version", func() {
		RegisterGame(cross(cur), "Hijack", classicReels, classicPay3, classicPay2, 9390, id)
	})
}

func TestRegisterRejectsBadSpecs(cur realm, t *testing.T) {
	defer reset()
	testing.SetRealm(testing.NewUserRealm(publisher))
	bad := []struct{ name, reels, pay3, pay2 string }{
		{"Two Reels", "1,2,3;1,2,3", "10,5,2", ""},
		{"Short Reel", "1,1;1,1;1,1", "10,5", ""},
		{"Pay Mismatch", classicReels, "10,5", ""},
		{"Zero Pays", classicReels, "0,0,0,0,0", "0,0,0,0,0"},
		{"Bad Chars [x]", classicReels, classicPay3, classicPay2},
		{"Huge Payout", classicReels, "100001,1,1,1,1", ""},
	}
	for _, b := range bad {
		b := b
		expectPanic(t, b.name, func() {
			RegisterGame(cross(cur), b.name, b.reels, b.pay3, b.pay2, 9000, 0)
		})
	}
	if GameCount() != 0 {
		t.Fatalf("bad specs must not register, count=%d", GameCount())
	}
}

func TestAttest(cur realm, t *testing.T) {
	defer reset()
	testing.SetRealm(testing.NewUserRealm(publisher))
	id, _, _ := RegisterGame(cross(cur), "Tavern Classic", classicReels, classicPay3, classicPay2, 9390, 0)
	expectPanic(t, "self attest", func() { Attest(cross(cur), id, true, "") })
	testing.SetRealm(testing.NewUserRealm(auditor))
	Attest(cross(cur), id, true, reportHash)
	if games[0].AttestYes != 1 {
		t.Fatalf("attest yes=%d", games[0].AttestYes)
	}
	expectPanic(t, "double attest", func() { Attest(cross(cur), id, false, "") })
}

func fundEscrow(cur realm, t *testing.T, amount int64) int {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(publisher))
	id, _, _ := RegisterGame(cross(cur), "Tavern Classic", classicReels, classicPay3, classicPay2, 9390, 0)
	// Funder is `other` so the auditor-independence rule is exercised
	// against both funder and publisher.
	testing.SetRealm(testing.NewUserRealm(other))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{Denom: "ugnot", Amount: amount}})
	deadline := time.Now().Unix() + 14*24*3600
	return FundAudit(cross(cur), id, deadline)
}

func TestEscrowApprovePaysAuditor(cur realm, t *testing.T) {
	defer reset()
	eid := fundEscrow(cur, t, 2000000)
	// Publisher and funder cannot audit their own bounty.
	testing.SetRealm(testing.NewUserRealm(publisher))
	expectPanic(t, "publisher audits", func() {
		SubmitAudit(cross(cur), eid, "match", "https://example.com/report", reportHash)
	})
	testing.SetRealm(testing.NewUserRealm(other))
	expectPanic(t, "funder audits", func() {
		SubmitAudit(cross(cur), eid, "match", "https://example.com/report", reportHash)
	})
	testing.SetRealm(testing.NewUserRealm(auditor))
	SubmitAudit(cross(cur), eid, "match", "https://example.com/report", reportHash)
	if escrows[0].Status != "submitted" {
		t.Fatalf("status=%s", escrows[0].Status)
	}
	// Auditor cannot claim before the review window ends.
	expectPanic(t, "early claim", func() { ClaimAfterReview(cross(cur), eid) })
	// Funder approves: escrow settles as paid, exactly once.
	testing.SetRealm(testing.NewUserRealm(other))
	ApproveAudit(cross(cur), eid)
	if escrows[0].Status != "paid" {
		t.Fatalf("status=%s", escrows[0].Status)
	}
	expectPanic(t, "double approve", func() { ApproveAudit(cross(cur), eid) })
	if !strings.Contains(Render("escrow/1"), "paid") {
		t.Fatalf("escrow render should show paid")
	}
}

func TestEscrowClaimAfterSilence(cur realm, t *testing.T) {
	defer reset()
	eid := fundEscrow(cur, t, 1000000)
	testing.SetRealm(testing.NewUserRealm(auditor))
	SubmitAudit(cross(cur), eid, "mismatch", "https://example.com/report2", reportHash)
	// Simulate the funder staying silent past the review window.
	escrows[0].SubmittedAt = time.Now().Unix() - reviewWindowSeconds - 1
	ClaimAfterReview(cross(cur), eid)
	if escrows[0].Status != "paid" {
		t.Fatalf("status=%s", escrows[0].Status)
	}
}

func TestEscrowRefundAfterDeadline(cur realm, t *testing.T) {
	defer reset()
	eid := fundEscrow(cur, t, 1000000)
	testing.SetRealm(testing.NewUserRealm(other))
	expectPanic(t, "early refund", func() { RefundAudit(cross(cur), eid) })
	escrows[0].Deadline = time.Now().Unix() - 1
	// Late audit submission is rejected too.
	testing.SetRealm(testing.NewUserRealm(auditor))
	expectPanic(t, "late submit", func() {
		SubmitAudit(cross(cur), eid, "match", "https://example.com/late", reportHash)
	})
	testing.SetRealm(testing.NewUserRealm(other))
	RefundAudit(cross(cur), eid)
	if escrows[0].Status != "refunded" {
		t.Fatalf("status=%s", escrows[0].Status)
	}
}

func TestFundAuditRejectsBadPayment(cur realm, t *testing.T) {
	defer reset()
	testing.SetRealm(testing.NewUserRealm(publisher))
	id, _, _ := RegisterGame(cross(cur), "Tavern Classic", classicReels, classicPay3, classicPay2, 9390, 0)
	deadline := time.Now().Unix() + 14*24*3600
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 10}})
	expectPanic(t, "dust escrow", func() { FundAudit(cross(cur), id, deadline) })
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	expectPanic(t, "past deadline", func() { FundAudit(cross(cur), id, time.Now().Unix()-10) })
	if EscrowCount() != 0 {
		t.Fatalf("escrow count=%d", EscrowCount())
	}
}
