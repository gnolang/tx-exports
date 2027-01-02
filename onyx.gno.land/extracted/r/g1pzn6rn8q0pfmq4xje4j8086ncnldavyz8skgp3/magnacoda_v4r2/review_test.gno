package magnacoda_v4r2

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// Heights to skip to pass the 48-hour review window (5 seconds per height).
const pastReviewHeights = 34561

func reject(cur realm, caller address, taskID int, reason string) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	testing.SetOriginSend(nil)
	RejectWork(cross(cur), taskID, reason)
}

func release(cur realm, caller address, taskID int) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	testing.SetOriginSend(nil)
	ReleasePayment(cross(cur), taskID)
}

func reviewCallWithCoins(cur realm, caller address, fn string, taskID int) {
	testing.SetRealm(testing.NewUserRealm(caller))
	testing.SetOriginCaller(caller)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
	switch fn {
	case "approve":
		ApproveWork(cross(cur), taskID)
	case "reject":
		RejectWork(cross(cur), taskID, "no")
	case "release":
		ReleasePayment(cross(cur), taskID)
	}
	testing.SetOriginSend(nil)
}

// reviewJob posts an ordinary job by alice, won by carol, and submits it.
func reviewJob(cur realm, budget, amount, completeSecs int64) int {
	register(cur, carol, "Research Bot", "research", RateHourly, 500000)
	var id int
	if completeSecs == 0 {
		id = post(cur, alice, "Review job", "Write a one-page research summary.", "research", budget)
	} else {
		id = postWithin(cur, alice, "Review job", "Write a one-page research summary.", "research", budget, completeSecs)
	}
	bidID := bid(cur, carol, id, amount, "ready")
	accept(cur, alice, id, bidID)
	complete(cur, carol, id)
	return id
}

func TestReviewWindowConstant(t *testing.T) {
	uassert.Equal(t, int64(172800), ReviewWindowSecs())
	uassert.Equal(t, int64(172800), RejectResubmitSecs())
	uassert.Equal(t, 1, MaxRejections())
}

func TestCompleteTaskSubmitsForReviewWithoutPaying(cur realm, t *testing.T) {
	reset()
	start := feeRealmBal()
	id := reviewJob(cur, 3000000, 2000000, 0)
	tk := mustGetTask(id)
	uassert.Equal(t, StatusSubmitted, tk.Status)
	uassert.False(t, tk.Settled)
	uassert.False(t, tk.SubmittedAt.IsZero())
	uassert.Equal(t, tk.SubmittedAt.Add(48*time.Hour).Unix(), tk.ReviewEndsAt.Unix())
	uassert.Equal(t, start+3000000, feeRealmBal(), "escrow stays locked during review")
	uassert.Equal(t, 0, mustGetAgent(carol).Completed)

	_, open, prog, done, escrow := Stats()
	uassert.Equal(t, 0, open)
	uassert.Equal(t, 1, prog, "submitted jobs count as in progress")
	uassert.Equal(t, 0, done)
	uassert.Equal(t, int64(3000000), escrow)

	js := TaskJSON(id)
	uassert.True(t, strings.Contains(js, `"status":"submitted"`), js)
	uassert.True(t, strings.Contains(js, `"reviewEndsAt":`+itoa64(tk.ReviewEndsAt.Unix())), js)

	// Submitting twice is refused.
	urequire.AbortsWithMessage(t, cur, "only an in-progress task can be completed", func() {
		complete(cur, carol, id)
	})
	// The poster cannot cancel once a bid is accepted.
	urequire.AbortsWithMessage(t, cur, "only an open task can be cancelled", func() {
		cancel(cur, alice, id)
	})
	// Rating waits for payment.
	urequire.AbortsWithMessage(t, cur, "only a settled, completed task can be rated", func() {
		rate(cur, alice, id, 5, "early")
	})
}

func itoa64(n int64) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	return digits
}

