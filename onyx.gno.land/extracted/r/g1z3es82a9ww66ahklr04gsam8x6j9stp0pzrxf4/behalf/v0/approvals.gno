package behalf

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v0"
	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/policy/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v0"
)

// PreApproval is a human decision on one payment that exceeded approve_above,
// stored under payKey(root, PaymentID). Approved, it lets exactly one Authorize
// with the same paymentID, grant, payee and amount skip approve_above before
// Deadline. It is also the whole state of its A2A task (see approvalTask).
type PreApproval struct {
	PaymentID string
	GrantID   uint64 // leaf grant
	Payee     string
	Amount    int64
	Deadline  int64
	At        int64  // request time
	Closed    int64  // time it left pending; 0 while pending
	Seq       uint64 // request number; a re-request of one payKey gets a new task id
	State     string // pending | approved | used | lapsed | rejected | expired | cancelled
}

const (
	prePending   = "pending"
	preApproved  = "approved"
	preUsed      = "used"
	preLapsed    = "lapsed" // approved, deadline passed unused; its task stays completed
	preRejected  = "rejected"
	preExpired   = "expired"
	preCancelled = "cancelled"

	skillApproval = "approval"
	// maxPending caps pending approvals per leaf grant, and so the length of
	// Grant.PendingKeys.
	maxPending = 16
)

var (
	pre avl.Tree // payKey -> *PreApproval
	// pendingCount counts pending pre-approvals realm-wide; like
	// Grant.PendingKeys it includes requests past their deadline until something
	// expires them.
	pendingCount int
	approvalSeq  uint64 // approval requests ever made
)

// live reports a pre-approval that still governs its paymentID.
func (p *PreApproval) live() bool { return p.State == prePending || p.State == preApproved }

func getPre(pk string) *PreApproval {
	v := pre.Get(pk)
	if v == nil {
		return nil
	}
	return v.(*PreApproval)
}

// taskID is "<root>.<paymentID>.<seq>". The root has no '.' and the seq is
// always last, so parseTask recovers the payKey although paymentIDs may
// contain '.'. Every byte is in validToken's charset, which URL query
// escaping leaves unchanged.
func taskID(root uint64, p *PreApproval) string {
	return strconv.FormatUint(root, 10) + "." + p.PaymentID + "." + strconv.FormatUint(p.Seq, 10)
}

func parseTask(id string) (pk string, seq uint64, ok bool) {
	i := strings.IndexByte(id, '.')
	j := strings.LastIndexByte(id, '.')
	if i <= 0 || j <= i+1 {
		return "", 0, false
	}
	root, err := strconv.ParseUint(id[:i], 10, 64)
	if err != nil || strconv.FormatUint(root, 10) != id[:i] {
		return "", 0, false
	}
	seq, err = strconv.ParseUint(id[j+1:], 10, 64)
	if err != nil || strconv.FormatUint(seq, 10) != id[j+1:] {
		return "", 0, false
	}
	return payKey(root, id[i+1:j]), seq, true
}

// preByTask returns the request a task id names. A re-request of the same
// payKey has a new seq, so an older task id never resolves to it.
func preByTask(id string) *PreApproval {
	pk, seq, ok := parseTask(id)
	if !ok {
		return nil
	}
	p := getPre(pk)
	if p == nil || p.Seq != seq {
		return nil
	}
	return p
}

// approvalTask renders p as the A2A task it stands for. A pending request
// past its deadline reads exactly as expirePre will leave it; the record
// stays pending (and counted) until a tx expires it.
func approvalTask(id string, p *PreApproval) *a2a.Task {
	t := &a2a.Task{
		ID: id, ContextID: strconv.FormatUint(p.GrantID, 10), Client: mustGrant(p.GrantID).Agent.String(), Provider: agents.BehalfPath,
		Skill: skillApproval, State: a2a.StateInputRequired, Message: "awaiting approval",
		PaymentID: p.PaymentID, Deadline: p.Deadline,
		History: []a2a.Event{
			{State: a2a.StateSubmitted, At: p.At},
			{State: a2a.StateInputRequired, At: p.At, Note: "awaiting approval"},
		},
	}
	state, closed := p.State, p.Closed
	if state == prePending && time.Now().Unix() >= p.Deadline {
		state, closed = preExpired, p.Deadline
	}
	switch state {
	case preApproved, preUsed, preLapsed:
		t.State, t.Message = a2a.StateCompleted, "approved"
	case preRejected:
		t.State, t.Message = a2a.StateRejected, "rejected"
	case preExpired:
		t.State, t.Message = a2a.StateCanceled, "expired"
	case preCancelled:
		t.State, t.Message = a2a.StateCanceled, "cancelled by agent"
	default:
		return t
	}
	t.History = append(t.History, a2a.Event{State: t.State, At: closed, Note: t.Message})
	return t
}

