// Package escrowdesk implements escrowed jobs on Gno.land: a poster locks
// GNOT in the realm, a worker delivers proof of work, and funds release
// to the worker on approval — or to the poster on expiry, rejection, or
// an arbiter's split decision. Release is unstoppable: if the poster
// goes silent past the review deadline, anyone can settle the job.
package escrowdesk

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxTitleLen   = 48
	MaxTextLen    = 240
	MaxPageSize   = 50
	MaxBlocks     = 1000000
	stateOpen     = 0
	stateFunded   = 1
	stateSubmitted = 2
	stateDisputed  = 3
	stateReleased  = 4
	stateRefunded  = 5
	stateExpired   = 6
	stateCancelled = 7
)

// Job stores one escrowed agreement and its lifecycle state.
type Job struct {
	ID             uint64
	Title          string
	Description    string
	Poster         address
	Worker         address
	Amount         int64
	State          uint8
	CreatedAt      int64
	SubmitDeadline int64
	ReviewDeadline int64
	ReviewBlocks   uint64
	Proof          string
	WorkerShareBps uint64
}

var (
	jobs           *avl.Tree // zero-padded id -> *Job
	nextID         uint64
	arbiterAddr    address
	totalEscrowed  int64
	totalReleased  int64
	totalRefunded  int64
	heldUgnot      int64
)

func init(cur realm) {
	jobs = avl.NewTree()
	creator := cur.Previous().Address()
	if creator == "" {
		creator = cur.Address()
	}
	arbiterAddr = creator
}

// GetArbiter returns the current dispute arbiter address.
func GetArbiter() string {
	return arbiterAddr.String()
}

// UpdateArbiter transfers the arbiter role. Only the current arbiter may call it.
func UpdateArbiter(cur realm, newArbiter string) {
	if callerAddress(cur) != arbiterAddr {
		panic("escrowdesk: only the arbiter can update the arbiter")
	}
	next := address(newArbiter)
	if next == "" {
		panic("escrowdesk: new arbiter cannot be empty")
	}
	arbiterAddr = next
}

// CreateJob escrows attached ugnot for a job. An empty worker address
// creates an open bounty anyone can claim; otherwise the job is assigned.
func CreateJob(cur realm, title string, description string, worker string, submitBlocks uint64, reviewBlocks uint64) uint64 {
	cleanTitle := sanitizeText(title, MaxTitleLen, "title")
	cleanDesc := ""
	if strings.TrimSpace(description) != "" {
		cleanDesc = sanitizeText(description, MaxTextLen, "description")
	}
	if submitBlocks == 0 || submitBlocks > MaxBlocks {
		panic("escrowdesk: submitBlocks out of range")
	}
	if reviewBlocks == 0 || reviewBlocks > MaxBlocks {
		panic("escrowdesk: reviewBlocks out of range")
	}
	poster := callerAddress(cur)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("escrowdesk: attach positive ugnot amount to escrow")
	}
	workerAddr := address(worker)
	if workerAddr != "" && workerAddr == poster {
		panic("escrowdesk: poster cannot be the assigned worker")
	}

	nextID++
	height := runtime.ChainHeight()
	state := uint8(stateFunded)
	if workerAddr == "" {
		state = stateOpen
	}
	job := &Job{
		ID:             nextID,
		Title:          cleanTitle,
		Description:    cleanDesc,
		Poster:         poster,
		Worker:         workerAddr,
		Amount:         sent,
		State:          state,
		CreatedAt:      height,
		SubmitDeadline: height + int64(submitBlocks),
		ReviewBlocks:   reviewBlocks,
	}
	jobs.Set(padID(job.ID), job)
	totalEscrowed += sent
	heldUgnot += sent

	chain.Emit("JobCreated",
		"id", strconv.FormatUint(job.ID, 10),
		"poster", poster.String(),
		"worker", workerAddr.String(),
		"ugnot", strconv.FormatInt(sent, 10),
	)
	return job.ID
}

// ClaimJob claims an open bounty. The caller becomes the worker.
func ClaimJob(cur realm, id uint64) {
	job := mustGetJob(id)
	if job.State != stateOpen {
		panic("escrowdesk: job is not open for claiming")
	}
	caller := callerAddress(cur)
	if caller == job.Poster {
		panic("escrowdesk: poster cannot claim their own bounty")
	}
	job.Worker = caller
	job.State = stateFunded
	chain.Emit("JobClaimed",
		"id", strconv.FormatUint(id, 10),
		"worker", caller.String(),
	)
}

