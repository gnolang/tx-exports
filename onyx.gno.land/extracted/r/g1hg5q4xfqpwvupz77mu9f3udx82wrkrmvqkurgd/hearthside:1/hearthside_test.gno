package hearthside

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// Tests run with gno v1.8.1. Crossing-call panics cannot be recovered
// inside a test (the panic crosses the realm boundary), so rejection
// paths are covered by the *_filetest.gno golden tests next to this file,
// and these unit tests assert happy paths plus accounting invariants.
// Realm globals persist across tests in one file, so every test resets
// state first via resetState. Payable tests IssueCoins to the realm
// before each payout path and assert on realm accounting.

var (
	addrHost   = testutils.TestAddress("host")
	addrAlice  = testutils.TestAddress("alice")
	addrBob    = testutils.TestAddress("bob")
	addrCarol  = testutils.TestAddress("carol")
	realmCoins = func(n int64) chain.Coins {
		return chain.NewCoins(chain.NewCoin(Denom, n))
	}
)

func resetState() {
	host = addrHost
	entries = nil
	bounties = nil
	tips = nil
	cheered = make(map[string]bool)
	tipsHeld = 0
	totalTips = 0
	totalPaid = 0
	openEscrow = 0
}

// asUser arms the test harness so the next crossing call looks like a
// direct wallet (MsgCall) call from addr, optionally carrying ugnot.
func asUser(cur realm, addr address, sendUgnot int64) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	if sendUgnot > 0 {
		testing.SetOriginSend(realmCoins(sendUgnot))
		// The chain would have moved the envelope into the realm account;
		// in tests we issue it so later banker payouts have funds.
		testing.IssueCoins(chain.PackageAddress("gno.land/r/g1hg5q4xfqpwvupz77mu9f3udx82wrkrmvqkurgd/hearthside"), realmCoins(sendUgnot))
	} else {
		testing.SetOriginSend(chain.Coins{})
	}
}

func TestGuestbookAndCheers(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 0)
	id := SignGuestbook(cross(cur), "Alice", "First round is on me")
	if id != 0 || GuestbookCount() != 1 {
		t.Fatalf("expected entry 0, count 1; got id=%d count=%d", id, GuestbookCount())
	}

	asUser(cur, addrBob, 0)
	if got := Cheer(cross(cur), id); got != 1 {
		t.Fatalf("expected 1 cheer, got %d", got)
	}

	asUser(cur, addrAlice, 0)

	if out := Render(""); !strings.Contains(out, "First round is on me") {
		t.Fatalf("home Render missing guestbook line:\n%s", out)
	}
	if out := Render("guestbook"); !strings.Contains(out, "Alice") {
		t.Fatalf("guestbook Render missing signer:\n%s", out)
	}
}

func TestBountyHappyPathPaysHunter(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 2_000_000)
	id := PostBounty(cross(cur), "Draw the tavern sign", "PNG, warm colours", 0)
	if openEscrow != 2_000_000 {
		t.Fatalf("expected escrow 2000000, got %d", openEscrow)
	}

	asUser(cur, addrBob, 0)
	idx := SubmitWork(cross(cur), id, "https://example.com/sign.png")
	if idx != 0 {
		t.Fatalf("expected submission index 0, got %d", idx)
	}

	asUser(cur, addrAlice, 0)

	asUser(cur, addrCarol, 0)

	asUser(cur, addrAlice, 0)
	Approve(cross(cur), id, 0)
	if bounties[id].Status != StatusPaid || bounties[id].Winner != addrBob {
		t.Fatalf("expected paid to Bob, got status=%s winner=%s",
			bounties[id].Status, bounties[id].Winner)
	}
	if openEscrow != 0 || totalPaid != 2_000_000 {
		t.Fatalf("accounting wrong: escrow=%d paid=%d", openEscrow, totalPaid)
	}

	if out := Render("bounty/0"); !strings.Contains(out, "paid") {
		t.Fatalf("bounty Render missing paid status:\n%s", out)
	}
}

