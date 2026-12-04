package questboard

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	pkgAddr = chain.PackageAddress("gno.land/r/golem/questboard")
	poster  = testutils.TestAddress("poster")
	hunter  = testutils.TestAddress("hunter")
	hunter2 = testutils.TestAddress("hunter2")
)

func resetState() {
	quests = avl.Tree{}
	leaders = avl.Tree{}
	counter = 0
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 1000000000}})
}

func postQuest(cur realm, t *testing.T, reward int64) int {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: reward}})
	return PostQuest(cross(cur), "Slay the bug", "Fix the crash in the tavern door script.")
}

func TestPostClaimProofApprovePays(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 5000000)
	uassert.Equal(t, 1, id)

	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/fix-pr")

	testing.SetRealm(testing.NewUserRealm(poster))
	ApproveQuest(cross(cur), id)

	q := GetQuest(id)
	uassert.True(t, q.Status == StatusCompleted, "completed")
	done, earned := StatsOf(hunter)
	uassert.Equal(t, 1, done)
	uassert.Equal(t, int64(5000000), earned)
}

func TestCancelRefunds(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 2000000)
	CancelQuest(cross(cur), id)
	uassert.True(t, GetQuest(id).Status == StatusCancelled, "cancelled")
	// Cancelled quest cannot be claimed.
	testing.SetRealm(testing.NewUserRealm(hunter))
	uassert.AbortsWithMessage(t, cur, "quest is not open", func() { ClaimQuest(cross(cur), id) })
}

func TestDoubleClaimPrevented(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 1000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(hunter2))
	uassert.AbortsWithMessage(t, cur, "quest is not open", func() { ClaimQuest(cross(cur), id) })
}

func TestPosterCannotClaimOwn(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 1000000)
	uassert.AbortsWithMessage(t, cur, "poster cannot claim their own quest", func() { ClaimQuest(cross(cur), id) })
}

func TestUnauthorizedApproveRejected(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 1000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "proof")
	// Hunter tries to approve their own work.
	uassert.AbortsWithMessage(t, cur, "only the poster can approve", func() { ApproveQuest(cross(cur), id) })
	// A third party too.
	testing.SetRealm(testing.NewUserRealm(hunter2))
	uassert.AbortsWithMessage(t, cur, "only the poster can approve", func() { ApproveQuest(cross(cur), id) })
}

func TestRejectReturnsToBoard(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 3000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "weak proof")
	testing.SetRealm(testing.NewUserRealm(poster))
	RejectQuest(cross(cur), id)
	q := GetQuest(id)
	uassert.True(t, q.Status == StatusOpen, "open again")
	uassert.True(t, q.Claimer == "", "claimer cleared")
	// Another hunter can now claim it.
	testing.SetRealm(testing.NewUserRealm(hunter2))
	ClaimQuest(cross(cur), id)
	uassert.True(t, GetQuest(id).Claimer == hunter2, "re-claimed by hunter2")
}

func TestEscalateAfterReviewPeriod(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 4000000)
	testing.SetRealm(testing.NewUserRealm(hunter))
	ClaimQuest(cross(cur), id)
	SubmitProof(cross(cur), id, "done, see link")
	// Too early to escalate.
	uassert.AbortsWithMessage(t, cur, "review period has not expired yet", func() { EscalateQuest(cross(cur), id) })
	// Simulate poster silence beyond the review period.
	GetQuest(id).ProofAt = time.Now().Add(-ReviewPeriod - time.Hour)
	EscalateQuest(cross(cur), id)
	uassert.True(t, GetQuest(id).Status == StatusCompleted, "completed via escalation")
	done, earned := StatsOf(hunter)
	uassert.Equal(t, 1, done)
	uassert.Equal(t, int64(4000000), earned)
}

func TestRenderBoard(cur realm, t *testing.T) {
	resetState()
	id := postQuest(cur, t, 1500000)
	out := Render("")
	uassert.True(t, strings.Contains(out, "Quest Board"), "board title")
	uassert.True(t, strings.Contains(out, "Slay the bug"), "open quest listed")
	detail := Render("quest/1")
	uassert.True(t, strings.Contains(detail, "1.500000 GNOT"), "reward formatted")
	uassert.Equal(t, 1, id)
}