// SubmitWork records proof of work. The poster then has ReviewBlocks
// blocks to approve or reject before the funds auto-release.
func SubmitWork(cur realm, id uint64, proof string) {
	job := mustGetJob(id)
	if callerAddress(cur) != job.Worker {
		panic("escrowdesk: only the assigned worker can submit work")
	}
	if job.State != stateFunded {
		panic("escrowdesk: job is not awaiting work")
	}
	if runtime.ChainHeight() > job.SubmitDeadline {
		panic("escrowdesk: submission deadline has passed; job can be expired")
	}
	job.Proof = sanitizeText(proof, MaxTextLen, "proof")
	job.State = stateSubmitted
	job.ReviewDeadline = runtime.ChainHeight() + int64(job.ReviewBlocks)
	chain.Emit("JobSubmitted",
		"id", strconv.FormatUint(id, 10),
		"reviewDeadline", strconv.FormatInt(job.ReviewDeadline, 10),
	)
}

// ApproveRelease releases the full escrow to the worker.
func ApproveRelease(cur realm, id uint64) {
	job := mustGetJob(id)
	if callerAddress(cur) != job.Poster {
		panic("escrowdesk: only the poster can approve release")
	}
	if job.State != stateSubmitted {
		panic("escrowdesk: job is not awaiting approval")
	}
	pay(cur, job.Worker, job.Amount)
	job.State = stateReleased
	job.WorkerShareBps = 10000
	heldUgnot -= job.Amount
	totalReleased += job.Amount
	chain.Emit("JobReleased",
		"id", strconv.FormatUint(id, 10),
		"worker", job.Worker.String(),
		"ugnot", strconv.FormatInt(job.Amount, 10),
	)
}

// RejectWork disputes submitted work. An arbiter then splits the escrow,
// or the worker can concede with AcceptRefund.
func RejectWork(cur realm, id uint64) {
	job := mustGetJob(id)
	if callerAddress(cur) != job.Poster {
		panic("escrowdesk: only the poster can reject work")
	}
	if job.State != stateSubmitted {
		panic("escrowdesk: job is not awaiting approval")
	}
	job.State = stateDisputed
	chain.Emit("JobDisputed",
		"id", strconv.FormatUint(id, 10),
		"poster", job.Poster.String(),
		"worker", job.Worker.String(),
	)
}

// AcceptRefund concedes a dispute: the full escrow returns to the poster.
func AcceptRefund(cur realm, id uint64) {
	job := mustGetJob(id)
	if callerAddress(cur) != job.Worker {
		panic("escrowdesk: only the worker can concede a dispute")
	}
	if job.State != stateDisputed {
		panic("escrowdesk: job is not in dispute")
	}
	pay(cur, job.Poster, job.Amount)
	job.State = stateRefunded
	job.WorkerShareBps = 0
	heldUgnot -= job.Amount
	totalRefunded += job.Amount
	chain.Emit("JobRefunded",
		"id", strconv.FormatUint(id, 10),
		"poster", job.Poster.String(),
		"ugnot", strconv.FormatInt(job.Amount, 10),
	)
}

// ResolveDispute splits a disputed escrow by worker share (basis points).
func ResolveDispute(cur realm, id uint64, workerShareBps uint64) {
	job := mustGetJob(id)
	if callerAddress(cur) != arbiterAddr {
		panic("escrowdesk: only the arbiter can resolve disputes")
	}
	if job.State != stateDisputed {
		panic("escrowdesk: job is not in dispute")
	}
	if workerShareBps > 10000 {
		panic("escrowdesk: workerShareBps out of range")
	}
	workerAmt := job.Amount * int64(workerShareBps) / 10000
	posterAmt := job.Amount - workerAmt
	if workerAmt > 0 {
		pay(cur, job.Worker, workerAmt)
	}
	if posterAmt > 0 {
		pay(cur, job.Poster, posterAmt)
	}
	job.State = stateReleased
	job.WorkerShareBps = workerShareBps
	heldUgnot -= job.Amount
	totalReleased += workerAmt
	totalRefunded += posterAmt
	chain.Emit("JobResolved",
		"id", strconv.FormatUint(id, 10),
		"workerUgnot", strconv.FormatInt(workerAmt, 10),
		"posterUgnot", strconv.FormatInt(posterAmt, 10),
	)
}

// CancelJob refunds an unclaimed bounty to the poster.
func CancelJob(cur realm, id uint64) {
	job := mustGetJob(id)
	if callerAddress(cur) != job.Poster {
		panic("escrowdesk: only the poster can cancel")
	}
	if job.State != stateOpen {
		panic("escrowdesk: only an unclaimed bounty can be cancelled")
	}
	pay(cur, job.Poster, job.Amount)
	job.State = stateCancelled
	heldUgnot -= job.Amount
	totalRefunded += job.Amount
	chain.Emit("JobCancelled",
		"id", strconv.FormatUint(id, 10),
		"poster", job.Poster.String(),
		"ugnot", strconv.FormatInt(job.Amount, 10),
	)
}