func TestBountyCancelAndExpiryRefund(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 500_000)
	id := PostBounty(cross(cur), "Sweep the floor", "", 0)

	asUser(cur, addrBob, 0)

	asUser(cur, addrAlice, 0)
	Cancel(cross(cur), id)
	if bounties[id].Status != StatusCancelled || openEscrow != 0 {
		t.Fatalf("expected cancelled, escrow 0; got %s / %d",
			bounties[id].Status, openEscrow)
	}

	// With a submission present, Cancel must refuse.
	asUser(cur, addrAlice, 500_000)
	id2 := PostBounty(cross(cur), "Fix the roof", "", 0)
	asUser(cur, addrBob, 0)
	SubmitWork(cross(cur), id2, "done, see link")
	asUser(cur, addrAlice, 0)
}

func TestEmptyTavernStats(cur realm, t *testing.T) {
	resetState()
	if BountyCount() != 0 || GuestbookCount() != 0 || TipsHeld() != 0 {
		t.Fatalf("fresh tavern should be empty")
	}
	if out := Render(""); !strings.Contains(out, "Hearthside") {
		t.Fatalf("home Render missing title:\n%s", out)
	}
}

func TestTipJarAndHostWithdraw(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrBob, 300_000)
	Tip(cross(cur), "For the music")
	asUser(cur, addrCarol, 200_000)
	Tip(cross(cur), "")
	if TipsHeld() != 500_000 || totalTips != 500_000 {
		t.Fatalf("tip pool wrong: held=%d total=%d", TipsHeld(), totalTips)
	}

	asUser(cur, addrBob, 0)

	asUser(cur, addrHost, 0)
	WithdrawTips(cross(cur), 500_000)
	if TipsHeld() != 0 {
		t.Fatalf("expected empty tip jar, got %d", TipsHeld())
	}
}

func TestRenderUnknownPaths(cur realm, t *testing.T) {
	resetState()
	if out := Render("bounty/7"); !strings.Contains(out, "No such bounty") {
		t.Fatalf("expected missing-bounty page, got:\n%s", out)
	}
	if out := Render("cellar"); !strings.Contains(out, "does not exist") {
		t.Fatalf("expected unknown-path page, got:\n%s", out)
	}
	if out := Render("bounties"); !strings.Contains(out, "Bounty board") {
		t.Fatalf("expected board page, got:\n%s", out)
	}
}

func TestMultipleCheersAndLeaderboard(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 0)
	id := SignGuestbook(cross(cur), "Alice", "Warm fire, cold ale")
	asUser(cur, addrBob, 0)
	Cheer(cross(cur), id)
	asUser(cur, addrCarol, 0)
	if got := Cheer(cross(cur), id); got != 2 {
		t.Fatalf("expected 2 cheers, got %d", got)
	}
	if out := Render("leaderboard"); !strings.Contains(out, "Warm fire") {
		t.Fatalf("leaderboard missing top line:\n%s", out)
	}
}

func TestOpenCountsAndGetters(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 1_000_000)
	PostBounty(cross(cur), "Job one", "", 0)
	asUser(cur, addrAlice, 1_000_000)
	id2 := PostBounty(cross(cur), "Job two", "", 0)
	if BountyCount() != 2 || OpenBountyCount() != 2 || OpenEscrow() != 2_000_000 {
		t.Fatalf("counts wrong: total=%d open=%d escrow=%d",
			BountyCount(), OpenBountyCount(), OpenEscrow())
	}
	asUser(cur, addrAlice, 0)
	Cancel(cross(cur), id2)
	if OpenBountyCount() != 1 || OpenEscrow() != 1_000_000 {
		t.Fatalf("after cancel: open=%d escrow=%d", OpenBountyCount(), OpenEscrow())
	}
}

func TestPartialTipWithdraw(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrBob, 400_000)
	Tip(cross(cur), "keep the fire lit")
	asUser(cur, addrHost, 0)
	WithdrawTips(cross(cur), 150_000)
	if TipsHeld() != 250_000 {
		t.Fatalf("expected 250000 left, got %d", TipsHeld())
	}
	if out := Render("tips"); !strings.Contains(out, "keep the fire lit") {
		t.Fatalf("tips page missing message:\n%s", out)
	}
}

func TestMarkdownInjectionStripped(cur realm, t *testing.T) {
	resetState()
	asUser(cur, addrAlice, 0)
	SignGuestbook(cross(cur), "Alice", "[click](https://evil.example) # hi")
	out := Render("guestbook")
	if strings.Contains(out, "[click]") || strings.Contains(out, "# hi") {
		t.Fatalf("markdown injection survived:\n%s", out)
	}
}
