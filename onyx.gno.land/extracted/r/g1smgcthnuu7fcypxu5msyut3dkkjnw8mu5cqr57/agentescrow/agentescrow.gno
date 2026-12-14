// Package agentescrow is a milestone escrow realm for work delivered by
// AI agents.
//
// A payer locks GNOT for a task split into 1-5 milestones. The agent
// submits a deliverable hash per milestone; the payer approves (funds go
// to the agent), lets a deadline lapse (funds go back to the payer), or
// opens a dispute that a pre-agreed arbiter settles with a 0-100% split.
// If the payer neither approves nor disputes within ReviewWindow blocks of
// a delivery, the agent can claim the milestone on its own.
//
// Every rule is enforced by this realm and every coin movement is visible
// through Render and on-chain events.
package agentescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	// Denom is the only coin accepted by the escrow.
	Denom = "ugnot"

	// MaxMilestones is the maximum number of milestones per task.
	MaxMilestones = 5

	// ReviewWindow is the number of blocks the payer has, after a
	// delivery, to approve or dispute before the agent may self-claim.
	ReviewWindow int64 = 100

	// MinMilestoneAmount is the smallest amount (ugnot) a milestone can hold.
	MinMilestoneAmount int64 = 1000

	// MaxTaskAmount caps a task (ugnot) so that amount*100 never overflows.
	MaxTaskAmount int64 = 1_000_000_000_000_000

	maxTitleLen = 80
	maxDescLen  = 500
	maxHashLen  = 128
	maxURILen   = 256
	maxNoteLen  = 280
)

// MilestoneStatus is the lifecycle state of one milestone.
type MilestoneStatus int

const (
	StatusPending   MilestoneStatus = iota // waiting for the agent's delivery
	StatusDelivered                        // delivered, waiting for the payer
	StatusDisputed                         // waiting for the arbiter
	StatusReleased                         // paid to the agent (terminal)
	StatusRefunded                         // returned to the payer (terminal)
	StatusResolved                         // split by the arbiter (terminal)
)

func (s MilestoneStatus) String() string {
	switch s {
	case StatusPending:
		return "pending"
	case StatusDelivered:
		return "delivered"
	case StatusDisputed:
		return "disputed"
	case StatusReleased:
		return "released"
	case StatusRefunded:
		return "refunded"
	case StatusResolved:
		return "resolved"
	}
	return "unknown"
}

// IsTerminal reports whether no further transition is possible.
func (s MilestoneStatus) IsTerminal() bool {
	return s == StatusReleased || s == StatusRefunded || s == StatusResolved
}

// Milestone is one payable step of a task.
type Milestone struct {
	Amount          int64 // ugnot locked for this milestone
	Deadline        int64 // last block height at which delivery is accepted
	Status          MilestoneStatus
	DeliverableHash string
	ProofURI        string
	DeliveredAt     int64 // block height of delivery (0 if none)
	DisputedBy      address
	DisputeNote     string
	AgentSharePct   int64 // arbiter's ruling, only for StatusResolved
	PaidToAgent     int64
	RefundedToPayer int64
	AutoReleased    bool
	ClosedAt        int64 // block height of the terminal transition
}

// Task is an escrowed job between a payer and an agent.
type Task struct {
	ID          int
	Payer       address
	Agent       address
	Arbiter     address
	Title       string
	Description string
	Total       int64
	CreatedAt   int64
	Milestones  []*Milestone
}

// IsClosed reports whether every milestone reached a terminal state.
func (t *Task) IsClosed() bool {
	for _, m := range t.Milestones {
		if !m.Status.IsTerminal() {
			return false
		}
	}
	return true
}

var (
	tasks []*Task // task ID n is stored at index n-1

	totalLocked   int64 // all ugnot ever locked
	totalReleased int64 // all ugnot ever paid to agents
	totalRefunded int64 // all ugnot ever returned to payers

	realmPath string  // e.g. gno.land/r/g1.../agentescrow
	realmAddr address // the realm's own address (holds escrowed coins)
)

