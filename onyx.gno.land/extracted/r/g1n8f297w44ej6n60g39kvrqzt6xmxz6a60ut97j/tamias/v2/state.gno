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

	Recent      []policy.Spend // live entries of the rate window
	WindowReset int64          // when Recent was last cleared; older holds have no entry
	Approvers   []address      // besides the owner

	Agents     avl.Tree // address -> *Agent
	Payees     avl.Tree // address -> *Payee
	Categories avl.Tree // name -> *Category
	Payments   avl.Tree // padded seq -> *Payment
	Ops        avl.Tree // agent/op -> seq
	Pending    avl.Tree // padded seq -> true

	Seq      uint64
	Refusals int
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
	jobs   avl.Tree // padded id -> *Job
	nextID uint64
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

func (j *Job) payment(agent address, op string) *Payment {
	v := j.Ops.Get(opKey(agent, op))
	if v == nil {
		return nil
	}
	return j.Payments.Get(pad(v.(uint64))).(*Payment)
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
}

// owed is what the realm must still hold for this job.
func (j *Job) owed() int64 { return j.Deposited - j.Spent - j.Refunded }
