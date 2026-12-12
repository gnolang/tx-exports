// Package dropproof is a two-party milestone escrow with verifiable delivery.
//
// A client opens a project for one freelancer and splits it into milestones,
// each with a GNOT amount. Once the freelancer accepts the terms, the client
// funds a milestone by sending exactly its amount with the call; the coins
// stay in this realm. The freelancer submits a deliverable by recording the
// SHA-256 hash of the file (computed in the browser; the file itself never
// touches the chain). The client approves and the realm pays the freelancer
// in the same transaction.
//
// Safety valves, all on chain and all explicit:
//   - the client can ask for changes (up to 3 times per milestone);
//   - if the client does not answer within the review window, the freelancer
//     can claim the payment;
//   - if the freelancer does not deliver before the milestone deadline, the
//     client can take the funds back;
//   - the freelancer can refund the client at any time before payment;
//   - either side can open a dispute, which freezes every timeout. Disputed
//     funds move only by a split both sides accept, or by the arbiter both
//     sides agreed to when the project was accepted. Otherwise they stay
//     locked: the realm never decides who did good work.
//
// A matching hash proves the delivered file is the one that was submitted.
// It says nothing about the quality of the work.
package dropproof

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Project statuses.
const (
	StatusProposed  = "proposed"  // waiting for the freelancer to accept
	StatusActive    = "active"    // terms frozen, milestones can be funded
	StatusCompleted = "completed" // every milestone reached a final state
	StatusCancelled = "cancelled" // closed before acceptance; no money moved
)

// Milestone states. Released, Refunded and Settled are final.
const (
	StatePending   = "pending"   // not funded yet
	StateFunded    = "funded"    // money locked, waiting for a deliverable
	StateSubmitted = "submitted" // deliverable recorded, client reviewing
	StateDisputed  = "disputed"  // frozen until a split or the arbiter
	StateReleased  = "released"  // paid to the freelancer
	StateRefunded  = "refunded"  // paid back to the client
	StateSettled   = "settled"   // split between both sides
)

// Project is one engagement between a client and a freelancer.
type Project struct {
	ID           int
	Title        string
	Description  string
	Client       address
	Freelancer   address
	Arbiter      address // empty when none was named
	ReviewWindow time.Duration
	Status       string
	CreatedAt    time.Time
	AcceptedAt   time.Time
	Milestones   []*Milestone
	Events       []*Event
	eventSeq     int
}

// Milestone is one paid step of a project.
type Milestone struct {
	Index        int
	Title        string
	Amount       int64         // ugnot
	Deadline     time.Duration // time to deliver, counted from funding
	State        string
	FundedAt     time.Time
	DueAt        time.Time // FundedAt + Deadline, renewed when changes are asked
	ReviewEndsAt time.Time // set on submission
	Revisions    int       // times the client asked for changes
	Submissions  []*Submission
	Dispute      *Dispute
	ToFreelancer int64 // ugnot paid to the freelancer
	ToClient     int64 // ugnot paid back to the client
	ClosedAt     time.Time
}

// Submission is the on-chain record of one delivered file.
type Submission struct {
	FileName    string
	SHA256      string // 64 lowercase hex characters
	Size        int64  // bytes
	Reference   string // where the file can be fetched (link or storage key)
	Note        string
	SubmittedAt time.Time
	Height      int64
}

// Dispute records who froze a milestone, why, and any split on the table.
type Dispute struct {
	OpenedBy    address
	Reason      string
	OpenedAt    time.Time
	PrevState   string // state to return to if the dispute is withdrawn
	OfferBy     address
	OfferToFree int64 // proposed ugnot to the freelancer; the rest to the client
	HasOffer    bool
}

// Event is one line of a project's history.
type Event struct {
	Seq       int
	Kind      string
	Actor     address
	Milestone int // -1 for project-level events
	Amount    int64
	Detail    string
	Time      time.Time
	Height    int64
}

var (
	projects  = avl.NewTree() // padded project ID -> *Project
	byAddress = avl.NewTree() // address -> []int project IDs (client, freelancer or arbiter)
	nextID    = 1
	totalHeld int64 // ugnot currently held in escrow by this realm
	totalPaid int64 // ugnot paid out over the realm's lifetime
)

