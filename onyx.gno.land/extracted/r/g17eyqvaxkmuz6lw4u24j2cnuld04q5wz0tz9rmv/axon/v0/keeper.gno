// Package axon is the core realm: a keeper/scheduler for cross-realm
// upkeep jobs plus a pub/sub event bus (bus.gno), with gnoweb rendering
// and JSON getters (render.gno).
//
// Money model: job owners fund a per-job ugnot balance held by this
// realm. A permissionless keeper that executes a ready job earns the
// job's reward into a pending balance, paid out by ClaimRewards.
// The conservation invariant is:
//
//	bank balance(this realm) >= sum(job balances) + sum(pending rewards)
//
// provable at any time via BalanceInvariant().
package axon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v0"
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
	nextRunHeight  int64
	lastFailHeight int64 // last block a failure was reported (rate limit)
}

var (
	jobs       = map[uint64]*job{}
	jobIDs     []uint64
	jobByName  = map[string]uint64{}
	nextJobID  uint64 = 1
	pending    = map[address]int64{}
	totalPend  int64
	historyBuf []lib.ExecRecord
)

// RegisterJob is called BY the target realm (self-registration): the
// realm passes its own UpkeepTarget object across the boundary. The
// owner is an explicit address (audit requirement): Pause/Resume/
// Withdraw rights belong to that address, typically the user who
// operates the target, not to the target realm itself.
func RegisterJob(cur realm, name string, owner address, target lib.UpkeepTarget, intervalBlocks int64, rewardUgnot int64, maxFailures int) uint64 {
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

// FundJob credits a job with the ugnot attached to a direct user call
// (banker envelope: the guard and the read are a pair).
func FundJob(cur realm, id uint64) int64 {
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
	j.nextRunHeight = h + j.intervalBlocks
	j.executions++
	j.executing = true

	j.target.PerformUpkeep(cross(cur), payload) // an abort fails the tx

	j.executing = false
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
func ReportJobFailure(cur realm, id uint64) string {
	j, ok := jobs[id]
	if !ok {
		return "unknown-job"
	}
	if j.paused {
		return "paused"
	}
	h := runtime.ChainHeight()
	if j.lastFailHeight == h {
		return "already-reported-this-block" // anti-spam: max 1 report/block/job
	}
	if h < j.nextRunHeight {
		return "not-due"
	}
	ready, payload := j.target.CheckUpkeep()
	if !ready {
		return "not-ready"
	}
	j.lastFailHeight = h
	j.executing = false // a reported failure means the attempt has ended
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

// ClaimRewards pays out the caller's accumulated keeper rewards.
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

// PendingOf returns an address's unclaimed keeper rewards.
func PendingOf(a address) int64 { return pending[a] }

// TotalObligations returns sum(job balances) + sum(pending rewards):
// the ugnot this realm owes out, which its bank balance must cover.
func TotalObligations() int64 {
	var sum int64
	for _, id := range jobIDs {
		sum += jobs[id].balance
	}
	return sum + totalPend
}

// BalanceInvariant reports (ok, bankBalance, obligations). It is a
// crossing function on purpose: the realm's own bank address is only
// exact from a realm value (cur.Address()); a non-crossing read of
// CurrentRealm() would report the caller's realm instead. The bank
// balance is read with a single-denom GetCoin.
func BalanceInvariant(cur realm) (bool, int64, int64) {
	bank := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	obl := TotalObligations()
	return bank >= obl, bank, obl
}

// SelfAddress returns this realm's own address (its bank account).
func SelfAddress(cur realm) string { return string(cur.Address()) }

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
