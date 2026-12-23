// Package axon is the core realm: a keeper/scheduler for cross-realm
// upkeep jobs plus a pub/sub event bus (bus.gno), with gnoweb rendering
// and JSON getters (render.gno).
//
// Money model (v1, unified): job owners fund a per-job ugnot balance,
// and subscription owners fund a per-subscription ugnot balance that
// pays relayers for successful deliveries. Keepers and relayers earn
// into one shared pending balance, paid out by ClaimRewards. The
// conservation invariant is:
//
//	bank balance(this realm) >= sum(job balances)
//	                          + sum(subscription balances)
//	                          + sum(pending rewards)
//
// provable at any time via BalanceInvariant() / TotalObligations().
package axon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
)

// maxJobs bounds total registered jobs (storage discipline).
const maxJobs = 256

type job struct {
	id             uint64
	name           string
	owner          address
	target         lib.UpkeepTarget
	targetPath     string
	intervalBlocks int64
	rewardUgnot    int64
	balance        int64
	paused         bool
	executing      bool // reentrancy guard: true while PerformUpkeep runs
	failures       int
	maxFailures    int
	executions     int
	lastRunHeight  int64
	lastOKHeight   int64 // last block with a successful execution (-1 = never)
	nextRunHeight  int64
	lastFailHeight int64 // last block a failure was reported (rate limit)

	allowRelayers []address // v1: optional attested-report allowlist
}

var (
	jobs       = map[uint64]*job{}
	jobIDs     []uint64
	jobByName  = map[string]uint64{}
	nextJobID  uint64 = 1
	pending    = map[address]int64{}
	totalPend  int64
	historyBuf []lib.ExecRecord

	// selfAddr caches this realm's own address the first time a
	// crossing entry point observes it, so non-crossing readers
	// (Render) can still read the realm's bank balance for the
	// invariant badge. It is write-once and only ever set from a
	// realm value the VM itself supplies.
	selfAddr address
)

// noteSelf records the realm's own address from a crossing call.
func noteSelf(cur realm) {
	if string(selfAddr) == "" {
		selfAddr = cur.Address()
	}
}

// RegisterJob is called BY the target realm (self-registration): the
// realm passes its own UpkeepTarget object across the boundary. The
// owner is an explicit address (audit requirement): Pause/Resume/
// Withdraw rights belong to that address, typically the user who
// operates the target, not to the target realm itself.
func RegisterJob(cur realm, name string, owner address, target lib.UpkeepTarget, intervalBlocks int64, rewardUgnot int64, maxFailures int) uint64 {
	noteSelf(cur)
	if !lib.ValidJobName(name) {
		panic("axon: invalid job name")
	}
	if _, exists := jobByName[name]; exists {
		panic("axon: duplicate job name " + name)
	}
	if len(jobs) >= maxJobs {
		panic("axon: job registry full")
	}
	if string(owner) == "" {
		panic("axon: owner required")
	}
	if rewardUgnot <= 0 || rewardUgnot > lib.MaxRewardUgnot {
		panic("axon: reward out of bounds")
	}
	if target == nil {
		panic("axon: nil upkeep target")
	}
	if intervalBlocks < 0 {
		panic("axon: negative interval")
	}
	src := cur.Previous().PkgPath()
	if src == "" {
		panic("axon: RegisterJob must be called by the target realm")
	}
	if maxFailures < 1 {
		maxFailures = 3
	}
	if maxFailures > 100 {
		maxFailures = 100
	}
	id := nextJobID
	nextJobID++
	j := &job{
		id: id, name: name, owner: owner, target: target, targetPath: src,
		intervalBlocks: intervalBlocks, rewardUgnot: rewardUgnot,
		maxFailures: maxFailures, nextRunHeight: runtime.ChainHeight(),
		lastRunHeight: -1, lastOKHeight: -1,
	}
	jobs[id] = j
	jobIDs = append(jobIDs, id)
	jobByName[name] = id
	chain.Emit("JobRegistered", "job", name, "target", src)
	return id
}

func mustJob(id uint64) *job {
	j, ok := jobs[id]
	if !ok {
		panic("axon: unknown job")
	}
	return j
}

func mustOwn(cur realm, j *job) {
	if cur.Previous().Address() != j.owner {
		panic("axon: only the job owner")
	}
}