// ---------------------------------------------------------------------------
// Project lifecycle

// CreateProject opens a project with the caller as client and returns its ID.
//
// milestones lists up to 10 milestones as "title:amount:deadline" separated
// by ";", where amount is in ugnot (1 GNOT = 1000000 ugnot) and deadline is
// the time the freelancer has to deliver once the milestone is funded, such
// as "7d", "36h" or "30m". Example:
//
//	Wireframes:5000000:7d;Final design:15000000:14d
//
// reviewWindow is how long the client has to answer a submission before the
// freelancer can claim payment ("3d", "48h"). arbiter is an optional g1
// address both sides trust to settle disputes; pass "" for none.
func CreateProject(cur realm, title, description string, freelancer address, milestones, reviewWindow, arbiter string) int {
	client := cur.Previous().Address()
	title = strings.TrimSpace(title)
	mustText(title, 1, maxTitleLen, ErrBadTitle)
	mustText(description, 0, maxDescLen, ErrBadDescription)
	if !freelancer.IsValid() {
		panic(ErrBadFreelancer)
	}
	if freelancer == client {
		panic(ErrSameParty)
	}
	var arb address
	arbiter = strings.TrimSpace(arbiter)
	if arbiter != "" {
		arb = address(arbiter)
		if !arb.IsValid() {
			panic(ErrBadArbiter)
		}
		if arb == client || arb == freelancer {
			panic(ErrSameParty)
		}
	}
	review, err := parseDuration(reviewWindow, minReview, maxReview)
	if err != nil {
		panic(ErrBadReviewWindow)
	}
	ms := parseMilestones(milestones)

	p := &Project{
		ID:           nextID,
		Title:        title,
		Description:  description,
		Client:       client,
		Freelancer:   freelancer,
		Arbiter:      arb,
		ReviewWindow: review,
		Status:       StatusProposed,
		CreatedAt:    time.Now(),
		Milestones:   ms,
	}
	nextID++
	projects.Set(projectKey(p.ID), p)
	index(client, p.ID)
	index(freelancer, p.ID)
	if arb != "" {
		index(arb, p.ID)
	}
	var total int64
	for _, m := range ms {
		total += m.Amount
	}
	p.log("created", client, -1, total, strconv.Itoa(len(ms))+" milestones")
	chain.Emit("ProjectCreated",
		"id", strconv.Itoa(p.ID),
		"client", client.String(),
		"freelancer", freelancer.String(),
		"total", strconv.FormatInt(total, 10))
	return p.ID
}

// AcceptProject is called by the freelancer to agree to the terms. From now
// on the freelancer, the milestones and the arbiter cannot change, and the
// client can fund milestones.
func AcceptProject(cur realm, projectID int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Freelancer {
		panic(ErrNotFreelancer)
	}
	if p.Status != StatusProposed {
		panic(ErrNotProposed)
	}
	p.Status = StatusActive
	p.AcceptedAt = time.Now()
	p.log("accepted", caller, -1, 0, "")
	chain.Emit("ProjectAccepted", "id", strconv.Itoa(p.ID))
}

// CancelProject closes a project that the freelancer has not accepted yet.
// The client can withdraw the offer, and the freelancer can decline it.
// No money exists at this point, so nothing is paid.
func CancelProject(cur realm, projectID int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client && caller != p.Freelancer {
		panic(ErrNotParty)
	}
	if p.Status != StatusProposed {
		panic(ErrNotProposed)
	}
	p.Status = StatusCancelled
	kind := "withdrawn"
	if caller == p.Freelancer {
		kind = "declined"
	}
	p.log(kind, caller, -1, 0, "")
	chain.Emit("ProjectCancelled", "id", strconv.Itoa(p.ID), "by", caller.String())
}

// ---------------------------------------------------------------------------
// Money in

