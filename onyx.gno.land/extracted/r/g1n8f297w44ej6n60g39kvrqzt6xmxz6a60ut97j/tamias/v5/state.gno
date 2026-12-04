// Package tamias holds GNOT for jobs and pays it out for AI agents, only
// within the rules each job's owner set. Every decision, paid or refused,
// is stored on-chain with its reason.
//
// Money enters only through Fund (credited to the caller's own job) and
// leaves only through Pay or Approve (to an allowed payee) or Close (the
// unspent deposit back to the owner). Coins sent to the realm any other way
// are never credited to any job.
package tamias

import (
	"strconv"
	"strings"

	"gno.land/p/g1n8f297w44ej6n60g39kvrqzt6xmxz6a60ut97j/tamias/policy/v2"
	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

// Job status.
const (
	Active = "active"
	Paused = "paused"
	Closed = "closed"
)

// Payment states.
const (
	Denied   = "DENIED"
	Paid     = "PAID"
	Pending  = "PENDING_APPROVAL"
	Rejected = "REJECTED"
	Expired  = "EXPIRED"
)

// Reasons used outside the policy package.
const (
	StalePolicy        = "STALE_POLICY"
	RejectedByApprover = "REJECTED_BY_APPROVER"
	ApprovalExpired    = "APPROVAL_EXPIRED"
	JobClosedReason    = "JOB_CLOSED"
	TooManyPending     = "TOO_MANY_PENDING"
	HistoryFull        = "HISTORY_FULL"
)

// History limits. Each job keeps full records for its latest keepFull
// decisions (plus every held payment); older ones shrink to an opReceipt.
// A job stores at most maxDecisions decisions in all, which bounds its trees
// and so the gas of every Pay. Unexported with no setter; tests lower them.
var (
	keepFull     = 100
	maxDecisions = 10_000
	// Stored refusals allowed per agent tree (an owner-added agent and its
	// helpers), counted on the root; beyond it refusals are events only, so
	// one agent cannot fill the job's history and lock the others out.
	maxRefusals = 100
)

const (
	maxText             = 64
	maxMemo             = 140
	maxApprovers        = 10
	maxPending          = 64 // bounds the work Close does, so a refund can never run out of gas
	defaultApprovalSecs = 24 * 60 * 60
	minApprovalSecs     = 60
	maxApprovalSecs     = 30 * 24 * 60 * 60
)

type Job struct {
	ID        uint64
	Owner     address
	Title     string
	Status    string
	Created   int64
	ExpiresAt int64 // 0: never

	Params        policy.Params
	ApprovalSecs  int64
	PolicyVersion uint64 // bumped when limits change; voids older pending approvals

	Deposited int64
	Spent     int64
	Reserved  int64 // held by pending approvals
	Refunded  int64

	// The rate window's recent spends, as two parallel lists (time, amount)
	// rather than a []policy.Spend: every struct in a slice is its own stored
	// object, so a list of structs costs a store read and write per entry on
	// every Pay, while a list of int64 is one object. Use recent/setRecent.
	RecentAt     []int64
	RecentAmount []int64
	// Seq when the window was last cleared: holds at or below it have no
	// entry. A sequence, not a time, since several txs share one second.
	WindowResetSeq uint64
	Approvers      []address // besides the owner

	Agents     avl.Tree // address -> *Agent
	Payees     avl.Tree // address -> *Payee
	Categories avl.Tree // name -> *Category
	Payments   avl.Tree // padded seq -> *Payment
	Ops        avl.Tree // agent/op -> seq
	Pending    avl.Tree // padded seq -> true

	Seq       uint64
	Refusals  int
	Compacted int // decisions whose full record was shrunk to an opReceipt
}

// opReceipt is what is kept of a compacted decision: enough to answer a
// replay of its op and a seller's receipt check, so an op still pays at most
// once. It is stored as a value in Ops, in place of the record's seq.
type opReceipt struct {
	State  string
	Reason string
	Payee  address
	Amount int64
}

type Agent struct {
	Addr        address
	Parent      address // empty for agents the owner added
	Depth       int     // 1 for agents the owner added
	Lim         policy.Limit
	Spent       int64
	CanDelegate bool
	Revoked     bool
	Label       string
	Children    []address
	Refused     int // on a root agent: stored refusals of its whole tree
}

type Payee struct {
	Addr     address
	Category string
	Label    string
	Removed  bool
}

type Category struct {
	Name string
	Lim  policy.Limit // Max 0: no budget, usage still tracked
}

type Payment struct {
	Seq           uint64
	Op            string
	Agent         address
	Payee         address
	Amount        int64
	Category      string
	Memo          string
	State         string
	Reason        string
	Max           int64 // for a limit refusal: the limit that failed
	Left          int64 // and what was left under it
	At            int64
	Height        int64
	PolicyVersion uint64
	ExpiresAt     int64 // pending only: approve before this time
	DecidedBy     address
	DecidedAt     int64
}

var (
	jobs    avl.Tree // padded id -> *Job
	byOwner avl.Tree // owner + "/" + padded id -> *Job, for the owner/<address> page
	nextID  uint64
)

func pad(n uint64) string {
	s := strconv.FormatUint(n, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func getJob(id uint64) *Job {
	v := jobs.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*Job)
}

func mustJob(id uint64) *Job {
	j := getJob(id)
	if j == nil {
		panic("unknown job " + strconv.FormatUint(id, 10))
	}
	return j
}

func (j *Job) agent(a address) *Agent {
	v := j.Agents.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Agent)
}

func (j *Job) payee(a address) *Payee {
	v := j.Payees.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Payee)
}