func inAddrList(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// --- v1: optional relayer allowlist (attested-report access control) ---

// AddJobRelayer adds an address to the job's relayer allowlist
// (owner only). While the list is empty, failure reports are open to
// anyone (v0 behavior); once non-empty, ReportJobFailure accepts only
// the owner (always — the anti-deadlock escape hatch) and listed
// relayers.
func AddJobRelayer(cur realm, id uint64, relayer address) {
	j := mustJob(id)
	mustOwn(cur, j)
	if string(relayer) == "" {
		panic("axon: relayer required")
	}
	if inAddrList(j.allowRelayers, relayer) {
		return
	}
	if len(j.allowRelayers) >= lib.MaxRelayers {
		panic("axon: relayer allowlist full")
	}
	j.allowRelayers = append(j.allowRelayers, relayer)
}

// RemoveJobRelayer removes an address from the job's allowlist
// (owner only).
func RemoveJobRelayer(cur realm, id uint64, relayer address) {
	j := mustJob(id)
	mustOwn(cur, j)
	for i, x := range j.allowRelayers {
		if x == relayer {
			j.allowRelayers = append(j.allowRelayers[:i], j.allowRelayers[i+1:]...)
			return
		}
	}
}

// checkJobReporter enforces the allowlist for ReportJobFailure.
func checkJobReporter(cur realm, j *job) {
	if len(j.allowRelayers) == 0 {
		return // open reporting (v0 behavior)
	}
	caller := cur.Previous().Address()
	if caller == j.owner || inAddrList(j.allowRelayers, caller) {
		return
	}
	panic("axon: relayer not allowed")
}

// FundJob credits a job with the ugnot attached to a direct user call
// (banker envelope: the guard and the read are a pair).
func FundJob(cur realm, id uint64) int64 {
	noteSelf(cur)
	if !cur.Previous().IsUserCall() {
		panic("axon: funding requires a direct user call")
	}
	j := mustJob(id)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("axon: no ugnot sent")
	}
	j.balance += sent
	chain.Emit("JobFunded", "job", j.name, "amount", strconv.FormatInt(sent, 10))
	return j.balance
}

// CheckJob is the read-only readiness probe used by keeper daemons via
// vm/qeval. A job is only "ready" when executing it could actually
// succeed and pay out: not paused, not mid-execution, past its
// cooldown, AND funded at least its reward — otherwise a polling
// daemon would burn its own gas on ExecuteJob transactions that can
// only end in "insufficient-balance" (the gas-drain guard).
func CheckJob(id uint64) (bool, string) {
	j, ok := jobs[id]
	if !ok || j.paused || j.executing {
		return false, ""
	}
	if runtime.ChainHeight() < j.nextRunHeight {
		return false, ""
	}
	if j.balance < j.rewardUgnot {
		return false, ""
	}
	return j.target.CheckUpkeep()
}

// ExecuteJob is permissionless. Soft states (paused, cooldown,
// not-ready, insufficient balance) are returned, not panicked, so a
// polling daemon can call it blindly. If the target aborts, the
// whole transaction aborts with it — revive() cannot prevent that on
// a real chain in v1.8.0 (it is enabled in the test VM only). The
// schedule markers are therefore written before the cross-realm call
// (a failed attempt consumes its slot), but the money moves only
// after the call returns, so a failed execution never moves funds in
// any environment. The keeper records the failure afterwards via
// ReportJobFailure, which drives the circuit breaker.
func ExecuteJob(cur realm, id uint64) string {
	j, ok := jobs[id]
	if !ok {
		return "unknown-job"
	}
	if j.paused {
		return "paused"
	}
	if j.executing {
		return "executing" // reentrant call from inside PerformUpkeep
	}
	h := runtime.ChainHeight()
	if h < j.nextRunHeight {
		return "cooldown"
	}
	ready, payload := j.target.CheckUpkeep()
	if !ready {
		return "not-ready"
	}
	if j.balance < j.rewardUgnot {
		return "insufficient-balance"
	}
	keeper := cur.Previous().Address()

	j.lastRunHeight = h
	// Interval 0 means "every block", i.e. at most one execution
	// per block — never several in the same block. The schedule
	// marker is written before the cross-realm call, so this also
	// puts nested ExecuteJob calls into cooldown.
	interval := j.intervalBlocks
	if interval < 1 {
		interval = 1
	}
	j.nextRunHeight = h + interval
	j.executions++
	j.executing = true
	// Clear the guard on every exit path out of this frame. (An
	// abort inside PerformUpkeep rolls the flag back on-chain; in
	// the test VM the flag can be left set after a caught abort,
	// which ReportJobFailure/ResumeJob recover — see there.)
	defer func() { j.executing = false }()

	j.target.PerformUpkeep(cross(cur), payload) // an abort fails the tx

	j.lastOKHeight = h
	if j.balance < j.rewardUgnot {
		// Defense in depth: the upkeep (or something it called)
		// moved funds out from under this execution. Abort the
		// whole transaction rather than letting the balance go
		// negative and the reward be paid from other jobs' money.
		panic("axon: job balance drained during upkeep")
	}
	j.balance -= j.rewardUgnot
	pending[keeper] += j.rewardUgnot
	totalPend += j.rewardUgnot
	j.failures = 0
	historyBuf = lib.PushExec(historyBuf, lib.ExecRecord{
		JobID: id, Height: h, Keeper: string(keeper), Payload: payload, Success: true,
	})
	chain.Emit("JobExecuted", "job", j.name, "keeper", string(keeper), "payload", payload)
	return "executed:" + payload
}