// FundMilestone locks a milestone's payment in escrow. The client must send
// exactly the milestone amount in ugnot with this call, directly from a user
// transaction.
func FundMilestone(cur realm, projectID, milestone int) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUserCall)
	}
	caller := prev.Address()
	p := mustProject(projectID)
	if caller != p.Client {
		panic(ErrNotClient)
	}
	if p.Status != StatusActive {
		panic(ErrNotActive)
	}
	m := p.milestone(milestone)
	if m.State != StatePending {
		panic(ErrWrongState)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != m.Amount {
		panic(ErrWrongAmount)
	}
	now := time.Now()
	m.State = StateFunded
	m.FundedAt = now
	m.DueAt = now.Add(m.Deadline)
	totalHeld += m.Amount
	p.log("funded", caller, m.Index, m.Amount, "")
	chain.Emit("MilestoneFunded",
		"id", strconv.Itoa(p.ID),
		"milestone", strconv.Itoa(m.Index),
		"amount", strconv.FormatInt(m.Amount, 10))
}

// ---------------------------------------------------------------------------
// Delivery and review

// SubmitDeliverable records a delivered file for a funded milestone. sha256
// is the hex SHA-256 of the file, size its length in bytes, reference where
// the client can fetch it (a link or a storage key) and note an optional
// message. The client's review window starts now.
func SubmitDeliverable(cur realm, projectID, milestone int, fileName, sha256 string, size int64, reference, note string) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Freelancer {
		panic(ErrNotFreelancer)
	}
	m := p.milestone(milestone)
	if m.State != StateFunded {
		panic(ErrWrongState)
	}
	fileName = strings.TrimSpace(fileName)
	mustText(fileName, 1, maxFileNameLen, ErrBadFileName)
	hash, ok := normalizeHash(sha256)
	if !ok {
		panic(ErrBadHash)
	}
	if size < 0 || size > maxFileSize {
		panic(ErrBadSize)
	}
	mustText(reference, 0, maxRefLen, ErrBadReference)
	mustText(note, 0, maxNoteLen, ErrBadNote)
	if len(m.Submissions) >= maxSubmissions {
		panic(ErrTooManySubmissions)
	}
	now := time.Now()
	m.Submissions = append(m.Submissions, &Submission{
		FileName:    fileName,
		SHA256:      hash,
		Size:        size,
		Reference:   strings.TrimSpace(reference),
		Note:        note,
		SubmittedAt: now,
		Height:      runtime.ChainHeight(),
	})
	m.State = StateSubmitted
	m.ReviewEndsAt = now.Add(p.ReviewWindow)
	p.log("submitted", caller, m.Index, 0, fileName+" sha256:"+hash)
	chain.Emit("DeliverableSubmitted",
		"id", strconv.Itoa(p.ID),
		"milestone", strconv.Itoa(m.Index),
		"sha256", hash)
}

// RequestChanges sends a submitted milestone back to the freelancer, with a
// reason. The freelancer gets a fresh deadline. At most 3 times per milestone.
func RequestChanges(cur realm, projectID, milestone int, reason string) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client {
		panic(ErrNotClient)
	}
	m := p.milestone(milestone)
	if m.State != StateSubmitted {
		panic(ErrWrongState)
	}
	reason = strings.TrimSpace(reason)
	mustText(reason, 1, maxReasonLen, ErrBadReason)
	if m.Revisions >= maxRevisions {
		panic(ErrTooManyRevisions)
	}
	m.Revisions++
	m.State = StateFunded
	m.DueAt = time.Now().Add(m.Deadline)
	m.ReviewEndsAt = time.Time{}
	p.log("changes_requested", caller, m.Index, 0, reason)
	chain.Emit("ChangesRequested", "id", strconv.Itoa(p.ID), "milestone", strconv.Itoa(m.Index))
}

// ---------------------------------------------------------------------------
// Money out

// Approve accepts a submitted milestone and pays the freelancer.
func Approve(cur realm, projectID, milestone int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client {
		panic(ErrNotClient)
	}
	m := p.milestone(milestone)
	if m.State != StateSubmitted {
		panic(ErrWrongState)
	}
	p.close(cur, m, StateReleased, m.Amount, "approved", caller)
}

// ClaimAfterReview pays the freelancer when the client has not approved,
// asked for changes or disputed before the review window ended.
func ClaimAfterReview(cur realm, projectID, milestone int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Freelancer {
		panic(ErrNotFreelancer)
	}
	m := p.milestone(milestone)
	if m.State != StateSubmitted {
		panic(ErrWrongState)
	}
	if time.Now().Before(m.ReviewEndsAt) {
		panic(ErrTooEarly)
	}
	p.close(cur, m, StateReleased, m.Amount, "claimed_after_review", caller)
}

