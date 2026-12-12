package hearthboard

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
)

const pkgPath = "gno.land/r/g1mfz697cv7jsysms42gfgklsrjrgszj0x3wx52y/hearthboard"

var (
	poster  = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	worker  = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	other   = address("g1w3jhxap3ta047h6lta047h6lta047h6l4mfnm7")
	arbiter = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
)

// Testing notes (Gno gotchas, see README):
//   - testing.SetRealm sets the realm of the CURRENT frame, so every test
//     calls it inline, never inside a helper.
//   - A panic that crosses a realm call is an abort that recover() cannot
//     catch, so failures are asserted with revive() in mustAbort.
//   - The harness does not move coins for OriginSend: fund() issues them to
//     the realm account the way the chain would.

func realmAddr() address { return chain.PackageAddress(pkgPath) }

func bal(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func reset(height int64) {
	bounties = nil
	totalEscrow = 0
	profiles = avl.Tree{}
	testing.SetHeight(height)
}

// fund simulates the chain applying a MsgCall send of reward ugnot.
func fund(reward int64) {
	coins := chain.Coins{{"ugnot", reward}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr(), coins)
}

func mustAbort(t *testing.T, contains string, f func()) {
	t.Helper()
	r := revive(f)
	if r == nil {
		t.Fatalf("expected abort containing %q, got none", contains)
	}
	msg := ""
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	}
	if !strings.Contains(msg, contains) {
		t.Fatalf("abort %q does not contain %q", msg, contains)
	}
}

// books checks the accounting invariant: running counter == sum of escrows ==
// the realm's bank balance (the tests never donate extra coins).
func books(t *testing.T) {
	t.Helper()
	if Escrowed() != totalEscrow {
		t.Fatalf("counter %d != sum of escrows %d", totalEscrow, Escrowed())
	}
	if bal(realmAddr()) != totalEscrow {
		t.Fatalf("realm balance %d != escrow %d", bal(realmAddr()), totalEscrow)
	}
	if !Invariant() {
		t.Fatalf("Invariant() is false")
	}
}

func TestHappyPath(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(5_000_000)
	id := Post(cross(cur), "Write docs", "README for the realm", "Docs, writing", 50, "")
	if id != 1 || bounties[0].Status != Open {
		t.Fatalf("post: id=%d", id)
	}
	if len(bounties[0].Tags) != 2 || bounties[0].Tags[0] != "docs" {
		t.Fatalf("tags: %v", bounties[0].Tags)
	}
	books(t)

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	Submit(cross(cur), id, "https://example.com/pr/1")

	testing.SetRealm(testing.NewUserRealm(poster))
	before := bal(worker)
	Approve(cross(cur), id)

	if got := bal(worker) - before; got != 5_000_000 {
		t.Fatalf("worker received %d", got)
	}
	books(t)
	if bounties[0].Status != Paid || bounties[0].Reward != 0 || bounties[0].Amount != 5_000_000 {
		t.Fatalf("state after payout: %+v", bounties[0])
	}
	w, p := peek(worker), peek(poster)
	if w.Completed != 1 || w.Earned != 5_000_000 || p.Posted != 1 || p.PaidOut != 5_000_000 {
		t.Fatalf("profiles: worker=%+v poster=%+v", w, p)
	}
	if len(bounties[0].Log) != 4 {
		t.Fatalf("log: %v", bounties[0].Log)
	}
}

func TestRefundOpenBounty(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(other))
	fund(2_000_000)
	before := bal(other)
	id := Post(cross(cur), "Fix bug", "details", "", 10, "")
	books(t)

	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(nil)
	mustAbort(t, "only the poster", func() { Cancel(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(other))
	Cancel(cross(cur), id)
	if bal(other)-before != 2_000_000 {
		t.Fatalf("refund = %d", bal(other)-before)
	}
	if bounties[0].Status != Cancelled || bounties[0].Reward != 0 {
		t.Fatalf("status=%s reward=%d", bounties[0].Status, bounties[0].Reward)
	}
	books(t)
	mustAbort(t, "cannot be cancelled", func() { Cancel(cross(cur), id) }) // no double refund
	books(t)
}

func TestRefundAfterDeadlineWhenClaimed(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(3_000_000)
	id := Post(cross(cur), "Slow job", "details", "", 10, "")

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(poster))
	mustAbort(t, "before its deadline", func() { Cancel(cross(cur), id) })
	testing.SetHeight(110) // deadline block itself is still inside
	mustAbort(t, "before its deadline", func() { Cancel(cross(cur), id) })
	testing.SetHeight(111)

	before := bal(poster)
	Cancel(cross(cur), id)
	if bal(poster)-before != 3_000_000 {
		t.Fatalf("refund = %d", bal(poster)-before)
	}
	books(t)

	// the late worker can no longer submit
	testing.SetRealm(testing.NewUserRealm(worker))
	mustAbort(t, "not claimed", func() { Submit(cross(cur), id, "x") })
}