// ReportJobFailure records one failed ExecuteJob attempt, observed by
// a keeper whose execution transaction aborted (in v1.8.0 an aborting
// target leaves no on-chain trace by itself, so failure accounting is
// attested — the same split the bus uses for MarkDeliveryFailed).
// Preconditions are checked on-chain: the job must be due and its
// target must currently report ready. When the consecutive-failure
// budget is exhausted the job auto-pauses (circuit breaker); the
// owner can ResumeJob. A wrongful report can only nudge a job toward
// a resumable pause — it can never move funds.
//
// v1 access rule: while the job's relayer allowlist is empty anyone
// may report (v0 behavior); once the owner adds relayers, only the
// owner (always allowed — the escape hatch, so a dead relayer set can
// never deadlock failure accounting) or a listed relayer may report.
func ReportJobFailure(cur realm, id uint64) string {
	j, ok := jobs[id]
	if !ok {
		return "unknown-job"
	}
	checkJobReporter(cur, j)
	if j.paused {
		return "paused"
	}
	if j.executing && cur.Previous().PkgPath() == j.targetPath {
		// A report from the target realm itself while its upkeep
		// is running is reentrant: it must never clear the guard
		// that keeps nested ExecuteJob calls out. (On-chain the
		// flag is otherwise unobservable mid-execution — an abort
		// rolls it back. A report from anyone else that still
		// sees it set is recovering a stuck flag after an aborted
		// attempt, and clearing it below is safe: the schedule
		// marker already puts nested executions into cooldown.)
		return "executing"
	}
	h := runtime.ChainHeight()
	if j.lastFailHeight == h {
		return "already-reported-this-block" // anti-spam: max 1 report/block/job
	}
	// Due normally, or an attempt in this very block that did not
	// succeed: its schedule marker already advanced (interval 0
	// now means next block), but the failure is still reportable
	// in the block it happened. A same-block success is not
	// reportable — there is no failure to attest.
	attemptedThisBlock := j.lastRunHeight == h && j.lastOKHeight < h
	if h < j.nextRunHeight && !attemptedThisBlock {
		return "not-due"
	}
	ready, payload := j.target.CheckUpkeep()
	if !ready {
		return "not-ready"
	}
	j.lastFailHeight = h
	j.executing = false // stuck-flag recovery; see the guard above
	j.failures++
	historyBuf = lib.PushExec(historyBuf, lib.ExecRecord{
		JobID: id, Height: h, Keeper: string(cur.Previous().Address()), Payload: payload, Success: false,
	})
	chain.Emit("JobFailed", "job", j.name, "failures", strconv.Itoa(j.failures))
	if j.failures >= j.maxFailures {
		j.paused = true
		chain.Emit("JobAutoPaused", "job", j.name)
		return "reported:auto-paused"
	}
	return "reported"
}

// PauseJob halts a job (owner only).
func PauseJob(cur realm, id uint64) {
	j := mustJob(id)
	mustOwn(cur, j)
	j.paused = true
}