// ReclaimAfterDeadline returns a funded milestone's money to the client when
// the freelancer has delivered nothing by the deadline.
func ReclaimAfterDeadline(cur realm, projectID, milestone int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client {
		panic(ErrNotClient)
	}
	m := p.milestone(milestone)
	if m.State != StateFunded {
		panic(ErrWrongState)
	}
	if time.Now().Before(m.DueAt) {
		panic(ErrTooEarly)
	}
	p.close(cur, m, StateRefunded, 0, "reclaimed_after_deadline", caller)
}

// RefundClient lets the freelancer give a milestone's money back to the
// client at any point before it is paid, including during a dispute.
func RefundClient(cur realm, projectID, milestone int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Freelancer {
		panic(ErrNotFreelancer)
	}
	m := p.milestone(milestone)
	if m.State != StateFunded && m.State != StateSubmitted && m.State != StateDisputed {
		panic(ErrWrongState)
	}
	p.close(cur, m, StateRefunded, 0, "refunded_by_freelancer", caller)
}

// ---------------------------------------------------------------------------
// Disputes

// OpenDispute freezes a funded or submitted milestone. While disputed, no
// timeout can move the money.
func OpenDispute(cur realm, projectID, milestone int, reason string) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client && caller != p.Freelancer {
		panic(ErrNotParty)
	}
	m := p.milestone(milestone)
	if m.State != StateFunded && m.State != StateSubmitted {
		panic(ErrWrongState)
	}
	reason = strings.TrimSpace(reason)
	mustText(reason, 1, maxReasonLen, ErrBadReason)
	m.Dispute = &Dispute{
		OpenedBy:  caller,
		Reason:    reason,
		OpenedAt:  time.Now(),
		PrevState: m.State,
	}
	m.State = StateDisputed
	p.log("dispute_opened", caller, m.Index, 0, reason)
	chain.Emit("DisputeOpened", "id", strconv.Itoa(p.ID), "milestone", strconv.Itoa(m.Index), "by", caller.String())
}

// WithdrawDispute lets whoever opened a dispute close it without a split.
// The milestone returns to its earlier state with fresh timers, so neither
// side loses time to the dispute.
func WithdrawDispute(cur realm, projectID, milestone int) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	m := p.milestone(milestone)
	if m.State != StateDisputed {
		panic(ErrWrongState)
	}
	if caller != m.Dispute.OpenedBy {
		panic(ErrNotDisputeOpener)
	}
	now := time.Now()
	m.State = m.Dispute.PrevState
	if m.State == StateSubmitted {
		m.ReviewEndsAt = now.Add(p.ReviewWindow)
	} else {
		m.DueAt = now.Add(m.Deadline)
	}
	m.Dispute = nil
	p.log("dispute_withdrawn", caller, m.Index, 0, "")
	chain.Emit("DisputeWithdrawn", "id", strconv.Itoa(p.ID), "milestone", strconv.Itoa(m.Index))
}

// ProposeSplit offers to settle a disputed milestone: toFreelancer ugnot go
// to the freelancer and the rest of the milestone back to the client. A new
// proposal from either side replaces the previous one.
func ProposeSplit(cur realm, projectID, milestone int, toFreelancer int64) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client && caller != p.Freelancer {
		panic(ErrNotParty)
	}
	m := p.milestone(milestone)
	if m.State != StateDisputed {
		panic(ErrWrongState)
	}
	if toFreelancer < 0 || toFreelancer > m.Amount {
		panic(ErrBadSplit)
	}
	d := m.Dispute
	d.OfferBy = caller
	d.OfferToFree = toFreelancer
	d.HasOffer = true
	p.log("split_proposed", caller, m.Index, toFreelancer, "")
	chain.Emit("SplitProposed",
		"id", strconv.Itoa(p.ID),
		"milestone", strconv.Itoa(m.Index),
		"toFreelancer", strconv.FormatInt(toFreelancer, 10))
}