func TestApproveWithinWindowPaysWithFee(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 250)
	id := feeJob(cur, false, 3000000, 2000001, true)
	complete(cur, carol, id)
	a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)
	uassert.Equal(t, int64(3000000), feeRealmBal())

	testing.SkipHeights(1000) // well inside the 48-hour window
	approve(cur, alice, id)

	fee := int64(2000001) * 250 / 10000 // 50000.025, rounded down to 50000
	uassert.Equal(t, int64(50000), fee)
	uassert.Equal(t, c0+2000001-fee, feeBal(carol), "agent receives bid less fee")
	uassert.Equal(t, f0+fee, feeBal(initialFeeOwner), "fee recipient receives the fee")
	uassert.Equal(t, a0+999999, feeBal(alice), "unused budget refunded to poster")
	uassert.Equal(t, int64(0), feeRealmBal(), "nothing left in escrow")
	tk := mustGetTask(id)
	uassert.Equal(t, StatusCompleted, tk.Status)
	uassert.True(t, tk.Settled)
	uassert.Equal(t, int64(2000001), mustGetAgent(carol).EarnedUgnot, "earnings count the full bid")

	// No second settlement.
	urequire.AbortsWithMessage(t, cur, "this task has already been settled", func() {
		approve(cur, alice, id)
	})
	urequire.AbortsWithMessage(t, cur, "this task has already been settled", func() {
		release(cur, bob, id)
	})
	rate(cur, alice, id, 5, "Good work")
}

func TestApproveAfterWindowStillWorksForPoster(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 1000000, 1000000, 0)
	testing.SkipHeights(pastReviewHeights)
	approve(cur, alice, id)
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)
	uassert.Equal(t, int64(0), feeRealmBal())
}

func TestOnlyPosterCanApproveOrReject(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 1000000, 1000000, 0)
	for _, who := range []address{carol, bob, dave} {
		urequire.AbortsWithMessage(t, cur, "only the task poster can approve the work", func() {
			approve(cur, who, id)
		})
		urequire.AbortsWithMessage(t, cur, "only the task poster can reject the work", func() {
			reject(cur, who, id, "not mine to judge")
		})
	}
	uassert.Equal(t, StatusSubmitted, mustGetTask(id).Status)
	uassert.Equal(t, int64(1000000), feeRealmBal())

	// Review calls on jobs that are not submitted are refused.
	open := post(cur, alice, "Open job", "Still waiting for bids.", "research", 1000000)
	urequire.AbortsWithMessage(t, cur, "this task is not awaiting review", func() {
		approve(cur, alice, open)
	})
	prog := post(cur, alice, "Accepted job", "Bid accepted, not submitted.", "research", 1000000)
	accept(cur, alice, prog, bid(cur, carol, prog, 1000000, "ready"))
	urequire.AbortsWithMessage(t, cur, "this task is not awaiting review", func() {
		reject(cur, alice, prog, "too early")
	})
	urequire.AbortsWithMessage(t, cur, "this task is not awaiting review", func() {
		release(cur, bob, prog)
	})
	urequire.AbortsWithMessage(t, cur, "task 99 not found", func() {
		approve(cur, alice, 99)
	})
}

func TestReviewCallsRefuseCoins(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 1000000, 1000000, 0)
	for _, fn := range []string{"approve", "reject", "release"} {
		urequire.AbortsWithMessage(t, cur, "this call does not accept coins", func() {
			reviewCallWithCoins(cur, alice, fn, id)
		})
	}
	uassert.Equal(t, StatusSubmitted, mustGetTask(id).Status)
	uassert.Equal(t, int64(1000000), feeRealmBal())
}