// ResumeJob unpauses a job and clears its failure count (owner only).
func ResumeJob(cur realm, id uint64) {
	j := mustJob(id)
	mustOwn(cur, j)
	if j.executing && cur.Previous().PkgPath() != "" {
		// When the owner is the target realm itself, a reentrant
		// ResumeJob from inside PerformUpkeep must not clear the
		// executing guard. The owner calling directly (a user
		// call) is the recovery path and stays allowed.
		panic("axon: job is executing")
	}
	j.paused = false
	j.failures = 0
	j.executing = false
}

// WithdrawJob returns the job's whole remaining balance to its owner.
func WithdrawJob(cur realm, id uint64) int64 {
	j := mustJob(id)
	mustOwn(cur, j)
	if j.executing {
		// CRITICAL guard: a target whose owner is its own realm
		// could otherwise call WithdrawJob from inside
		// PerformUpkeep, drain the balance to 0, and let
		// ExecuteJob push the balance negative afterwards —
		// paying the keeper reward out of other jobs' deposits.
		panic("axon: job is executing")
	}
	amt := j.balance
	if amt <= 0 {
		panic("axon: nothing to withdraw")
	}
	j.balance = 0
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), j.owner, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	chain.Emit("JobWithdrawn", "job", j.name, "amount", strconv.FormatInt(amt, 10))
	return amt
}

// ClaimRewards pays out the caller's accumulated keeper and delivery
// rewards (one shared pending balance in v1).
func ClaimRewards(cur realm) int64 {
	keeper := cur.Previous().Address()
	amt := pending[keeper]
	if amt <= 0 {
		panic("axon: nothing to claim")
	}
	pending[keeper] = 0
	totalPend -= amt
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), keeper, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	chain.Emit("RewardsClaimed", "keeper", string(keeper), "amount", strconv.FormatInt(amt, 10))
	return amt
}

// --- read-only accounting ---

// JobBalance returns a job's remaining funded balance.
func JobBalance(id uint64) int64 {
	if j, ok := jobs[id]; ok {
		return j.balance
	}
	return 0
}

// PendingOf returns an address's unclaimed keeper/delivery rewards.
func PendingOf(a address) int64 { return pending[a] }

// TotalObligations returns sum(job balances) + sum(subscription
// balances) + sum(pending rewards): the ugnot this realm owes out,
// which its bank balance must cover (v1 unified invariant).
func TotalObligations() int64 {
	var sum int64
	for _, id := range jobIDs {
		sum += jobs[id].balance
	}
	for _, s := range subs {
		sum += s.balance
	}
	return sum + totalPend
}

// BalanceInvariant reports (ok, bankBalance, obligations). It is a
// crossing function on purpose: the realm's own bank address is only
// exact from a realm value (cur.Address()); a non-crossing read of
// CurrentRealm() would report the caller's realm instead. The bank
// balance is read with a single-denom GetCoin.
func BalanceInvariant(cur realm) (bool, int64, int64) {
	noteSelf(cur)
	bank := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	obl := TotalObligations()
	return bank >= obl, bank, obl
}

// invariantStatus is the non-crossing invariant view for Render: it
// uses the cached self address (known once any crossing entry point
// has run) and reports known=false before that.
func invariantStatus() (known bool, ok bool) {
	if string(selfAddr) == "" {
		return false, false
	}
	bank := banker.NewReadonlyBanker().GetCoin(selfAddr, "ugnot")
	return true, bank >= TotalObligations()
}

// SelfAddress returns this realm's own address (its bank account).
func SelfAddress(cur realm) string {
	noteSelf(cur)
	return string(cur.Address())
}

// JobInfo returns the read-only view of one job.
func JobInfo(id uint64) lib.JobInfo {
	j := mustJob(id)
	return lib.JobInfo{
		ID: j.id, Name: j.name, Owner: string(j.owner), TargetPath: j.targetPath,
		IntervalBlocks: j.intervalBlocks, RewardUgnot: j.rewardUgnot,
		Balance: j.balance, Paused: j.paused, Failures: j.failures,
		MaxFailures: j.maxFailures, Executions: j.executions,
		LastRunHeight: j.lastRunHeight, NextRunHeight: j.nextRunHeight,
	}
}

// JobCount returns the number of registered jobs.
func JobCount() int { return len(jobIDs) }

// History returns the execution-history ring buffer (oldest first).
func History() []lib.ExecRecord { return historyBuf }