func TestPostGuards(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))

	testing.SetOriginSend(chain.Coins{{"ugnot", 10}})
	mustAbort(t, "below minimum", func() { Post(cross(cur), "x", "y", "", 5, "") })
	testing.SetOriginSend(chain.Coins{{"foo", 5_000_000}})
	mustAbort(t, "exactly one coin type", func() { Post(cross(cur), "x", "y", "", 5, "") })
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}, {"foo", 1}})
	mustAbort(t, "exactly one coin type", func() { Post(cross(cur), "x", "y", "", 5, "") })
	testing.SetOriginSend(nil)
	mustAbort(t, "exactly one coin type", func() { Post(cross(cur), "x", "y", "", 5, "") })

	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	mustAbort(t, "title must be", func() { Post(cross(cur), "  ", "y", "", 5, "") })
	mustAbort(t, "title must be", func() { Post(cross(cur), strings.Repeat("a", 81), "y", "", 5, "") })
	mustAbort(t, "details too long", func() { Post(cross(cur), "ok", strings.Repeat("a", 601), "", 5, "") })
	mustAbort(t, "deadlineBlocks", func() { Post(cross(cur), "ok", "y", "", 0, "") })
	mustAbort(t, "at most 3 tags", func() { Post(cross(cur), "ok", "y", "a,b,c,d", 5, "") })
	mustAbort(t, "tags may only use", func() { Post(cross(cur), "ok", "y", "Bad Tag!", 5, "") })
	mustAbort(t, "longer than 16", func() { Post(cross(cur), "ok", "y", strings.Repeat("a", 17), 5, "") })
	mustAbort(t, "not a valid address", func() { Post(cross(cur), "ok", "y", "", 5, "nope") })
	mustAbort(t, "arbiter cannot be the poster", func() { Post(cross(cur), "ok", "y", "", 5, poster.String()) })

	if len(bounties) != 0 || totalEscrow != 0 {
		t.Fatalf("failed posts changed state: n=%d escrow=%d", len(bounties), totalEscrow)
	}
}

func TestPostRejectsRealmCaller(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	mustAbort(t, "directly by a user", func() { Post(cross(cur), "x", "y", "", 5, "") })
}