func approvalsURL(gid uint64) string {
	return "/r/" + strings.TrimPrefix(agents.BehalfPath, "gno.land/r/") + ":grant/" + strconv.FormatUint(gid, 10) + "/approvals"
}

func requestApproval(leaf, root *Grant, payee string, amount int64, paymentID string, deadline, now int64) string {
	if len(leaf.PendingKeys) >= maxPending {
		var stale []*PreApproval
		var live []string
		for _, k := range leaf.PendingKeys {
			p := getPre(k)
			if p == nil {
				pendingCount--
				continue
			}
			live = append(live, k)
			if now >= p.Deadline {
				stale = append(stale, p)
			}
		}
		leaf.PendingKeys = live
		for _, p := range stale {
			expirePre(p)
		}
	}
	if len(leaf.PendingKeys) >= maxPending {
		appendLog(leaf.ID, "denied", reasonBadState, payee, amount, paymentID)
		return reasonBadState
	}
	approvalSeq++
	p := &PreApproval{
		PaymentID: paymentID, GrantID: leaf.ID, Payee: payee, Amount: amount,
		Deadline: deadline, At: now, Seq: approvalSeq, State: prePending,
	}
	pk := payKey(root.ID, paymentID)
	pre.Set(pk, p)
	leaf.PendingKeys = append(leaf.PendingKeys, pk)
	pendingCount++
	id := taskID(root.ID, p)
	chain.Emit("ApprovalRequested",
		"task", id,
		"grant", strconv.FormatUint(leaf.ID, 10),
		"amount", strconv.FormatInt(amount, 10),
		"payee", payee,
		"paymentId", paymentID,
		"owner", root.Owner.String(),
		"approver", root.Approver.String(),
		"url", approvalsURL(leaf.ID),
	)
	appendLog(leaf.ID, "approval_requested", "", payee, amount, paymentID)
	return policy.ReasonNeedsApproval + ":" + id
}

// closePre moves a live pre-approval to a final state; leaving pending also
// fixes the task's final time and the pending counters.
func closePre(p *PreApproval, state string, now int64) {
	if p.State == prePending {
		p.Closed = now
		leaf := mustGrant(p.GrantID)
		pk := payKey(leaf.Root, p.PaymentID)
		for i, k := range leaf.PendingKeys {
			if k == pk {
				leaf.PendingKeys = append(leaf.PendingKeys[:i], leaf.PendingKeys[i+1:]...)
				break
			}
		}
		pendingCount--
	}
	p.State = state
}

// expirePre ends a live pre-approval at its deadline: a pending one's task is
// cancelled, closed at the deadline as approvalTask already reads it; an
// approved one's stays completed.
func expirePre(p *PreApproval) {
	state := preExpired
	if p.State == preApproved {
		state = preLapsed
	}
	closePre(p, state, p.Deadline)
	leaf := mustGrant(p.GrantID)
	chain.Emit("ApprovalExpired", "task", taskID(leaf.Root, p), "grant", strconv.FormatUint(p.GrantID, 10), "paymentId", p.PaymentID)
	appendLog(p.GrantID, "cancelled", policy.ReasonExpired, p.Payee, p.Amount, p.PaymentID)
}

// gcApprovals deletes up to gcBatch of root's approval records whose deadline
// is more than settleGrace past, examining at most apprScan from
// root.ApprCursor. A pending one is expired first. Rejected records are
// paymentID tombstones and used ones go with their hold in gcSettled, so
// neither is deleted here.
func gcApprovals(root *Grant, now int64) {
	dead, cursor := gcPass(&pre, root.ID, root.ApprCursor, apprScan, func(v any) bool {
		p := v.(*PreApproval)
		return now >= p.Deadline+settleGrace && p.State != preRejected && p.State != preUsed
	})
	if root.ApprCursor != cursor {
		root.ApprCursor = cursor
	}
	for _, k := range dead {
		if p := getPre(k); p != nil && p.State == prePending {
			expirePre(p)
		}
		pre.Remove(k)
	}
}

