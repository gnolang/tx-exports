package magnacoda_v4r2

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

// Paid recurring cleanup via Lamplighter.
//
// Tasks with an active deadline (CompleteBy on ordinary in-progress tasks,
// RevealBy on hash-commit in-progress tasks, and ReviewEndsAt on submitted
// ordinary tasks) are indexed in deadlineIndex by unix timestamp so each
// cleanup run only touches the earliest overdue tasks instead of scanning the
// full board.
//
// Rewards are funded separately in the Lamplighter registry ("oil") via
// OpenCleanupJob / FundCleanupJob and never draw from task escrow. Only the
// realm admin (feeAdmin) may open, fund or close the job, and CloseCleanupJob
// cancels the job in the registry and refunds all unused oil to refundTo.
const (
	cleanupBatchSize = 5
	cleanupJobName   = "Magna Coda cleanup"
)

var (
	deadlineIndex   = avl.NewTree() // padUnix(unix) + "/" + padID(taskID) -> taskID (int)
	cleanupActive   bool
	cleanupJobID    uint64
	cleanupInterval int64
	cleanupReward   int64
)

func padUnix(u int64) string {
	if u < 0 {
		u = 0
	}
	s := strconv.FormatInt(u, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func deadlineIndexKey(at time.Time, taskID int) string {
	return padUnix(at.Unix()) + "/" + padID(taskID)
}

func setTaskDeadline(t *Task, at time.Time) {
	clearTaskDeadline(t)
	if at.IsZero() {
		return
	}
	k := deadlineIndexKey(at, t.ID)
	deadlineIndex.Set(k, t.ID)
	t.deadlineKey = k
}

func clearTaskDeadline(t *Task) {
	if t.deadlineKey == "" {
		return
	}
	deadlineIndex.Remove(t.deadlineKey)
	t.deadlineKey = ""
}

// CleanupActive reports whether a Lamplighter cleanup job is currently open.
func CleanupActive() bool { return cleanupActive }

// CleanupJobID returns the active Lamplighter job ID, or 0 if closed.
func CleanupJobID() uint64 { return cleanupJobID }

// CleanupBatchSize returns the maximum number of overdue tasks processed per run.
func CleanupBatchSize() int { return cleanupBatchSize }

// CleanupRegistryPath returns the Lamplighter registry package path used.
func CleanupRegistryPath() string { return registry.Path() }

// taskOverdueKind returns "hash-timeout", "complete-timeout", "review-release",
// or "" if the task is not currently overdue.
func taskOverdueKind(t *Task, now time.Time) string {
	if t == nil || t.Settled {
		return ""
	}
	if t.CommitHash != "" {
		if t.Status == StatusInProgress && !t.RevealBy.IsZero() && now.After(t.RevealBy) {
			return "hash-timeout"
		}
		return ""
	}
	if t.Status == StatusInProgress && !t.CompleteBy.IsZero() && now.After(t.CompleteBy) {
		return "complete-timeout"
	}
	if t.Status == StatusSubmitted && !t.ReviewEndsAt.IsZero() && now.After(t.ReviewEndsAt) {
		return "review-release"
	}
	return ""
}

// OverdueCount returns the number of currently overdue tasks waiting for cleanup.
func OverdueCount() int {
	now := time.Now()
	end := padUnix(now.Unix()) + "/99999999"
	count := 0
	deadlineIndex.Iterate("", end, func(_ string, v any) bool {
		id := v.(int)
		if tv := tasks.Get(padID(id)); tv != nil {
			if taskOverdueKind(tv.(*Task), now) != "" {
				count++
			}
		}
		return false
	})
	return count
}

// CleanupJSON returns the current Lamplighter cleanup job state as JSON.
func CleanupJSON() string {
	active := "false"
	var bal, nextDue int64
	isDue := "false"
	if cleanupActive {
		active = "true"
		if registry.Exists(cleanupJobID) {
			bal = registry.Balance(cleanupJobID)
			nextDue = registry.NextDue(cleanupJobID)
			if registry.IsDue(cleanupJobID) {
				isDue = "true"
			}
		}
	}
	return `{"active":` + active +
		`,"jobId":` + strconv.FormatUint(cleanupJobID, 10) +
		`,"registryPath":"` + registry.Path() +
		`","intervalSecs":` + strconv.FormatInt(cleanupInterval, 10) +
		`,"rewardUgnot":` + strconv.FormatInt(cleanupReward, 10) +
		`,"balanceUgnot":` + strconv.FormatInt(bal, 10) +
		`,"nextDue":` + strconv.FormatInt(nextDue, 10) +
		`,"isDue":` + isDue +
		`,"batchSize":` + strconv.Itoa(cleanupBatchSize) +
		`,"overdueCount":` + strconv.Itoa(OverdueCount()) + `}`
}

// mustCleanupAdmin requires a direct user call from the realm admin (feeAdmin).
func mustCleanupAdmin(cur realm) address {
	caller := mustUserCall(cur)
	if caller != feeAdmin {
		panic("only the realm admin can manage the cleanup job")
	}
	return caller
}

// optionalUgnotSend returns the ugnot sent with a direct call (0 if none) and
// rejects any non-ugnot coin so coins can never be stranded.
func optionalUgnotSend() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	amount := sent.AmountOf("ugnot")
	if len(sent) != 1 || amount <= 0 {
		panic("send only ugnot to fund the cleanup job")
	}
	return amount
}

// OpenCleanupJob registers a recurring cleanup job on the Lamplighter
// registry and optionally funds it with any ugnot attached to the call.
// Only the realm admin (feeAdmin) may call it, and only via a direct user call.
// To change the interval or reward later, call CloseCleanupJob first (which
// refunds all unused oil) and then OpenCleanupJob with the new parameters.
func OpenCleanupJob(cur realm, firstDue, interval, rewardUgnot int64) uint64 {
	mustCleanupAdmin(cur)
	if cleanupActive {
		panic("cleanup job is already open; close it first")
	}
	if interval <= 0 {
		panic("cleanup interval must be positive")
	}
	funded := optionalUgnotSend()

	id := registry.Register(cross(cur), cleanupJobName, firstDue, interval, rewardUgnot, runCleanup)
	cleanupActive = true
	cleanupJobID = id
	cleanupInterval = interval
	cleanupReward = rewardUgnot

	if funded > 0 {
		sendUgnot(cur, chain.PackageAddress(registry.Path()), funded)
		registry.Credit(cross(cur), id, funded)
	}

	chain.Emit("CleanupJobOpened",
		"job", strconv.FormatUint(id, 10),
		"firstDue", strconv.FormatInt(firstDue, 10),
		"interval", strconv.FormatInt(interval, 10),
		"rewardUgnot", strconv.FormatInt(rewardUgnot, 10),
		"fundedUgnot", strconv.FormatInt(funded, 10),
	)
	return id
}

// FundCleanupJob adds the ugnot attached to this direct admin call to the
// active Lamplighter cleanup job's oil balance. Rewards are held in the
// Lamplighter registry, completely separate from task escrow.
func FundCleanupJob(cur realm) {
	mustCleanupAdmin(cur)
	if !cleanupActive {
		panic("no active cleanup job to fund")
	}
	amount := optionalUgnotSend()
	if amount <= 0 {
		panic("send positive ugnot to fund the cleanup job")
	}
	sendUgnot(cur, chain.PackageAddress(registry.Path()), amount)
	registry.Credit(cross(cur), cleanupJobID, amount)
	chain.Emit("CleanupJobFunded",
		"job", strconv.FormatUint(cleanupJobID, 10),
		"amountUgnot", strconv.FormatInt(amount, 10),
		"balanceUgnot", strconv.FormatInt(registry.Balance(cleanupJobID), 10),
	)
}

// CloseCleanupJob cancels the active Lamplighter cleanup job and refunds all
// unused oil to refundTo. refundTo cannot be this realm, so coins can never
// be stranded in escrow. Only the realm admin may call it, with no coins sent.
func CloseCleanupJob(cur realm, refundTo address) {
	mustCleanupAdmin(cur)
	if len(unsafe.OriginSend()) != 0 {
		panic("CloseCleanupJob does not accept coins")
	}
	if !cleanupActive {
		panic("no active cleanup job to close")
	}
	if !refundTo.IsValid() {
		panic("invalid refund address")
	}
	if refundTo == cur.Address() {
		panic("refund address cannot be this realm")
	}
	id := cleanupJobID
	var remaining int64
	if registry.Exists(id) {
		remaining = registry.Balance(id)
	}
	cleanupActive = false
	cleanupJobID = 0
	cleanupInterval = 0
	cleanupReward = 0

	registry.Cancel(cross(cur), id, refundTo)
	chain.Emit("CleanupJobClosed",
		"job", strconv.FormatUint(id, 10),
		"refundTo", refundTo.String(),
		"refundedUgnot", strconv.FormatInt(remaining, 10),
	)
}

// runCleanup is the unexported Lamplighter callback. It checks both the
// caller (must be the Lamplighter registry) and the job ID (must match this
// realm's active cleanupJobID), then processes up to cleanupBatchSize overdue
// tasks from deadlineIndex. Tasks that are not ready are skipped without
// panicking. If nothing is overdue, it returns an error so the transaction
// reverts, no reward is paid, and the job stays due.
func runCleanup(cur realm, jobID uint64) error {
	if cur.Previous().PkgPath() != registry.Path() || !cleanupActive || jobID != cleanupJobID {
		return errors.New("not the active cleanup job")
	}

	now := time.Now()
	end := padUnix(now.Unix()) + "/99999999"
	type workItem struct {
		task *Task
		kind string
	}
	var batch []workItem
	var staleKeys []string

	deadlineIndex.Iterate("", end, func(k string, v any) bool {
		id := v.(int)
		tv := tasks.Get(padID(id))
		if tv == nil {
			staleKeys = append(staleKeys, k)
			return false
		}
		t := tv.(*Task)
		if t.Settled {
			staleKeys = append(staleKeys, k)
			return false
		}
		kind := taskOverdueKind(t, now)
		if kind == "" {
			// Task's unix second equals now.Unix() but nanosecond has not
			// passed, or its status changed; skip without panicking.
			return false
		}
		batch = append(batch, workItem{task: t, kind: kind})
		return len(batch) >= cleanupBatchSize
	})

	if len(batch) == 0 {
		return errors.New("no overdue tasks")
	}

	for _, k := range staleKeys {
		deadlineIndex.Remove(k)
	}

	var timeouts, hashTimeouts, releases int
	for _, item := range batch {
		switch item.kind {
		case "hash-timeout":
			timeoutHashTaskInternal(cur, item.task)
			hashTimeouts++
		case "complete-timeout":
			timeoutTaskInternal(cur, item.task)
			timeouts++
		case "review-release":
			releasePaymentInternal(cur, item.task)
			releases++
		}
	}

	processed := timeouts + hashTimeouts + releases
	chain.Emit("CleanupRan",
		"job", strconv.FormatUint(jobID, 10),
		"processed", strconv.Itoa(processed),
		"timeouts", strconv.Itoa(timeouts),
		"hashTimeouts", strconv.Itoa(hashTimeouts),
		"releases", strconv.Itoa(releases),
	)
	return nil
}

func renderCleanupAbout() string {
	status := "closed"
	if cleanupActive {
		status = "active (Lamplighter job #" + strconv.FormatUint(cleanupJobID, 10) +
			", reward " + fmtUgnot(cleanupReward) + " per run"
		if registry.Exists(cleanupJobID) {
			status += ", oil balance " + fmtUgnot(registry.Balance(cleanupJobID))
		}
		status += ")"
	}
	return "## Automated cleanup (Lamplighter)\n\n" +
		"Overdue housekeeping — `TimeoutTask`, `TimeoutHashTask`, and `ReleasePayment` after a review window ends — can be run by anyone directly, or by a recurring [Lamplighter](https://gno.land/" + strings.TrimPrefix(registry.Path(), "gno.land/") + ") job.\n\n" +
		"- Status: **" + status + "** · batch size: **" + strconv.Itoa(cleanupBatchSize) + " tasks/run** · currently overdue: **" + strconv.Itoa(OverdueCount()) + "**.\n" +
		"- Active tasks are indexed by deadline so each run only processes up to " + strconv.Itoa(cleanupBatchSize) + " overdue tasks, staying within Lamplighter's default 30M gas and 0.05 GNOT storage deposit limits.\n" +
		"- When nothing is overdue, the callback returns an error so no reward is paid and the job stays due.\n" +
		"- Rewards come from separate Lamplighter oil funded by the realm admin (`OpenCleanupJob` / `FundCleanupJob`), never from task escrow. `CloseCleanupJob` cancels the job and refunds all unused oil.\n\n"
}
