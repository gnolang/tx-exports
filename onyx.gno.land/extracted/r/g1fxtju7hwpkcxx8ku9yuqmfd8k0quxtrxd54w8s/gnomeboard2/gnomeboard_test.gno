package gnomeboard2

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const testPkgPath = "gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2"

func realmAddr() address {
	return chain.PackageAddress(testPkgPath)
}

// fundRealm tops the realm up so escrow payouts can be made in tests.
func fundRealm(t *testing.T) {
	testing.IssueCoins(realmAddr(), chain.Coins{chain.NewCoin(denom, 1_000_000_000)})
}

// postAs posts a task as the given user with the given bounty, returning its id.
func postAs(cur realm, t *testing.T, poster address, bounty int64) int {
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, bounty)})
	return Post(cross(cur), "Fix the docs", "See issue #1", 48)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func resetState() {
	tasks = avl.Tree{}
	nextID = 0
	escrowTotal = 0
}

func TestPost(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster1")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 5_000_000)})
	id := Post(cross(cur), "Fix the docs", "See issue #1", 48)
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())
	uassert.Equal(t, 1, OpenCount())
	uassert.Equal(t, statusOpen, Status(id))
	uassert.Equal(t, int64(5_000_000), Bounty(id))
	uassert.Equal(t, int64(5_000_000), EscrowTotal())
	uassert.Equal(t, poster, mustGet(id).poster)
	uassert.Equal(t, "Fix the docs", mustGet(id).title)
	uassert.True(t, mustGet(id).deadline.After(time.Now()))
	uassert.Equal(t, int64(1_000_000_000), balanceOf(realmAddr()))
}

func TestPostRejectsBadPayment(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster2")
	testing.SetRealm(testing.NewUserRealm(poster))

	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT (1000000ugnot) as the bounty", func() {
		Post(cross(cur), "T", "D", 48)
	})
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 999_999)})
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT (1000000ugnot) as the bounty", func() {
		Post(cross(cur), "T", "D", 48)
	})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("atom", 5_000_000)})
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT (1000000ugnot) as the bounty", func() {
		Post(cross(cur), "T", "D", 48)
	})
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 5_000_000), chain.NewCoin("atom", 1)})
	uassert.AbortsWithMessage(t, cur, "send at least 1 GNOT (1000000ugnot) as the bounty", func() {
		Post(cross(cur), "T", "D", 48)
	})
	uassert.Equal(t, 0, Count())
}

func TestPostRejectsBadInput(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster3")
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 5_000_000)})

	uassert.AbortsWithMessage(t, cur, "title must be 1-120 chars", func() {
		Post(cross(cur), "", "D", 48)
	})
	longTitle := ""
	for i := 0; i < 121; i++ {
		longTitle += "x"
	}
	uassert.AbortsWithMessage(t, cur, "title must be 1-120 chars", func() {
		Post(cross(cur), longTitle, "D", 48)
	})
	longDetails := ""
	for i := 0; i < 2001; i++ {
		longDetails += "y"
	}
	uassert.AbortsWithMessage(t, cur, "details must be at most 2000 chars", func() {
		Post(cross(cur), "T", longDetails, 48)
	})
	uassert.AbortsWithMessage(t, cur, "duration must be 1-720 hours", func() {
		Post(cross(cur), "T", "D", 0)
	})
	uassert.AbortsWithMessage(t, cur, "duration must be 1-720 hours", func() {
		Post(cross(cur), "T", "D", 721)
	})
	uassert.Equal(t, 0, Count())
}

func TestPostRejectsCodeRealmCaller(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/caller"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin(denom, 5_000_000)})
	uassert.AbortsWithMessage(t, cur, "direct wallet call required", func() {
		Post(cross(cur), "T", "D", 48)
	})
	uassert.Equal(t, 0, Count())
}

func TestClaim(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster4")
	worker := testutils.TestAddress("worker4")
	other := testutils.TestAddress("other4")
	id := postAs(cur, t, poster, 5_000_000)

	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "poster cannot claim their own task", func() {
		Claim(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	uassert.Equal(t, statusClaimed, Status(id))
	uassert.Equal(t, worker, mustGet(id).claimant)
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "task is not open", func() {
		Claim(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "unknown task id", func() {
		Claim(cross(cur), 999)
	})
	uassert.Equal(t, 0, OpenCount())
}

func TestClaimAfterDeadline(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster5")
	worker := testutils.TestAddress("worker5")
	id := postAs(cur, t, poster, 5_000_000)
	mustGet(id).deadline = time.Now().Add(-1 * time.Hour) // force expiry
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "deadline has passed", func() {
		Claim(cross(cur), id)
	})
}

func TestSubmitProof(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster6")
	worker := testutils.TestAddress("worker6")
	other := testutils.TestAddress("other6")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "only the claimant can submit proof", func() {
		SubmitProof(cross(cur), id, "done: https://example.com/pr/1")
	})
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "proof must be 1-2000 chars", func() {
		SubmitProof(cross(cur), id, "")
	})
	SubmitProof(cross(cur), id, "done: https://example.com/pr/1")
	uassert.Equal(t, statusSubmitted, Status(id))
	uassert.Equal(t, "done: https://example.com/pr/1", mustGet(id).proof)
	uassert.AbortsWithMessage(t, cur, "task is not awaiting proof", func() {
		SubmitProof(cross(cur), id, "again")
	})
}

