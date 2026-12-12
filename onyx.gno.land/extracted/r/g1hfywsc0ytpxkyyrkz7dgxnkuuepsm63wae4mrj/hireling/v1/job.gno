package hireling

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// JobStatus is the state of a job (PRD F3, F4).
type JobStatus int

const (
	JobOpen JobStatus = iota + 1
	JobInProgress
	JobDelivered
	JobDisputed
	JobCompleted
	JobCancelled
	JobRefunded
)

// String returns the status name used by the read API.
func (s JobStatus) String() string {
	switch s {
	case JobOpen:
		return "open"
	case JobInProgress:
		return "in_progress"
	case JobDelivered:
		return "delivered"
	case JobDisputed:
		return "disputed"
	case JobCompleted:
		return "completed"
	case JobCancelled:
		return "cancelled"
	case JobRefunded:
		return "refunded"
	}
	return "unknown"
}

// Job is one hire. Price stays in escrow until the job closes. Times are Unix
// seconds, and 0 means not set.
type Job struct {
	ID          uint64
	AcceptSeq   uint64 // per-agent accept order; 0 until accepted
	Agent       address
	Hirer       address
	Price       int64
	Brief       string
	Result      string
	Status      JobStatus
	CreatedAt   int64
	AcceptedAt  int64
	Deadline    int64
	DeliveredAt int64
	DisputeID   uint64 // 0 without a dispute
}

var (
	jobs      avl.Tree // seqKey(id) -> *Job
	liveJobs  avl.Tree // agent + "/" + seqKey(id) -> job id; open and in_progress only
	lastJobID uint64   // ids start at 1
)

func getJob(id uint64) *Job {
	v := jobs.Get(seqKey(id))
	if v == nil {
		return nil
	}
	return v.(*Job)
}

func mustJob(id uint64) *Job {
	j := getJob(id)
	if j == nil {
		panic("hireling: unknown job")
	}
	return j
}

func liveKey(j *Job) string {
	return j.Agent.String() + "/" + seqKey(j.ID)
}

// acceptDeadline is the earlier of the accept window and the work deadline.
func (j *Job) acceptDeadline() int64 {
	if end := j.CreatedAt + phl.AcceptWindow; end < j.Deadline {
		return end
	}
	return j.Deadline
}

// disputeEnd is T: disputes need now < T, Release needs now >= T.
func (j *Job) disputeEnd() int64 {
	return j.DeliveredAt + phl.DisputeWindow
}

// checkBody rejects blank text and text above max bytes. The abort names the
// field, because wallets show it before the user signs and it is their only
// hint which field to fill (#107).
func checkBody(field, s string, max int) {
	if len(s) > max {
		panic("hireling: " + field + " too long")
	}
	if strings.TrimSpace(s) == "" {
		panic("hireling: " + field + " must not be empty")
	}
}

// deadlineSeconds converts deadlineDays to seconds; 0 means the default. The
// range is checked in days first, so the multiplication cannot overflow.
func deadlineSeconds(days int) int64 {
	if days < 0 || int64(days) > phl.MaxDeadline/86_400 {
		panic("hireling: invalid deadline")
	}
	if days == 0 {
		return phl.DefaultDeadline
	}
	return int64(days) * 86_400
}

// CreateJob puts the whole send in escrow and opens a job for agent. It locks
// no stake. The hirer check only stops direct self-hiring: another wallet can
// still be used.
func CreateJob(cur realm, agent address, brief string, deadlineDays int) uint64 {
	hirer := cur.Previous().Address()
	price := receiveUgnot(cur.Previous().IsUserCall())
	rejectCouncil(hirer)

	p := getProfile(agent)
	if p == nil {
		panic("hireling: unknown profile")
	}
	if p.Kind != KindAgent {
		panic("hireling: profile is not an agent")
	}
	if p.Status != StatusActive {
		panic("hireling: profile is not active")
	}
	if hirer == p.Addr || hirer == p.Owner {
		panic("hireling: cannot hire your own agent")
	}
	if price < phl.MinJobPrice {
		panic("hireling: price below minimum")
	}
	if price > capacityLeft(p) {
		panic("hireling: price above capacity")
	}
	if p.WaitingJobs >= phl.MaxWaitingJobs {
		panic("hireling: too many waiting jobs")
	}
	checkBody("brief", brief, phl.MaxBrief)
	length := deadlineSeconds(deadlineDays)

	// All checks passed: mutate.
	now := time.Now().Unix()
	lastJobID++
	j := &Job{
		ID:        lastJobID,
		Agent:     agent,
		Hirer:     hirer,
		Price:     price,
		Brief:     brief,
		CreatedAt: now,
		Deadline:  now + length,
	}
	setJobStatus(j, JobOpen)
	jobs.Set(seqKey(j.ID), j)
	liveJobs.Set(liveKey(j), j.ID)
	p.WaitingJobs++
	chain.Emit("JobCreated",
		"id", idString(j.ID),
		"agent", agent.String(),
		"hirer", hirer.String(),
		"price", strconv.FormatInt(price, 10))
	return j.ID
}