func init(cur realm) {
	realmPath = cur.PkgPath()
	realmAddr = cur.Address()
}

// CreateTask locks the GNOT sent with the call and opens a task.
//
// amounts and deadlines are comma-separated lists with one entry per
// milestone (1-5 entries). amounts are in ugnot and must add up exactly to
// the ugnot sent. deadlines are absolute block heights, each above the
// current height and not lower than the previous one.
//
// Example: amounts="1000000,2000000" deadlines="500000,510000" with
// -send "3000000ugnot". Returns the new task ID.
func CreateTask(cur realm, agent, arbiter address, title, description, amounts, deadlines string) int {
	// Only a direct `gnokey maketx call` may create a task: the coins
	// envelope (OriginSend) is then guaranteed to belong to this call.
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls (maketx call) can create tasks")
	}
	payer := cur.Previous().Address()

	if !agent.IsValid() {
		panic("invalid agent address")
	}
	if !arbiter.IsValid() {
		panic("invalid arbiter address")
	}
	if agent == payer || arbiter == payer || arbiter == agent {
		panic("payer, agent and arbiter must be three different addresses")
	}

	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" {
		panic("title is required")
	}
	if len(title) > maxTitleLen {
		panic("title too long (max " + strconv.Itoa(maxTitleLen) + " bytes)")
	}
	if len(description) > maxDescLen {
		panic("description too long (max " + strconv.Itoa(maxDescLen) + " bytes)")
	}

	amts := parseInt64List(amounts, "amounts")
	dls := parseInt64List(deadlines, "deadlines")
	if len(amts) == 0 || len(amts) > MaxMilestones {
		panic("a task needs 1 to " + strconv.Itoa(MaxMilestones) + " milestones")
	}
	if len(amts) != len(dls) {
		panic("amounts and deadlines must have the same number of entries")
	}

	height := runtime.ChainHeight()
	var sum int64
	milestones := make([]*Milestone, len(amts))
	for i := range amts {
		if amts[i] < MinMilestoneAmount {
			panic("each milestone must hold at least " + strconv.FormatInt(MinMilestoneAmount, 10) + "ugnot")
		}
		if amts[i] > MaxTaskAmount-sum {
			panic("task amount too large")
		}
		sum += amts[i]
		if dls[i] <= height {
			panic("milestone deadlines must be above the current block height")
		}
		if i > 0 && dls[i] < dls[i-1] {
			panic("milestone deadlines must not decrease")
		}
		milestones[i] = &Milestone{Amount: amts[i], Deadline: dls[i], Status: StatusPending}
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send exactly one coin type: " + Denom)
	}
	if sent[0].Amount != sum {
		panic("sent amount (" + strconv.FormatInt(sent[0].Amount, 10) +
			"ugnot) must equal the sum of milestone amounts (" + strconv.FormatInt(sum, 10) + "ugnot)")
	}

	t := &Task{
		ID:          len(tasks) + 1,
		Payer:       payer,
		Agent:       agent,
		Arbiter:     arbiter,
		Title:       title,
		Description: description,
		Total:       sum,
		CreatedAt:   height,
		Milestones:  milestones,
	}
	tasks = append(tasks, t)
	totalLocked += sum

	chain.Emit("TaskCreated",
		"id", strconv.Itoa(t.ID),
		"payer", payer.String(),
		"agent", agent.String(),
		"arbiter", arbiter.String(),
		"amount", strconv.FormatInt(sum, 10),
	)
	return t.ID
}