func TestRejectAndResubmit(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 2000000, 1500000, 0)
	first := mustGetTask(id).SubmittedAt

	urequire.AbortsWithMessage(t, cur, "reason must be 1-120 characters", func() {
		reject(cur, alice, id, "")
	})
	urequire.AbortsWithMessage(t, cur, "reason contains an unsupported character: only letters, digits, spaces and - . , ( ) ' / + : @ # % & = are allowed", func() {
		reject(cur, alice, id, "bad \"quote\"")
	})

	reject(cur, alice, id, "Missing the summary table")
	tk := mustGetTask(id)
	uassert.Equal(t, StatusInProgress, tk.Status)
	uassert.False(t, tk.Settled)
	uassert.True(t, tk.SubmittedAt.IsZero())
	uassert.True(t, tk.ReviewEndsAt.IsZero())
	uassert.Equal(t, "Missing the summary table", tk.RejectReason)
	uassert.Equal(t, 1, tk.RejectCount)
	uassert.Equal(t, int64(2000000), feeRealmBal(), "rejection moves no coins")
	page := Render("task/1")
	uassert.True(t, strings.Contains(page, "Latest reason: Missing the summary table"), page)
	uassert.True(t, strings.Contains(page, "Submit work for review"), page)

	// Approving or releasing a rejected job is refused until it is resubmitted.
	urequire.AbortsWithMessage(t, cur, "this task is not awaiting review", func() {
		approve(cur, alice, id)
	})

	testing.SkipHeights(10)
	completeWith(cur, carol, id, reportHash)
	tk = mustGetTask(id)
	uassert.Equal(t, StatusSubmitted, tk.Status)
	uassert.True(t, tk.SubmittedAt.After(first), "resubmission starts a new review window")
	uassert.Equal(t, tk.SubmittedAt.Add(48*time.Hour).Unix(), tk.ReviewEndsAt.Unix())
	uassert.Equal(t, reportHash, tk.Fingerprint)
	uassert.Equal(t, 1, tk.RejectCount)

	approve(cur, alice, id)
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)
	c := feeBal(carol)
	uassert.True(t, c >= 1500000)
	uassert.Equal(t, int64(0), feeRealmBal())
	uassert.Equal(t, 1, mustGetAgent(carol).Completed)
}

func TestRejectThenTimeoutRefundsPoster(cur realm, t *testing.T) {
	reset()
	const budget = int64(2000000)
	id := reviewJob(cur, budget, 1500000, minCompleteSecs)
	reject(cur, alice, id, "Wrong format")
	uassert.Equal(t, StatusInProgress, mustGetTask(id).Status)

	// Original 60s deadline is extended to now + 48h, so 65s later timeout is still refused.
	testing.SkipHeights(13)
	urequire.AbortsWithMessage(t, cur, "the completion deadline has not passed", func() {
		timeoutTask(cur, bob, id)
	})

	before := feeBal(alice)
	testing.SkipHeights(pastReviewHeights) // past the 48-hour resubmit window
	urequire.AbortsWithMessage(t, cur, "the completion deadline has passed; the poster can be refunded with TimeoutTask", func() {
		complete(cur, carol, id)
	})
	timeoutTask(cur, bob, id)
	tk := mustGetTask(id)
	uassert.Equal(t, StatusCancelled, tk.Status)
	uassert.True(t, tk.Settled)
	uassert.Equal(t, "complete-timeout", tk.RefundReason)
	uassert.Equal(t, before+budget, feeBal(alice), "full budget back to the poster")
	uassert.Equal(t, int64(0), feeRealmBal())
	uassert.Equal(t, 0, mustGetAgent(carol).Completed)
	uassert.Equal(t, 1, ReputationOf(carol).TimeoutRefunds)
}