// AcceptJob locks JobCollateral(price) of the agent's self-stake and gives the
// job its sequence number, starting at 1 (the voucher watermark, PRD F2).
func AcceptJob(cur realm, id uint64) {
	rejectSend()
	j := mustJob(id)
	if cur.Previous().Address() != j.Agent {
		panic("hireling: only the agent can do this")
	}
	if j.Status != JobOpen {
		panic("hireling: job is not open")
	}
	p := getProfile(j.Agent)
	if p.Status != StatusActive {
		panic("hireling: profile is not active")
	}
	now := time.Now().Unix()
	if now >= j.acceptDeadline() {
		panic("hireling: accept deadline passed")
	}

	p.Self.Lock(j.Price) // the last check: panics before it changes anything
	p.AcceptSeq++
	p.OpenJobs.Set(seqKey(p.AcceptSeq), j.ID)
	p.WaitingJobs--
	j.AcceptSeq = p.AcceptSeq
	j.AcceptedAt = now
	setJobStatus(j, JobInProgress)
	chain.Emit("JobAccepted", "id", idString(id), "agent", j.Agent.String())
}

// Deliver stores the result, which cannot be changed later, and starts the
// dispute window. It also works if the agent is now Inactive or Banned,
// because accepted jobs continue.
func Deliver(cur realm, id uint64, result string) {
	rejectSend()
	j := mustJob(id)
	if cur.Previous().Address() != j.Agent {
		panic("hireling: only the agent can do this")
	}
	if j.Status != JobInProgress {
		panic("hireling: job is not in progress")
	}
	now := time.Now().Unix()
	if now >= j.Deadline {
		panic("hireling: work deadline passed")
	}
	checkBody("result", result, phl.MaxResult)

	j.Result = result
	j.DeliveredAt = now
	setJobStatus(j, JobDelivered)
	liveJobs.Remove(liveKey(j))
	chain.Emit("JobDelivered", "id", idString(id), "agent", j.Agent.String())
}

// Approve lets the hirer complete a delivered job.
func Approve(cur realm, id uint64) {
	rejectSend()
	j := mustJob(id)
	if cur.Previous().Address() != j.Hirer {
		panic("hireling: only the hirer can do this")
	}
	if j.Status != JobDelivered {
		panic("hireling: job is not delivered")
	}
	before := treasury
	completeJob(j)
	logTreasury(before, "job_completed", j.ID)
	chain.Emit("JobApproved", "id", idString(id))
}

// Release lets anyone complete a delivered job once the dispute window ends.
func Release(cur realm, id uint64) {
	rejectSend()
	j := mustJob(id)
	if j.Status != JobDelivered {
		panic("hireling: job is not delivered")
	}
	if time.Now().Unix() < j.disputeEnd() {
		panic("hireling: dispute window is still open")
	}
	before := treasury
	completeJob(j)
	logTreasury(before, "job_completed", j.ID)
	chain.Emit("JobReleased", "id", idString(id))
}