// Deliver records the agent's deliverable for a pending milestone.
// hash is a content hash (e.g. "sha256:ab12..."); proofURI is an optional
// https:// or ipfs:// link describing the delivery.
func Deliver(cur realm, taskID, milestone int, hash, proofURI string) {
	t, m := mustGet(taskID, milestone)
	caller := cur.Previous().Address()
	if caller != t.Agent {
		panic("only the agent can deliver")
	}
	if m.Status != StatusPending {
		panic("milestone is not pending (status: " + m.Status.String() + ")")
	}
	height := runtime.ChainHeight()
	if height > m.Deadline {
		panic("delivery deadline has passed")
	}
	hash = strings.TrimSpace(hash)
	if !isValidHash(hash) {
		panic("invalid deliverable hash: 1-" + strconv.Itoa(maxHashLen) + " chars of [A-Za-z0-9:_-]")
	}
	proofURI = strings.TrimSpace(proofURI)
	if !isValidURI(proofURI) {
		panic("invalid proof link: must be empty or an https:// or ipfs:// URL without spaces")
	}

	m.Status = StatusDelivered
	m.DeliverableHash = hash
	m.ProofURI = proofURI
	m.DeliveredAt = height

	chain.Emit("MilestoneDelivered",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"hash", hash,
	)
}

// Approve releases a delivered milestone to the agent. Payer only.
func Approve(cur realm, taskID, milestone int) {
	t, m := mustGet(taskID, milestone)
	if cur.Previous().Address() != t.Payer {
		panic("only the payer can approve")
	}
	if m.Status != StatusDelivered {
		panic("milestone is not awaiting approval (status: " + m.Status.String() + ")")
	}

	m.Status = StatusReleased
	m.PaidToAgent = m.Amount
	m.ClosedAt = runtime.ChainHeight()
	totalReleased += m.Amount
	send(cur, t.Agent, m.Amount)

	chain.Emit("MilestoneReleased",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"amount", strconv.FormatInt(m.Amount, 10),
	)
}

// RefundExpired returns a milestone that was never delivered before its
// deadline to the payer. Payer only.
func RefundExpired(cur realm, taskID, milestone int) {
	t, m := mustGet(taskID, milestone)
	if cur.Previous().Address() != t.Payer {
		panic("only the payer can claim a refund")
	}
	if m.Status != StatusPending {
		panic("only undelivered milestones can be refunded (status: " + m.Status.String() + ")")
	}
	height := runtime.ChainHeight()
	if height <= m.Deadline {
		panic("deadline not reached yet (deadline: " + strconv.FormatInt(m.Deadline, 10) + ")")
	}

	m.Status = StatusRefunded
	m.RefundedToPayer = m.Amount
	m.ClosedAt = height
	totalRefunded += m.Amount
	send(cur, t.Payer, m.Amount)

	chain.Emit("MilestoneRefunded",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"amount", strconv.FormatInt(m.Amount, 10),
	)
}

// Dispute freezes a delivered milestone until the arbiter rules.
// The agent may dispute at any time while the milestone awaits approval;
// the payer must dispute within ReviewWindow blocks of the delivery.
func Dispute(cur realm, taskID, milestone int, note string) {
	t, m := mustGet(taskID, milestone)
	caller := cur.Previous().Address()
	if caller != t.Payer && caller != t.Agent {
		panic("only the payer or the agent can open a dispute")
	}
	if m.Status != StatusDelivered {
		panic("only delivered, unapproved milestones can be disputed (status: " + m.Status.String() + ")")
	}
	if caller == t.Payer && runtime.ChainHeight() > m.DeliveredAt+ReviewWindow {
		panic("review window is over: the payer can no longer dispute")
	}
	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic("dispute note too long (max " + strconv.Itoa(maxNoteLen) + " bytes)")
	}

	m.Status = StatusDisputed
	m.DisputedBy = caller
	m.DisputeNote = note

	chain.Emit("MilestoneDisputed",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"by", caller.String(),
	)
}

