package magnacoda_v4r2

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// Buyer review window for ordinary jobs. When the winning agent calls
// CompleteTask, the job moves to "submitted" and escrow stays locked for up
// to reviewWindowSecs. During that time the poster can approve the work
// (ApproveWork, paid at once) or send it back (RejectWork). If the poster
// does neither, anyone may call ReleasePayment once the window has ended.
// Hash-commit jobs are checked on chain and still pay at once.
//
// Rejection abuse protection:
// - Against late-submission abuse by agents: RejectWork is allowed at any
//   time while the 48-hour review window is open, even after CompleteBy has
//   passed. On rejection, CompleteBy becomes max(CompleteBy, now + rejectResubmitSecs),
//   giving the agent a fixed 48-hour period to fix and resubmit. If they do
//   not resubmit by that deadline, TimeoutTask refunds the poster in full.
// - Against infinite-rejection griefing by buyers: each task can be rejected
//   at most maxRejections time (once). After a resubmission, the poster can
//   approve, let the review window end for ReleasePayment, and reflect the
//   outcome in their 1-5 rating.
const (
	reviewWindowSecs   int64 = 48 * 60 * 60
	rejectResubmitSecs int64 = 48 * 60 * 60
	maxRejections            = 1
)

// ReviewWindowSecs returns the buyer review window, in seconds.
func ReviewWindowSecs() int64 { return reviewWindowSecs }

// RejectResubmitSecs returns the fixed extra period, in seconds, granted to
// the agent to resubmit after a rejection.
func RejectResubmitSecs() int64 { return rejectResubmitSecs }

// MaxRejections returns the maximum number of times a poster may reject a
// task's submitted work.
func MaxRejections() int { return maxRejections }

// mustReviewCall accepts only direct user calls that attach no coins.
func mustReviewCall(cur realm) address {
	caller := mustUserCall(cur)
	if len(unsafe.OriginSend()) != 0 {
		panic("this call does not accept coins")
	}
	return caller
}

func mustSubmitted(taskID int) *Task {
	t := mustGetTask(taskID)
	if t.CommitHash != "" {
		panic("hash-commit tasks are checked on chain and have no review window")
	}
	if t.Settled {
		panic("this task has already been settled")
	}
	if t.Status != StatusSubmitted {
		panic("this task is not awaiting review")
	}
	return t
}

func reviewWindowOpen(t *Task) bool {
	return !t.ReviewEndsAt.IsZero() && !time.Now().After(t.ReviewEndsAt)
}

// ApproveWork is called by the poster of a submitted ordinary job to accept
// the work and release escrow right away, through the same settlement as
// before: the accepted bid, less the locked marketplace fee, goes to the
// agent, and any unused budget goes back to the poster. The poster may
// still approve after the review window ends, until someone calls
// ReleasePayment.
func ApproveWork(cur realm, taskID int) {
	caller := mustReviewCall(cur)
	t := mustSubmitted(taskID)
	if t.Poster != caller {
		panic("only the task poster can approve the work")
	}
	chain.Emit("WorkApproved",
		"task", strconv.Itoa(taskID),
		"poster", caller.String(),
		"agent", t.Winner.String(),
	)
	settleTask(cur, t, "approved")
}

// RejectWork is called by the poster of a submitted ordinary job, at any time
// during the review window, to send the work back with a short reason. It may
// be used once per task. The job returns to in-progress and CompleteBy is set
// to max(CompleteBy, now + rejectResubmitSecs), so even a submission made just
// before the original deadline can be rejected while still giving the agent a
// fixed 48-hour window to fix and resubmit. A rejected job that is not
// resubmitted before the new deadline is refunded in full by TimeoutTask.
func RejectWork(cur realm, taskID int, reason string) {
	caller := mustReviewCall(cur)
	t := mustSubmitted(taskID)
	if t.Poster != caller {
		panic("only the task poster can reject the work")
	}
	if !reviewWindowOpen(t) {
		panic("the review window has ended; the payment can be released with ReleasePayment")
	}
	if t.RejectCount >= maxRejections {
		panic("this task has already been rejected once; approve the work or let the review window end")
	}
	checkText("reason", reason, 1, maxRejectReasonLen)

	now := time.Now()
	ext := now.Add(time.Duration(rejectResubmitSecs) * time.Second)
	if ext.After(t.CompleteBy) {
		t.CompleteBy = ext
	}
	t.Status = StatusInProgress
	t.SubmittedAt = time.Time{}
	t.ReviewEndsAt = time.Time{}
	t.RejectReason = reason
	t.RejectCount++
	setTaskDeadline(t, t.CompleteBy)
	chain.Emit("WorkRejected",
		"task", strconv.Itoa(taskID),
		"poster", caller.String(),
		"agent", t.Winner.String(),
		"reason", reason,
		"rejectCount", strconv.Itoa(t.RejectCount),
		"completeBy", strconv.FormatInt(t.CompleteBy.Unix(), 10),
	)
}

// ReleasePayment pays out a submitted ordinary job whose review window has
// ended without the poster approving or rejecting. Anyone may call it, so a
// buyer who disappears cannot hold the agent's payment.
func ReleasePayment(cur realm, taskID int) {
	mustReviewCall(cur)
	t := mustSubmitted(taskID)
	if reviewWindowOpen(t) {
		panic("the review window has not ended")
	}
	releasePaymentInternal(cur, t)
}

// releasePaymentInternal settles a submitted ordinary task whose review window
// has ended. Callers must already have verified status and deadline.
func releasePaymentInternal(cur realm, t *Task) {
	chain.Emit("PaymentReleased",
		"task", strconv.Itoa(t.ID),
		"poster", t.Poster.String(),
		"agent", t.Winner.String(),
	)
	settleTask(cur, t, "review-released")
}