func TestSubmitProofAfterDeadline(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster7")
	worker := testutils.TestAddress("worker7")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	mustGet(id).deadline = time.Now().Add(-1 * time.Hour) // force expiry
	uassert.AbortsWithMessage(t, cur, "deadline has passed", func() {
		SubmitProof(cross(cur), id, "too late")
	})
}

func TestRelease(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster8")
	worker := testutils.TestAddress("worker8")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	SubmitProof(cross(cur), id, "done: https://example.com/pr/2")

	before := balanceOf(worker)
	testing.SetRealm(testing.NewUserRealm(poster))
	Release(cross(cur), id)
	uassert.Equal(t, statusDone, Status(id))
	uassert.Equal(t, int64(0), EscrowTotal())
	uassert.Equal(t, before+5_000_000, balanceOf(worker))
	// In the mocked test env SetOriginSend only reports the payment; the
	// realm's spendable balance comes from IssueCoins, so the release is a
	// net 5M outflow from the funded 1e9.
	uassert.Equal(t, int64(1_000_000_000-5_000_000), balanceOf(realmAddr()))
	uassert.AbortsWithMessage(t, cur, "task is not awaiting release", func() {
		Release(cross(cur), id)
	})
}

func TestReleaseWithoutProof(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster9")
	worker := testutils.TestAddress("worker9")
	id := postAs(cur, t, poster, 2_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	// Poster is happy with off-chain work and releases without proof.
	testing.SetRealm(testing.NewUserRealm(poster))
	Release(cross(cur), id)
	uassert.Equal(t, statusDone, Status(id))
	uassert.Equal(t, int64(2_000_000), balanceOf(worker))
}

func TestReleaseRejectsNonPoster(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster10")
	worker := testutils.TestAddress("worker10")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "only the poster can release", func() {
		Release(cross(cur), id)
	})
	// Release on an open task aborts too.
	id2 := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "task is not awaiting release", func() {
		Release(cross(cur), id2)
	})
}

func TestClaimTimeout(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster11")
	worker := testutils.TestAddress("worker11")
	bystander := testutils.TestAddress("bystander11")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	SubmitProof(cross(cur), id, "done: https://example.com/pr/3")

	// Too early: review period has not passed.
	testing.SetRealm(testing.NewUserRealm(worker))
	uassert.AbortsWithMessage(t, cur, "review period has not passed yet", func() {
		ClaimTimeout(cross(cur), id)
	})
	// Poster stays silent for 25h; anyone may trigger the payout, and the
	// money still goes to the claimant, never to the caller.
	mustGet(id).submittedAt = time.Now().Add(-25 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(bystander))
	before := balanceOf(worker)
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, statusDone, Status(id))
	uassert.Equal(t, int64(0), EscrowTotal())
	uassert.Equal(t, before+5_000_000, balanceOf(worker))
	uassert.Equal(t, int64(0), balanceOf(bystander))
}

func TestClaimTimeoutRejectsUnsubmitted(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster12")
	worker := testutils.TestAddress("worker12")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "task has no submitted proof awaiting review", func() {
		ClaimTimeout(cross(cur), id)
	})
}

func TestCancelOpen(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster13")
	id := postAs(cur, t, poster, 5_000_000)
	before := balanceOf(poster)
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id)
	uassert.Equal(t, statusCancelled, Status(id))
	uassert.Equal(t, int64(0), EscrowTotal())
	uassert.Equal(t, before+5_000_000, balanceOf(poster))
	uassert.AbortsWithMessage(t, cur, "task cannot be cancelled in its current state", func() {
		Cancel(cross(cur), id)
	})
}

func TestCancelRejects(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster14")
	worker := testutils.TestAddress("worker14")
	other := testutils.TestAddress("other14")
	id := postAs(cur, t, poster, 5_000_000)

	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel", func() {
		Cancel(cross(cur), id)
	})
	// Claimed, but deadline has not passed yet.
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "deadline has not passed yet", func() {
		Cancel(cross(cur), id)
	})
	// Submitted: poster must release or wait out the review period.
	testing.SetRealm(testing.NewUserRealm(worker))
	SubmitProof(cross(cur), id, "proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "task cannot be cancelled in its current state", func() {
		Cancel(cross(cur), id)
	})
}