func TestPermissionsAndStates(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(1_000_000)
	id := Post(cross(cur), "Guarded", "details", "", 20, arbiter.String())

	mustAbort(t, "cannot claim", func() { Claim(cross(cur), id) })
	mustAbort(t, "unknown bounty", func() { Claim(cross(cur), 99) })
	mustAbort(t, "unknown bounty", func() { Claim(cross(cur), 0) })
	mustAbort(t, "nothing submitted", func() { Approve(cross(cur), id) })
	mustAbort(t, "nothing submitted", func() { Reject(cross(cur), id, "no") })

	testing.SetRealm(testing.NewUserRealm(arbiter))
	mustAbort(t, "cannot claim", func() { Claim(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	mustAbort(t, "not open", func() { Claim(cross(cur), id) })
	mustAbort(t, "nothing to dispute", func() { Dispute(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(other))
	mustAbort(t, "only the worker", func() { Submit(cross(cur), id, "x") })
	mustAbort(t, "only the worker", func() { Abandon(cross(cur), id) })
	mustAbort(t, "only the poster", func() { Cancel(cross(cur), id) })
	mustAbort(t, "only the poster or the worker", func() { Dispute(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(worker))
	mustAbort(t, "link must be", func() { Submit(cross(cur), id, "  ") })
	Submit(cross(cur), id, "https://example.com/x")
	mustAbort(t, "not claimed", func() { Submit(cross(cur), id, "again") })
	mustAbort(t, "review window", func() { Finalize(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(other))
	mustAbort(t, "only the poster", func() { Approve(cross(cur), id) })
	mustAbort(t, "only the poster", func() { Reject(cross(cur), id, "x") })
	mustAbort(t, "only the worker", func() { Finalize(cross(cur), id) })

	// submitted work cannot be cancelled away from the worker
	testing.SetRealm(testing.NewUserRealm(poster))
	mustAbort(t, "cannot be cancelled", func() { Cancel(cross(cur), id) })
	mustAbort(t, "reason must be", func() { Reject(cross(cur), id, " ") })
	mustAbort(t, "only the arbiter", func() { Resolve(cross(cur), id, true) })

	Approve(cross(cur), id)
	mustAbort(t, "nothing submitted", func() { Approve(cross(cur), id) }) // no double pay
	books(t)
}

func TestRejectResubmitFlow(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(4_000_000)
	id := Post(cross(cur), "Needs polish", "details", "", 10, "")

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	testing.SetHeight(108)
	Submit(cross(cur), id, "v1")

	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, "tests missing")
	b := bounties[0]
	if b.Status != Claimed || b.Rejections != 1 || b.RejectReason != "tests missing" {
		t.Fatalf("after reject: %+v", b)
	}
	if b.Deadline != 108+ResubmitBlocks {
		t.Fatalf("deadline not extended: %d", b.Deadline)
	}
	if peek(worker).Rejected != 1 {
		t.Fatalf("rejection not recorded")
	}
	// poster cannot cancel while the worker still has time
	mustAbort(t, "before its deadline", func() { Cancel(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetHeight(150) // past the ORIGINAL deadline, inside the extension
	Submit(cross(cur), id, "v2")

	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, "still failing")
	testing.SetRealm(testing.NewUserRealm(worker))
	Submit(cross(cur), id, "v3")
	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, "third strike")
	testing.SetRealm(testing.NewUserRealm(worker))
	Submit(cross(cur), id, "v4")
	testing.SetRealm(testing.NewUserRealm(poster))
	mustAbort(t, "rejection limit", func() { Reject(cross(cur), id, "again") })
	books(t)

	before := bal(worker)
	Approve(cross(cur), id)
	if bal(worker)-before != 4_000_000 {
		t.Fatalf("worker paid %d", bal(worker)-before)
	}
	books(t)
}

func TestFinalizeAfterReviewWindow(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(2_500_000)
	id := Post(cross(cur), "Silent poster", "details", "", 500, "")

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	testing.SetHeight(120)
	Submit(cross(cur), id, "done")

	testing.SetHeight(120 + ReviewBlocks) // boundary: still inside
	mustAbort(t, "review window", func() { Finalize(cross(cur), id) })

	testing.SetHeight(120 + ReviewBlocks + 1)
	before := bal(worker)
	Finalize(cross(cur), id)
	if bal(worker)-before != 2_500_000 {
		t.Fatalf("worker paid %d", bal(worker)-before)
	}
	books(t)
	mustAbort(t, "only the worker of a submitted", func() { Finalize(cross(cur), id) }) // no double pay
	books(t)
}

func TestAbandonReopens(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(1_500_000)
	id := Post(cross(cur), "Pick me", "details", "", 100, "")

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	Abandon(cross(cur), id)
	if bounties[0].Status != Open || bounties[0].Worker != "" || peek(worker).Abandoned != 1 {
		t.Fatalf("after abandon: %+v", bounties[0])
	}
	mustAbort(t, "only the worker", func() { Abandon(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(other))
	Claim(cross(cur), id) // somebody else can take it
	if bounties[0].Worker != other {
		t.Fatalf("worker = %s", bounties[0].Worker)
	}
	books(t)
}

func TestDisputeResolvedForWorker(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(6_000_000)
	id := Post(cross(cur), "Contested", "details", "", 50, arbiter.String())

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	Submit(cross(cur), id, "work")
	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id, "not good enough")

	testing.SetRealm(testing.NewUserRealm(worker))
	Dispute(cross(cur), id) // allowed from Claimed after a rejection
	if bounties[0].Status != Disputed {
		t.Fatalf("status %s", bounties[0].Status)
	}
	// nobody can move the money while disputed
	mustAbort(t, "not claimed", func() { Submit(cross(cur), id, "more") })
	mustAbort(t, "only the worker of a submitted", func() { Finalize(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(poster))
	mustAbort(t, "nothing submitted", func() { Approve(cross(cur), id) })
	mustAbort(t, "cannot be cancelled", func() { Cancel(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(other))
	mustAbort(t, "only the arbiter", func() { Resolve(cross(cur), id, true) })

	testing.SetRealm(testing.NewUserRealm(arbiter))
	before := bal(worker)
	Resolve(cross(cur), id, true)
	if bal(worker)-before != 6_000_000 || bounties[0].Status != Paid {
		t.Fatalf("worker paid %d status %s", bal(worker)-before, bounties[0].Status)
	}
	books(t)
	mustAbort(t, "not disputed", func() { Resolve(cross(cur), id, false) }) // no second ruling
	books(t)
}

func TestDisputeResolvedForPoster(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(7_000_000)
	id := Post(cross(cur), "Refund me", "details", "", 50, arbiter.String())

	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	Submit(cross(cur), id, "bad work")

	testing.SetRealm(testing.NewUserRealm(poster))
	Dispute(cross(cur), id) // poster may escalate a submission directly
	testing.SetRealm(testing.NewUserRealm(arbiter))
	before := bal(poster)
	Resolve(cross(cur), id, false)
	if bal(poster)-before != 7_000_000 || bounties[0].Status != Cancelled {
		t.Fatalf("poster refunded %d status %s", bal(poster)-before, bounties[0].Status)
	}
	if peek(worker).Completed != 0 {
		t.Fatalf("worker credited for refunded bounty")
	}
	books(t)
}

func TestDisputeNeedsArbiter(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(1_000_000)
	id := Post(cross(cur), "No arbiter", "details", "", 50, "")
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), id)
	Submit(cross(cur), id, "work")
	mustAbort(t, "no arbiter", func() { Dispute(cross(cur), id) })
	mustAbort(t, "only the arbiter", func() { Resolve(cross(cur), id, true) })
}

func TestClaimAfterDeadline(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(1_000_000)
	id := Post(cross(cur), "Expiring", "details", "", 5, "")
	testing.SetHeight(106)
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	mustAbort(t, "deadline passed", func() { Claim(cross(cur), id) })
	// the poster gets the money back
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id)
	books(t)
}

// Many bounties, interleaved outcomes: the books must balance after EVERY step.
func TestAccountingInvariant(cur realm, t *testing.T) {
	reset(100)
	amounts := []int64{1_000_000, 2_000_000, 3_000_000, 4_000_000, 5_000_000, 6_000_000}
	var total int64
	for i, a := range amounts {
		testing.SetRealm(testing.NewUserRealm(poster))
		fund(a)
		total += a
		arb := ""
		if i%2 == 0 {
			arb = arbiter.String()
		}
		Post(cross(cur), "Bounty "+strconv.Itoa(i+1), "d", "t"+strconv.Itoa(i%2), 100, arb)
		books(t)
	}
	if totalEscrow != total {
		t.Fatalf("escrow %d != %d", totalEscrow, total)
	}

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(worker))
	for id := 1; id <= 5; id++ {
		Claim(cross(cur), id)
		books(t)
	}
	for id := 1; id <= 4; id++ {
		Submit(cross(cur), id, "work"+strconv.Itoa(id))
	}
	books(t)

	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), 1)
	books(t)
	Reject(cross(cur), 2, "redo")
	books(t)
	Cancel(cross(cur), 6) // never claimed
	books(t)

	testing.SetRealm(testing.NewUserRealm(worker))
	Dispute(cross(cur), 3)
	books(t)
	Abandon(cross(cur), 5)
	books(t)

	testing.SetRealm(testing.NewUserRealm(arbiter))
	Resolve(cross(cur), 3, false)
	books(t)

	testing.SetHeight(100 + 100 + ReviewBlocks + 5)
	testing.SetRealm(testing.NewUserRealm(worker))
	Finalize(cross(cur), 4)
	books(t)

	// what is left: bounty 2 (claimed after reject) and bounty 5 (open again)
	want := int64(2_000_000 + 5_000_000)
	if totalEscrow != want {
		t.Fatalf("remaining escrow %d, want %d", totalEscrow, want)
	}
	// every unit that went in is either still escrowed, paid, or refunded
	var paid, refunded int64
	for _, b := range bounties {
		switch b.Status {
		case Paid:
			paid += b.Amount
		case Cancelled:
			refunded += b.Amount
		}
	}
	if paid+refunded+totalEscrow != total {
		t.Fatalf("paid %d + refunded %d + escrow %d != %d", paid, refunded, totalEscrow, total)
	}
}

func TestRenderBoardPaginationAndFilters(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	for i := 1; i <= 12; i++ {
		fund(1_000_000)
		tag := "even"
		if i%2 == 1 {
			tag = "odd"
		}
		Post(cross(cur), "Task "+strconv.Itoa(i), "details", tag, 100, "")
	}
	testing.SetRealm(testing.NewUserRealm(worker))
	testing.SetOriginSend(nil)
	Claim(cross(cur), 12)

	p1 := Render("")
	if !strings.Contains(p1, "Task 12") || strings.Contains(p1, "Task 1 ") && !strings.Contains(p1, "Task 3") {
		t.Fatalf("page 1 content:\n%s", p1)
	}
	if strings.Count(p1, "| Task ") != 10 || !strings.Contains(p1, "Page 1 of 2") || !strings.Contains(p1, "Older") {
		t.Fatalf("page 1 shape:\n%s", p1)
	}
	if strings.Contains(p1, "Task 2 |") || strings.Contains(p1, "Task 1 |") {
		t.Fatalf("oldest tasks leaked onto page 1:\n%s", p1)
	}
	p2 := Render("?page=2")
	if strings.Count(p2, "| Task ") != 2 || !strings.Contains(p2, "Newer") || strings.Contains(p2, "Older") {
		t.Fatalf("page 2 shape:\n%s", p2)
	}
	if strings.Count(Render("?page=99"), "| Task ") != 2 { // clamps to the last page
		t.Fatalf("page clamp failed")
	}
	if strings.Count(Render("?tag=odd"), "| Task ") != 6 {
		t.Fatalf("tag filter:\n%s", Render("?tag=odd"))
	}
	if strings.Count(Render("?status=claimed"), "| Task ") != 1 || !strings.Contains(Render("?status=claimed"), "Task 12") {
		t.Fatalf("status filter:\n%s", Render("?status=claimed"))
	}
	if !strings.Contains(Render("?tag=nothing"), "No bounties match") {
		t.Fatalf("empty filter")
	}
	if !strings.Contains(Render("tags"), "#odd") || !strings.Contains(Render("tags"), "(6)") {
		t.Fatalf("tags page:\n%s", Render("tags"))
	}
	if !strings.Contains(Render("about"), "Lifecycle") {
		t.Fatalf("about page")
	}
	if !strings.Contains(Render("nope"), "Not found") || !strings.Contains(Render("999"), "Not found") || !strings.Contains(Render("0"), "Not found") {
		t.Fatalf("not found pages")
	}
	one := Render("12")
	if !strings.Contains(one, "Task 12") || !strings.Contains(one, "claimed") || !strings.Contains(one, "## History") || !strings.Contains(one, "Submit 12") {
		t.Fatalf("detail page:\n%s", one)
	}
	prof := Render("profile/" + poster.String())
	if !strings.Contains(prof, "Bounties posted | 12") {
		t.Fatalf("profile page:\n%s", prof)
	}
	if !strings.Contains(Render("profile/bad"), "Not a valid address") {
		t.Fatalf("bad profile")
	}
	books(t)
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset(100)
	testing.SetRealm(testing.NewUserRealm(poster))
	fund(1_000_000)
	Post(cross(cur), "a | b [click](http://evil.example) <script>", "line1\nline2 `x`", "", 10, "")
	out := Render("") + Render("1")
	if strings.Contains(out, "<script>") || strings.Contains(out, "](http://evil") || strings.Contains(out, "a | b") {
		t.Fatalf("unescaped user text:\n%s", out)
	}
	if !strings.Contains(out, "&lt;script&gt;") {
		t.Fatalf("expected escaped script tag:\n%s", out)
	}
}

func TestHelpers(t *testing.T) {
	cases := map[int64]string{0: "0 GNOT", 5: "0.000005 GNOT", 1_500_000: "1.5 GNOT", 20_000_000: "20 GNOT", 1_234_567: "1.234567 GNOT", 100_000: "0.1 GNOT"}
	for in, want := range cases {
		if got := gnot(in); got != want {
			t.Fatalf("gnot(%d) = %q, want %q", in, got, want)
		}
	}
	tags := parseTags(" Docs, rust ,docs,, Gno-lang ")
	if len(tags) != 3 || tags[0] != "docs" || tags[1] != "rust" || tags[2] != "gno-lang" {
		t.Fatalf("parseTags: %v", tags)
	}
	if len(parseTags("")) != 0 {
		t.Fatalf("empty tags")
	}
	path, q := splitQuery("x/y?a=1&b=two&c")
	if path != "x/y" || q["a"] != "1" || q["b"] != "two" || len(q) != 3 {
		t.Fatalf("splitQuery: %q %v", path, q)
	}
}