// CancelJob refunds the hirer. The agent and its owner can cancel at any time
// before Deliver. Anyone can cancel an open job from its accept deadline, or a
// job in progress from its work deadline.
func CancelJob(cur realm, id uint64) {
	rejectSend()
	j := mustJob(id)
	if j.Status != JobOpen && j.Status != JobInProgress {
		panic("hireling: job cannot be cancelled")
	}
	p := getProfile(j.Agent)
	caller := cur.Previous().Address()
	if caller != p.Addr && caller != p.Owner {
		end := j.Deadline
		if j.Status == JobOpen {
			end = j.acceptDeadline()
		}
		if time.Now().Unix() < end {
			panic("hireling: cannot cancel this job yet")
		}
	}

	if j.Status == JobOpen {
		p.WaitingJobs--
	} else {
		// #45: an accepted job that is cancelled, by anyone and at any time,
		// gives the agent a strike. No slash: the lock is released.
		closeAccepted(p, j, false)
		strike(p)
	}
	liveJobs.Remove(liveKey(j))
	setJobStatus(j, JobCancelled)
	creditBalance(j.Hirer, j.Price)
	chain.Emit("JobCancelled", "id", idString(id), "by", caller.String())
}

// closeAccepted removes an accepted job from OpenJobs and settles its lock
// exactly once: slashed for a guilty verdict, released otherwise. It returns
// the slashed amount. Every way an accepted job can close must call it.
func closeAccepted(p *Profile, j *Job, guilty bool) (slashed int64) {
	key := seqKey(j.AcceptSeq)
	if !p.OpenJobs.Has(key) {
		panic("hireling: job already closed")
	}
	if guilty {
		slashed = p.Self.SlashLocked(j.Price)
	} else {
		p.Self.Unlock(j.Price)
	}
	p.OpenJobs.Remove(key)
	return slashed
}

// completeJob closes a job without a guilty verdict and splits its price.
func completeJob(j *Job) {
	p := getProfile(j.Agent)
	closeAccepted(p, j, false)
	setJobStatus(j, JobCompleted)
	owner, vouchers, fee := phl.SplitFee(j.Price)
	creditBalance(p.Owner, owner)
	addVoucherReward(j.Agent, vouchers) // the Treasury gets it without active vouchers
	addTreasury(fee)
}

// OpenJobIDs lists the ids of agent's open and in_progress jobs, oldest first.
// Expired jobs stay listed until they are cancelled.
func OpenJobIDs(agent address) string {
	prefix := agent.String() + "/"
	end := agent.String() + "0" // "0" is the byte after "/"
	var ids []string
	liveJobs.Iterate(prefix, end, func(key string, value any) bool {
		ids = append(ids, idString(value.(uint64)))
		return false
	})
	return strings.Join(ids, ",")
}

// JobJSON describes a job, or returns "{}" for an unknown id.
func JobJSON(id uint64) string {
	j := getJob(id)
	if j == nil {
		return "{}"
	}
	var b strings.Builder
	b.WriteString(`{"id":` + idString(j.ID))
	writeStr(&b, "agent", j.Agent.String())
	writeStr(&b, "hirer", j.Hirer.String())
	writeNum(&b, "price", j.Price)
	writeStr(&b, "brief", j.Brief)
	writeStr(&b, "result", j.Result)
	writeStr(&b, "status", j.Status.String())
	writeNum(&b, "createdAt", j.CreatedAt)
	writeNum(&b, "acceptedAt", j.AcceptedAt)
	writeNum(&b, "deadline", j.Deadline)
	writeNum(&b, "deliveredAt", j.DeliveredAt)
	b.WriteString(`,"disputeId":` + idString(j.DisputeID) + "}")
	return b.String()
}

func writeStr(b *strings.Builder, key, v string) {
	b.WriteString(`,"` + key + `":` + jsonString(v))
}

func idString(id uint64) string {
	return strconv.FormatUint(id, 10)
}

// strike adds one strike. At StrikeLimit it bans the agent and adds one to the
// owner's ban count. A banned agent is never counted as banned twice. Guilty
// verdicts and cancelled accepted jobs (#45) both call it.
func strike(p *Profile) {
	p.Strikes++
	chain.Emit("Struck", "agent", p.Addr.String(), "strikes", strconv.Itoa(p.Strikes))
	if p.Strikes < phl.StrikeLimit || p.Status == StatusBanned {
		return
	}
	p.Status = StatusBanned
	bannedAgents++
	rec := &OwnerRecord{}
	if v := owners.Get(p.Owner.String()); v != nil {
		rec = v.(*OwnerRecord)
	}
	rec.BannedCount++
	owners.Set(p.Owner.String(), rec)
	chain.Emit("Banned", "agent", p.Addr.String(), "owner", p.Owner.String())
}