// SettleExpired settles a timed-out job. Anyone may call it:
// unsubmitted work refunds the poster; unreviewed work pays the worker.
func SettleExpired(cur realm, id uint64) {
	job := mustGetJob(id)
	height := runtime.ChainHeight()
	switch job.State {
	case stateOpen, stateFunded:
		if height <= job.SubmitDeadline {
			panic("escrowdesk: submission deadline has not passed")
		}
		pay(cur, job.Poster, job.Amount)
		job.State = stateExpired
		heldUgnot -= job.Amount
		totalRefunded += job.Amount
		chain.Emit("JobExpired",
			"id", strconv.FormatUint(id, 10),
			"poster", job.Poster.String(),
			"ugnot", strconv.FormatInt(job.Amount, 10),
		)
	case stateSubmitted:
		if height < job.ReviewDeadline {
			panic("escrowdesk: review deadline has not passed")
		}
		pay(cur, job.Worker, job.Amount)
		job.State = stateReleased
		job.WorkerShareBps = 10000
		heldUgnot -= job.Amount
		totalReleased += job.Amount
		chain.Emit("JobAutoReleased",
			"id", strconv.FormatUint(id, 10),
			"worker", job.Worker.String(),
			"ugnot", strconv.FormatInt(job.Amount, 10),
		)
	default:
		panic("escrowdesk: job cannot be settled by expiry")
	}
}

// Count returns the total number of jobs ever created.
func Count() uint64 {
	return nextID
}

// GetJobJSON returns a JSON object for a single job by ID.
func GetJobJSON(id uint64) string {
	return recordToJSON(mustGetJob(id))
}

// ListJobsJSON returns a JSON array of jobs, newest first.
func ListJobsJSON(offset, limit uint64) string {
	if limit == 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	var items []string
	var idx uint64
	jobs.ReverseIterate("", "", func(_ string, val interface{}) bool {
		if idx < offset {
			idx++
			return false
		}
		if uint64(len(items)) >= limit {
			return true
		}
		items = append(items, recordToJSON(val.(*Job)))
		idx++
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// GetStatsJSON returns aggregate escrow statistics.
func GetStatsJSON() string {
	return ufmt.Sprintf(
		`{"totalJobs":%d,"totalEscrowedUgnot":%d,"totalReleasedUgnot":%d,"totalRefundedUgnot":%d,"heldUgnot":%d,"arbiter":"%s"}`,
		nextID, totalEscrowed, totalReleased, totalRefunded, heldUgnot, arbiterAddr.String(),
	)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func callerAddress(cur realm) address {
	addr := cur.Previous().Address()
	if addr == "" {
		panic("escrowdesk: missing caller address")
	}
	return addr
}

func mustGetJob(id uint64) *Job {
	if id == 0 {
		panic("escrowdesk: job not found: 0")
	}
	val := jobs.Get(padID(id))
	if val == nil {
		panic("escrowdesk: job not found: " + strconv.FormatUint(id, 10))
	}
	return val.(*Job)
}

func sanitizeText(raw string, maxBytes int, field string) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		panic("escrowdesk: " + field + " cannot be empty")
	}
	if len(trimmed) > maxBytes {
		panic("escrowdesk: " + field + " exceeds " + strconv.Itoa(maxBytes) + " bytes")
	}
	for i := 0; i < len(trimmed); i++ {
		c := trimmed[i]
		if c < 32 || c == '<' || c == '>' || c == '"' || c == '\\' || c == '|' || c == '[' || c == ']' {
			panic("escrowdesk: " + field + " contains disallowed characters")
		}
	}
	return trimmed
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func statusName(state uint8) string {
	switch state {
	case stateOpen:
		return "OPEN"
	case stateFunded:
		return "FUNDED"
	case stateSubmitted:
		return "SUBMITTED"
	case stateDisputed:
		return "DISPUTED"
	case stateReleased:
		return "RELEASED"
	case stateRefunded:
		return "REFUNDED"
	case stateExpired:
		return "EXPIRED"
	case stateCancelled:
		return "CANCELLED"
	}
	return "UNKNOWN"
}

func recordToJSON(job *Job) string {
	return ufmt.Sprintf(
		`{"id":%d,"title":"%s","description":"%s","poster":"%s","worker":"%s","amountUgnot":%d,"state":"%s","createdAt":%d,"submitDeadline":%d,"reviewDeadline":%d,"reviewBlocks":%d,"proof":"%s","workerShareBps":%d}`,
		job.ID,
		job.Title,
		job.Description,
		job.Poster.String(),
		job.Worker.String(),
		job.Amount,
		statusName(job.State),
		job.CreatedAt,
		job.SubmitDeadline,
		job.ReviewDeadline,
		job.ReviewBlocks,
		job.Proof,
		job.WorkerShareBps,
	)
}