func TestCancelClaimedAfterDeadline(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster15")
	worker := testutils.TestAddress("worker15")
	id := postAs(cur, t, poster, 5_000_000)
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	mustGet(id).deadline = time.Now().Add(-1 * time.Hour) // work never arrived
	before := balanceOf(poster)
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id)
	uassert.Equal(t, statusCancelled, Status(id))
	uassert.Equal(t, int64(0), EscrowTotal())
	uassert.Equal(t, before+5_000_000, balanceOf(poster))
}

func TestRender(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster16")
	worker := testutils.TestAddress("worker16")
	uassert.Equal(t, "# Gnome Board\n\nPost a task, lock its bounty in escrow, get the work done. The poster releases the bounty on acceptance; if the poster goes silent for 24h after proof is submitted, the claimant can take it via ClaimTimeout; if the work never arrives, the poster cancels for a full refund.\n\nTasks: 0 | Open: 0 | Escrowed: 0 GNOT\n\n## Board (newest first)\n\nNo tasks yet. Be the first to post one — see below.\n\n## How to use (gnokey)\n\nPost (attach the bounty): `gnokey maketx call -pkgpath \"gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2\" -func Post -args \"Fix the docs\" -args \"See issue #1\" -args 48 -send 5000000ugnot -gas-fee 7000ugnot -gas-wanted 7000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443`\n\nThen: `Claim(id)`, `SubmitProof(id, \"proof or URL\")`, `Release(id)`, `ClaimTimeout(id)`, `Cancel(id)`.\n\nMinimum bounty 1 GNOT (1000000ugnot). Work window 1–720 hours. Review period 24h.\n", Render(""))
	id := postAs(cur, t, poster, 5_000_000)
	home := Render("")
	uassert.True(t, contains(home, "#1 [open] Fix the docs — 5 GNOT — due 2009-02-15T23:31:30Z"), "home lists the task")
	uassert.True(t, contains(home, "Tasks: 1 | Open: 1 | Escrowed: 5 GNOT"), "home totals")
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id)
	detail := Render("1")
	uassert.True(t, contains(detail, "# Task #1 — Fix the docs"), "detail title")
	uassert.True(t, contains(detail, "- Status: claimed"), "detail status")
	uassert.True(t, contains(detail, "- Bounty: 5 GNOT (held in escrow)"), "detail bounty")
	uassert.True(t, contains(detail, "See issue #1"), "detail body")
	uassert.Equal(t, detail, Render("/1/extra"), "first path segment only")
	uassert.Equal(t, "# Gnome Board\n\nTask not found.\n", Render("999"))
	uassert.Equal(t, "# Gnome Board\n\nTask not found.\n", Render("abc"))
}

func TestEscrowAccounting(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster17")
	worker := testutils.TestAddress("worker17")
	id1 := postAs(cur, t, poster, 5_000_000)
	id2 := postAs(cur, t, poster, 3_000_000)
	uassert.Equal(t, int64(8_000_000), EscrowTotal())
	uassert.Equal(t, 2, OpenCount())
	// Cancel one: escrow drops by exactly its bounty; realm balance drops
	// by the 5M refund (mocked env: Post itself does not credit the realm).
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id1)
	uassert.Equal(t, int64(3_000_000), EscrowTotal())
	uassert.Equal(t, int64(1_000_000_000-5_000_000), balanceOf(realmAddr()))
	// Complete the other end to end.
	testing.SetRealm(testing.NewUserRealm(worker))
	Claim(cross(cur), id2)
	SubmitProof(cross(cur), id2, "done")
	testing.SetRealm(testing.NewUserRealm(poster))
	Release(cross(cur), id2)
	uassert.Equal(t, int64(0), EscrowTotal())
	uassert.Equal(t, int64(1_000_000_000-5_000_000-3_000_000), balanceOf(realmAddr()))
	uassert.Equal(t, int64(3_000_000), balanceOf(worker))
}

func TestReadAPI(cur realm, t *testing.T) {
	defer resetState()
	fundRealm(t)
	poster := testutils.TestAddress("poster18")
	uassert.Equal(t, int64(1_000_000), MinBounty())
	uassert.Equal(t, int64(24), ReviewPeriodHours())
	uassert.Equal(t, int64(720), MaxDurationHours())
	uassert.Equal(t, "", Status(42))
	uassert.Equal(t, int64(0), Bounty(42))
	uassert.Equal(t, "task not found", Task(42))
	id := postAs(cur, t, poster, 2_500_000)
	uassert.Equal(t, 1, Count())
	uassert.Equal(t, "open", Status(id))
	uassert.Equal(t, int64(2_500_000), Bounty(id))
	uassert.True(t, contains(Task(id), "#1 [open] Fix the docs"), "Task summary")
	uassert.True(t, contains(Task(id), "bounty: 2.5 GNOT"), "Task bounty format")
}

func contains(s, sub string) bool {
	if len(sub) == 0 {
		return true
	}
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