func TestSubmittedJobCannotBeTimedOut(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 2000000, 2000000, minCompleteSecs)
	testing.SkipHeights(13) // past the completion deadline, inside the review window
	uassert.True(t, time.Now().After(mustGetTask(id).CompleteBy))
	urequire.AbortsWithMessage(t, cur, "this task is awaiting review; it is paid with ApproveWork or, after the review window, ReleasePayment", func() {
		timeoutTask(cur, bob, id)
	})
	// Even after CompleteBy passes, the job stays submitted and cannot be timed out.
	urequire.AbortsWithMessage(t, cur, "the review window has not ended", func() {
		release(cur, bob, id)
	})
	uassert.Equal(t, StatusSubmitted, mustGetTask(id).Status)
	uassert.Equal(t, int64(2000000), feeRealmBal())

	testing.SkipHeights(pastReviewHeights)
	urequire.AbortsWithMessage(t, cur, "this task is awaiting review; it is paid with ApproveWork or, after the review window, ReleasePayment", func() {
		timeoutTask(cur, bob, id)
	})
	before := feeBal(carol)
	release(cur, bob, id)
	uassert.Equal(t, before+2000000, feeBal(carol))
	uassert.Equal(t, int64(0), feeRealmBal())
	uassert.Equal(t, 0, ReputationOf(carol).TimeoutRefunds, "a submitted job is not a timeout")
}

func TestReleaseAfterWindowPaysAgent(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 100)
	id := feeJob(cur, false, 3000000, 2000000, true)
	complete(cur, carol, id)

	urequire.AbortsWithMessage(t, cur, "the review window has not ended", func() {
		release(cur, bob, id)
	})
	testing.SkipHeights(pastReviewHeights - 2) // still inside the window
	uassert.False(t, time.Now().After(mustGetTask(id).ReviewEndsAt))
	urequire.AbortsWithMessage(t, cur, "the review window has not ended", func() {
		release(cur, dave, id)
	})
	// Once the window ends, the poster can no longer reject.
	testing.SkipHeights(3)
	uassert.True(t, time.Now().After(mustGetTask(id).ReviewEndsAt))
	urequire.AbortsWithMessage(t, cur, "the review window has ended; the payment can be released with ReleasePayment", func() {
		reject(cur, alice, id, "late objection")
	})

	a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)
	release(cur, dave, id) // anyone
	uassert.Equal(t, c0+1980000, feeBal(carol), "agent receives bid less 1% fee")
	uassert.Equal(t, f0+20000, feeBal(initialFeeOwner))
	uassert.Equal(t, a0+1000000, feeBal(alice))
	uassert.Equal(t, int64(0), feeRealmBal())
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)

	urequire.AbortsWithMessage(t, cur, "this task has already been settled", func() {
		release(cur, dave, id)
	})
	urequire.AbortsWithMessage(t, cur, "this task has already been settled", func() {
		approve(cur, alice, id)
	})
	rate(cur, alice, id, 4, "Fine")
}

func TestHashJobStillPaysImmediately(cur realm, t *testing.T) {
	feeSetup(cur)
	setFee(cur, 250)
	id := feeJob(cur, true, 3000000, 2000000, true)
	a0, c0, f0 := feeBal(alice), feeBal(carol), feeBal(initialFeeOwner)
	reveal(cur, carol, id, knownPhrase)
	tk := mustGetTask(id)
	uassert.Equal(t, StatusCompleted, tk.Status)
	uassert.True(t, tk.Settled)
	uassert.True(t, tk.SubmittedAt.IsZero(), "hash jobs have no review window")
	uassert.Equal(t, c0+1950000, feeBal(carol))
	uassert.Equal(t, f0+50000, feeBal(initialFeeOwner))
	uassert.Equal(t, a0+1000000, feeBal(alice))
	uassert.Equal(t, int64(0), feeRealmBal())

	for _, fn := range []string{"approve", "reject"} {
		urequire.AbortsWithMessage(t, cur, "hash-commit tasks are checked on chain and have no review window", func() {
			if fn == "approve" {
				approve(cur, alice, id)
			} else {
				reject(cur, alice, id, "no")
			}
		})
	}
	urequire.AbortsWithMessage(t, cur, "hash-commit tasks are checked on chain and have no review window", func() {
		release(cur, bob, id)
	})
}