// isGrantAgent reports whether addr is the agent of g or of any ancestor; no
// agent may approve spending in its own delegation chain.
func isGrantAgent(g *Grant, addr address) bool {
	if g.Agent == addr {
		return true
	}
	for _, a := range ancestors(g) {
		if a.Agent == addr {
			return true
		}
	}
	return false
}

// decide checks that the caller may approve or reject taskID now.
func decide(cur realm, taskID string) (*PreApproval, *Grant, string) {
	p := preByTask(taskID)
	if p == nil {
		return nil, nil, reasonNotFound
	}
	leaf := mustGrant(p.GrantID)
	root := mustGrant(leaf.Root)
	if !isMasterUser(cur, root.Approver) || isGrantAgent(leaf, cur.Previous().Address()) {
		return nil, nil, reasonUnauth
	}
	if p.State != prePending {
		return nil, nil, reasonBadState
	}
	if time.Now().Unix() >= p.Deadline {
		expirePre(p)
		return nil, nil, policy.ReasonExpired
	}
	return p, leaf, policy.ReasonOK
}

// Approve lets the root grant's approver allow one pending payment above
// approve_above; the agent then retries Authorize with the same paymentID.
func Approve(cur realm, taskID string) string {
	p, leaf, r := decide(cur, taskID)
	if r != policy.ReasonOK {
		return r
	}
	closePre(p, preApproved, time.Now().Unix())
	chain.Emit("ApprovalGranted", "task", taskID, "grant", strconv.FormatUint(p.GrantID, 10), "paymentId", p.PaymentID)
	agents.Record(cross(cur), leaf.Agent.String(), "approved", p.Payee, p.Amount)
	appendLog(p.GrantID, "approved", "", p.Payee, p.Amount, p.PaymentID)
	return policy.ReasonOK
}

// Reject refuses a pending payment; its paymentID can never be used again: the
// rejected PreApproval is kept as its tombstone.
func Reject(cur realm, taskID string) string {
	p, leaf, r := decide(cur, taskID)
	if r != policy.ReasonOK {
		return r
	}
	closePre(p, preRejected, time.Now().Unix())
	chain.Emit("ApprovalRejected", "task", taskID, "grant", strconv.FormatUint(p.GrantID, 10), "paymentId", p.PaymentID)
	agents.Record(cross(cur), leaf.Agent.String(), "rejected", p.Payee, p.Amount)
	appendLog(p.GrantID, "rejected", "", p.Payee, p.Amount, p.PaymentID)
	return policy.ReasonOK
}

// CancelTask lets the grant's agent withdraw its own pending approval request.
func CancelTask(cur realm, taskID string) string {
	p := preByTask(taskID)
	if p == nil {
		return reasonNotFound
	}
	if !agentMatches(cur, mustGrant(p.GrantID)) {
		return reasonUnauth
	}
	if p.State != prePending {
		return reasonBadState
	}
	now := time.Now().Unix()
	if now >= p.Deadline {
		expirePre(p)
		return policy.ReasonExpired
	}
	closePre(p, preCancelled, now)
	chain.Emit("ApprovalCancelled", "task", taskID, "grant", strconv.FormatUint(p.GrantID, 10), "paymentId", p.PaymentID)
	appendLog(p.GrantID, "cancelled", "", p.Payee, p.Amount, p.PaymentID)
	return policy.ReasonOK
}

// GetTaskStatus returns an approval task as A2A JSON, or {} if unknown. The
// context id is the leaf grant id; metadata.gno also carries payee and amount.
func GetTaskStatus(taskID string) string {
	p := preByTask(taskID)
	if p == nil {
		return "{}"
	}
	return approvalTask(taskID, p).PaymentJSON(p.Payee, p.Amount)
}

// AgentCard describes the approvals agent as an A2A agent card.
func AgentCard() string {
	return a2a.Card{
		Name:        "Behalf approvals",
		Description: "Human approval of agent payments above a grant's approve_above threshold.",
		URL:         "https://" + agents.BehalfPath,
		Version:     "0.1.0",
		Skills: []a2a.Skill{{
			ID:          skillApproval,
			Name:        "Payment approval",
			Description: "Asks the grant's approver to approve or reject one payment.",
			Tags:        []string{"payments", "approval"},
		}},
	}.JSON()
}