func (j *Job) category(name string) *Category {
	if name == "" {
		return nil
	}
	v := j.Categories.Get(name)
	if v == nil {
		return nil
	}
	return v.(*Category)
}

// payment returns the full record of the agent's op, or nil if there is none
// or it was compacted. Held payments are never compacted.
func (j *Job) payment(agent address, op string) *Payment {
	seq, ok := j.Ops.Get(opKey(agent, op)).(uint64)
	if !ok {
		return nil
	}
	return j.Payments.Get(pad(seq)).(*Payment)
}

// receipt returns what is known of the agent's op, full or compacted.
func (j *Job) receipt(agent address, op string) (state, reason string, payee address, amount int64, ok bool) {
	switch v := j.Ops.Get(opKey(agent, op)).(type) {
	case uint64:
		p := j.Payments.Get(pad(v)).(*Payment)
		return p.State, p.Reason, p.Payee, p.Amount, true
	case opReceipt:
		return v.State, v.Reason, v.Payee, v.Amount, true
	}
	return "", "", "", 0, false
}

func opKey(agent address, op string) string { return agent.String() + "/" + op }

// revoked reports whether the agent or any of its ancestors is revoked.
func (j *Job) revoked(a *Agent) bool {
	for a != nil {
		if a.Revoked {
			return true
		}
		if a.Parent == "" {
			return false
		}
		a = j.agent(a.Parent)
	}
	return false
}

// root returns the owner-added agent at the top of a's tree.
func (j *Job) root(a *Agent) *Agent {
	for a.Parent != "" {
		a = j.agent(a.Parent)
	}
	return a
}

// isAncestor reports whether anc is above a in the delegation tree.
func (j *Job) isAncestor(anc address, a *Agent) bool {
	for a != nil && a.Parent != "" {
		if a.Parent == anc {
			return true
		}
		a = j.agent(a.Parent)
	}
	return false
}

func (j *Job) isApprover(a address) bool {
	if a == j.Owner {
		return true
	}
	for _, x := range j.Approvers {
		if x == a {
			return true
		}
	}
	return false
}

func (j *Job) record(p *Payment) {
	j.Seq++
	p.Seq = j.Seq
	j.Payments.Set(pad(p.Seq), p)
	j.Ops.Set(opKey(p.Agent, p.Op), p.Seq)
	j.compact()
}

// compact shrinks the oldest decided record to an opReceipt once the job
// keeps more than keepFull full records. It runs once per new record, so
// the full records stay at keepFull (plus held ones). Held payments are
// skipped: Approve, Reject, Expire and Close need their full record. At most
// maxPending are held, so the scan is bounded.
func (j *Job) compact() {
	if j.Payments.Size() <= keepFull {
		return
	}
	var key string
	var old *Payment
	j.Payments.Iterate("", "", func(k string, v any) bool {
		if x := v.(*Payment); x.State != Pending {
			key, old = k, x
			return true
		}
		return false
	})
	if old == nil {
		return
	}
	j.Payments.Remove(key)
	j.Ops.Set(opKey(old.Agent, old.Op), opReceipt{
		State: old.State, Reason: old.Reason, Payee: old.Payee, Amount: old.Amount,
	})
	j.Compacted++
}

// recent returns the window's spends as policy.Spend values, built in
// memory only.
func (j *Job) recent() []policy.Spend {
	out := make([]policy.Spend, len(j.RecentAt))
	for i := range j.RecentAt {
		out[i] = policy.Spend{At: j.RecentAt[i], Amount: j.RecentAmount[i]}
	}
	return out
}

// setRecent stores the window's spends.
func (j *Job) setRecent(r []policy.Spend) {
	if len(r) == 0 {
		j.RecentAt, j.RecentAmount = nil, nil
		return
	}
	at, amt := make([]int64, len(r)), make([]int64, len(r))
	for i, s := range r {
		at[i], amt[i] = s.At, s.Amount
	}
	j.RecentAt, j.RecentAmount = at, amt
}

// owed is what the realm must still hold for this job.
func (j *Job) owed() int64 { return j.Deposited - j.Spent - j.Refunded }