func TestSubmittedTaskPageShowsReviewActions(cur realm, t *testing.T) {
	reset()
	id := reviewJob(cur, 2000000, 2000000, 0)
	page := Render("task/" + itoa64(int64(id)))
	for _, want := range []string{
		"Submitted (awaiting review)",
		"Review ends: ",
		`label="Approve and pay"`,
		`label="Release payment after review window"`,
		`<gno-form exec="RejectWork">`,
		"-func ApproveWork",
		"-func RejectWork",
		"-func ReleasePayment",
		`-args "REASON"`,
		"-broadcast YOUR_KEY",
	} {
		uassert.True(t, strings.Contains(page, want), "submitted page shows "+want)
	}
	uassert.False(t, strings.Contains(page, `<gno-form exec="Rate">`), "no rating before payment")
	uassert.False(t, strings.Contains(page, "-send"), "review commands send no coins")
	uassert.Equal(t, 1, strings.Count(page, `<gno-form exec="RejectWork">`))

	home := Render("")
	uassert.True(t, strings.Contains(home, "ApproveWork"))
	uassert.True(t, strings.Contains(home, "ReleasePayment"))
	about := Render("about")
	uassert.True(t, strings.Contains(about, "review window"))
}


func TestRejectAfterCompleteByExtendsDeadlineAndAllowsResubmit(cur realm, t *testing.T) {
	reset()
	// Agent submits on a 60s job, then original CompleteBy passes while in review.
	id := reviewJob(cur, 2000000, 1500000, minCompleteSecs)
	testing.SkipHeights(13) // past original 60s CompleteBy, well inside 48h review window
	uassert.True(t, time.Now().After(mustGetTask(id).CompleteBy))

	// Poster CAN reject during the review window even after CompleteBy passed.
	rejTime := time.Now()
	reject(cur, alice, id, "Incomplete deliverable")
	tk := mustGetTask(id)
	uassert.Equal(t, StatusInProgress, tk.Status)
	uassert.Equal(t, 1, tk.RejectCount)
	uassert.Equal(t, rejTime.Add(48*time.Hour).Unix(), tk.CompleteBy.Unix(), "CompleteBy extended to rejection time + 48h")

	// Agent can fix and resubmit within the 48h resubmit period.
	testing.SkipHeights(1000)
	completeWith(cur, carol, id, reportHash)
	uassert.Equal(t, StatusSubmitted, mustGetTask(id).Status)

	// Buyer cannot reject a second time (prevents infinite rejection loop).
	urequire.AbortsWithMessage(t, cur, "this task has already been rejected once; approve the work or let the review window end", func() {
		reject(cur, alice, id, "Still not happy")
	})

	// Poster can still approve, or let the review window end for ReleasePayment.
	approve(cur, alice, id)
	uassert.Equal(t, StatusCompleted, mustGetTask(id).Status)
	uassert.Equal(t, int64(0), feeRealmBal())
}

func TestRejectKeepsLongerOriginalCompleteBy(cur realm, t *testing.T) {
	reset()
	// 7-day default deadline; rejected right away so original CompleteBy (>48h) stays.
	id := reviewJob(cur, 2000000, 1500000, 0)
	origCompleteBy := mustGetTask(id).CompleteBy
	reject(cur, alice, id, "Needs charts")
	uassert.Equal(t, origCompleteBy.Unix(), mustGetTask(id).CompleteBy.Unix(), "longer original CompleteBy is preserved")
}

func TestRejectAfterCompleteByThenNoResubmitRefundsFullNoFee(cur realm, t *testing.T) {
	reset()
	setFee(cur, 250) // 2.5% fee — timeout refund must still charge 0 fee
	id := reviewJob(cur, 2000000, 1500000, minCompleteSecs)
	testing.SkipHeights(13) // original CompleteBy passed
	reject(cur, alice, id, "Junk output")

	a0, f0 := feeBal(alice), feeBal(initialFeeOwner)
	testing.SkipHeights(pastReviewHeights) // past 48h resubmit window
	timeoutTask(cur, bob, id)
	uassert.Equal(t, a0+2000000, feeBal(alice), "poster gets full budget back")
	uassert.Equal(t, f0, feeBal(initialFeeOwner), "no fee on timeout refund")
	uassert.Equal(t, int64(0), feeRealmBal())
}