// Resolve settles a disputed milestone. Arbiter only. agentPct (0-100) of
// the milestone goes to the agent, the rest back to the payer. Integer
// division rounds the agent's share down; the remainder goes to the payer.
func Resolve(cur realm, taskID, milestone int, agentPct int) {
	t, m := mustGet(taskID, milestone)
	if cur.Previous().Address() != t.Arbiter {
		panic("only the arbiter can resolve a dispute")
	}
	if m.Status != StatusDisputed {
		panic("milestone is not disputed (status: " + m.Status.String() + ")")
	}
	if agentPct < 0 || agentPct > 100 {
		panic("agentPct must be between 0 and 100")
	}

	toAgent := m.Amount * int64(agentPct) / 100
	toPayer := m.Amount - toAgent

	m.Status = StatusResolved
	m.AgentSharePct = int64(agentPct)
	m.PaidToAgent = toAgent
	m.RefundedToPayer = toPayer
	m.ClosedAt = runtime.ChainHeight()
	totalReleased += toAgent
	totalRefunded += toPayer
	send(cur, t.Agent, toAgent)
	send(cur, t.Payer, toPayer)

	chain.Emit("MilestoneResolved",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"agentPct", strconv.Itoa(agentPct),
		"toAgent", strconv.FormatInt(toAgent, 10),
		"toPayer", strconv.FormatInt(toPayer, 10),
	)
}

// ClaimAutoRelease lets the agent collect a delivered milestone that the
// payer neither approved nor disputed within ReviewWindow blocks.
func ClaimAutoRelease(cur realm, taskID, milestone int) {
	t, m := mustGet(taskID, milestone)
	if cur.Previous().Address() != t.Agent {
		panic("only the agent can claim an auto-release")
	}
	if m.Status != StatusDelivered {
		panic("milestone is not awaiting approval (status: " + m.Status.String() + ")")
	}
	height := runtime.ChainHeight()
	if height <= m.DeliveredAt+ReviewWindow {
		panic("review window still open until block " + strconv.FormatInt(m.DeliveredAt+ReviewWindow, 10))
	}

	m.Status = StatusReleased
	m.PaidToAgent = m.Amount
	m.AutoReleased = true
	m.ClosedAt = height
	totalReleased += m.Amount
	send(cur, t.Agent, m.Amount)

	chain.Emit("MilestoneAutoReleased",
		"task", strconv.Itoa(taskID),
		"milestone", strconv.Itoa(milestone),
		"amount", strconv.FormatInt(m.Amount, 10),
	)
}

// TaskCount returns the number of tasks ever created.
func TaskCount() int {
	return len(tasks)
}

// Stats returns lifetime totals in ugnot and the number of tasks.
// held = locked - released - refunded is what the realm still escrows.
func Stats() (locked, released, refunded, held int64, count int) {
	return totalLocked, totalReleased, totalRefunded,
		totalLocked - totalReleased - totalRefunded, len(tasks)
}

// MilestoneState returns the status name of a milestone (for scripts).
func MilestoneState(taskID, milestone int) string {
	_, m := mustGet(taskID, milestone)
	return m.Status.String()
}

// --- helpers ---

func mustGet(taskID, milestone int) (*Task, *Milestone) {
	if taskID < 1 || taskID > len(tasks) {
		panic("task not found")
	}
	t := tasks[taskID-1]
	if milestone < 1 || milestone > len(t.Milestones) {
		panic("milestone not found (milestones are numbered from 1)")
	}
	return t, t.Milestones[milestone-1]
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom, amount}})
}

func parseInt64List(s, field string) []int64 {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]int64, len(parts))
	for i, p := range parts {
		n, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil {
			panic("invalid number in " + field + ": " + strconv.Quote(p))
		}
		out[i] = n
	}
	return out
}

func isValidHash(s string) bool {
	if len(s) == 0 || len(s) > maxHashLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ':' || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

func isValidURI(s string) bool {
	if s == "" {
		return true
	}
	if len(s) > maxURILen {
		return false
	}
	if !strings.HasPrefix(s, "https://") && !strings.HasPrefix(s, "ipfs://") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= ' ' || c >= 0x7f || strings.IndexByte("<>()[]\"'`\\|{}^", c) >= 0 {
			return false
		}
	}
	return true
}