// AcceptSplit accepts the other side's proposal and pays both sides.
// toFreelancer must repeat the proposed amount, so that a proposal changed
// at the last moment cannot be accepted by mistake.
func AcceptSplit(cur realm, projectID, milestone int, toFreelancer int64) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if caller != p.Client && caller != p.Freelancer {
		panic(ErrNotParty)
	}
	m := p.milestone(milestone)
	if m.State != StateDisputed {
		panic(ErrWrongState)
	}
	d := m.Dispute
	if !d.HasOffer {
		panic(ErrNoOffer)
	}
	if d.OfferBy == caller {
		panic(ErrOwnOffer)
	}
	if d.OfferToFree != toFreelancer {
		panic(ErrOfferChanged)
	}
	p.close(cur, m, StateSettled, toFreelancer, "split_accepted", caller)
}

// Resolve is the arbiter's decision on a disputed milestone: toFreelancer
// ugnot go to the freelancer and the rest back to the client. Only possible
// when the project named an arbiter.
func Resolve(cur realm, projectID, milestone int, toFreelancer int64) {
	caller := cur.Previous().Address()
	p := mustProject(projectID)
	if p.Arbiter == "" || caller != p.Arbiter {
		panic(ErrNotArbiter)
	}
	m := p.milestone(milestone)
	if m.State != StateDisputed {
		panic(ErrWrongState)
	}
	if toFreelancer < 0 || toFreelancer > m.Amount {
		panic(ErrBadSplit)
	}
	p.close(cur, m, StateSettled, toFreelancer, "resolved_by_arbiter", caller)
}

// ---------------------------------------------------------------------------
// Internals

// close moves a milestone to a final state and pays it out: toFreelancer
// ugnot to the freelancer and the rest of the amount to the client. State
// changes before any coins move, so a repeated call fails the state check.
func (p *Project) close(cur realm, m *Milestone, final string, toFreelancer int64, kind string, actor address) {
	toClient := m.Amount - toFreelancer
	m.State = final
	m.ToFreelancer = toFreelancer
	m.ToClient = toClient
	m.ClosedAt = time.Now()
	totalHeld -= m.Amount
	totalPaid += m.Amount
	p.log(kind, actor, m.Index, toFreelancer, "to client "+strconv.FormatInt(toClient, 10))
	if p.allFinal() {
		p.Status = StatusCompleted
		p.log("completed", actor, -1, 0, "")
	}
	if toFreelancer > 0 {
		send(cur, p.Freelancer, toFreelancer)
	}
	if toClient > 0 {
		send(cur, p.Client, toClient)
	}
	chain.Emit("MilestoneClosed",
		"id", strconv.Itoa(p.ID),
		"milestone", strconv.Itoa(m.Index),
		"state", final,
		"toFreelancer", strconv.FormatInt(toFreelancer, 10),
		"toClient", strconv.FormatInt(toClient, 10))
}

func (p *Project) allFinal() bool {
	for _, m := range p.Milestones {
		if !isFinal(m.State) {
			return false
		}
	}
	return true
}

func (p *Project) milestone(i int) *Milestone {
	if i < 0 || i >= len(p.Milestones) {
		panic(ErrUnknownMilestone)
	}
	return p.Milestones[i]
}

func (p *Project) log(kind string, actor address, milestone int, amount int64, detail string) {
	p.eventSeq++
	p.Events = append(p.Events, &Event{
		Seq:       p.eventSeq,
		Kind:      kind,
		Actor:     actor,
		Milestone: milestone,
		Amount:    amount,
		Detail:    detail,
		Time:      time.Now(),
		Height:    runtime.ChainHeight(),
	})
	if len(p.Events) > maxEvents {
		// Keep the newest events; Seq shows that older ones were dropped.
		p.Events = p.Events[len(p.Events)-maxEvents:]
	}
}

func isFinal(state string) bool {
	return state == StateReleased || state == StateRefunded || state == StateSettled
}

func mustProject(id int) *Project {
	v := projects.Get(projectKey(id))
	if v == nil {
		panic(ErrUnknownProject)
	}
	return v.(*Project)
}

func index(addr address, id int) {
	var ids []int
	if v := byAddress.Get(addr.String()); v != nil {
		ids = v.([]int)
	}
	byAddress.Set(addr.String(), append(ids, id))
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}
