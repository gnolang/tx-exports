// Package stagepay is a milestone escrow for freelance work, paid in GNOT.
//
// A client opens a deal, names a worker (and optionally an arbiter), lists
// the milestones and funds all of them in one transaction. The worker
// accepts, delivers each milestone and submits it. The client approves it,
// asks for changes, or opens a dispute. If the client goes quiet, the
// payment releases itself once the review window ends. If the worker goes
// quiet, the client takes unstarted milestones back after the deal deadline.
// An arbiter, when named, settles disputes with a percentage split.
//
// Every coin the realm holds belongs to exactly one milestone, and the
// realm checks after every payout that its balance still covers what it
// owes.
package stagepay

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	denom = "ugnot"

	maxMilestones   = 10
	maxTitleLen     = 80
	maxNoteLen      = 280
	maxAmount       = int64(1_000_000_000_000_000) // 1e9 GNOT, far below int64 limits
	minReviewMins   = 1
	maxReviewMins   = 60 * 24 * 30 // 30 days
	minDeadlineMins = 1
	maxDeadlineMins = 60 * 24 * 365 // 1 year
)

// Deal statuses.
const (
	DealOpen      = "open"      // funded, waiting for the worker to accept
	DealActive    = "active"    // accepted, work in progress
	DealCompleted = "completed" // every milestone settled
	DealCancelled = "cancelled" // cancelled by the client before acceptance
)

// Milestone statuses.
const (
	MsPending   = "pending"   // not delivered yet
	MsSubmitted = "submitted" // delivered, in review
	MsDisputed  = "disputed"  // waiting for the arbiter
	MsPaid      = "paid"      // paid to the worker
	MsSplit     = "split"     // settled by the arbiter
	MsRefunded  = "refunded"  // returned to the client
)

// Times are stored as unix seconds: a time.Time costs several times more
// storage deposit than an int64.
type Milestone struct {
	Title     string
	Amount    int64
	Status    string
	Note      string
	ReviewDue int64 // unix seconds, 0 when not in review
	ToWorker  int64
	ToClient  int64
}

type Event struct {
	At   int64 // unix seconds
	By   address
	Text string
}

type Deal struct {
	ID           int
	Title        string
	Client       address
	Worker       address
	Arbiter      address // empty when no arbiter
	Milestones   []*Milestone
	ReviewWindow int64 // seconds
	Deadline     int64 // unix seconds
	Created      int64 // unix seconds
	Status       string
	History      []Event
}

var (
	deals    = avl.NewTree() // dealKey(id) -> *Deal
	byUser   = avl.NewTree() // address -> []int (deal ids)
	lastID   int
	escrowed int64 // ugnot held for unsettled milestones
	paidOut  int64 // ugnot paid to workers
	refunded int64 // ugnot returned to clients
)

// ---------------------------------------------------------------------------
// Crossing functions (transactions)

// OpenDeal opens and funds a deal. Attach exactly the sum of the milestone
// amounts in ugnot with -send.
//
//   - milestones: "Title:amount,Title:amount", amounts in ugnot
//   - arbiter: an address, or empty for no arbiter
//   - reviewMins: how long the client has to review a submission
//   - deadlineMins: after this, the client can take back undelivered milestones
func OpenDeal(cur realm, worker address, arbiter address, title string, milestones string, reviewMins int, deadlineMins int) int {
	if !cur.Previous().IsUserCall() {
		panic("OpenDeal must be called directly with gnokey maketx call")
	}
	client := cur.Previous().Address()

	if !worker.IsValid() {
		panic("invalid worker address")
	}
	if worker == client {
		panic("client and worker must be different")
	}
	if arbiter != "" {
		if !arbiter.IsValid() {
			panic("invalid arbiter address")
		}
		if arbiter == client || arbiter == worker {
			panic("arbiter must be a third party")
		}
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen {
		panic(ufmt.Sprintf("title must be 1 to %d characters", maxTitleLen))
	}
	if reviewMins < minReviewMins || reviewMins > maxReviewMins {
		panic(ufmt.Sprintf("reviewMins must be between %d and %d", minReviewMins, maxReviewMins))
	}
	if deadlineMins < minDeadlineMins || deadlineMins > maxDeadlineMins {
		panic(ufmt.Sprintf("deadlineMins must be between %d and %d", minDeadlineMins, maxDeadlineMins))
	}

	ms, total := parseMilestones(milestones)

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic(ufmt.Sprintf("send exactly %d%s and nothing else", total, denom))
	}
	if sent[0].Amount != total {
		panic(ufmt.Sprintf("milestones add up to %d%s but %d%s was sent", total, denom, sent[0].Amount, denom))
	}

	now := time.Now().Unix()
	lastID++
	d := &Deal{
		ID:           lastID,
		Title:        title,
		Client:       client,
		Worker:       worker,
		Arbiter:      arbiter,
		Milestones:   ms,
		ReviewWindow: int64(reviewMins) * 60,
		Deadline:     now + int64(deadlineMins)*60,
		Created:      now,
		Status:       DealOpen,
	}
	d.log(client, ufmt.Sprintf("Deal opened and funded with %s", fmtGNOT(total)))
	deals.Set(dealKey(d.ID), d)
	index(client, d.ID)
	index(worker, d.ID)
	if arbiter != "" {
		index(arbiter, d.ID)
	}
	escrowed += total

	chain.Emit("DealOpened",
		"id", strconv.Itoa(d.ID),
		"client", client.String(),
		"worker", worker.String(),
		"amount", strconv.FormatInt(total, 10),
	)
	return d.ID
}

// Accept is called by the worker to take on an open deal.
func Accept(cur realm, id int) {
	caller := cur.Previous().Address()
	d := mustGet(id)
	if caller != d.Worker {
		panic("only the worker can accept")
	}
	if d.Status != DealOpen {
		panic("deal is not open")
	}
	d.Status = DealActive
	d.log(caller, "Worker accepted the deal")
	chain.Emit("DealAccepted", "id", strconv.Itoa(id))
}

// Cancel is called by the client before the worker accepts. Everything is
// refunded.
func Cancel(cur realm, id int) {
	caller := cur.Previous().Address()
	d := mustGet(id)
	if caller != d.Client {
		panic("only the client can cancel")
	}
	if d.Status != DealOpen {
		panic("only a deal the worker has not accepted can be cancelled")
	}
	var total int64
	for _, m := range d.Milestones {
		total += m.Amount
		m.Status = MsRefunded
		m.ToClient = m.Amount
	}
	d.Status = DealCancelled
	d.log(caller, ufmt.Sprintf("Client cancelled; %s refunded", fmtGNOT(total)))
	pay(cur, d.Client, total, false)
	chain.Emit("DealCancelled", "id", strconv.Itoa(id))
}

// Submit is called by the worker to deliver a milestone (index starts at 0).
// The review window starts now.
func Submit(cur realm, id int, idx int, note string) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	if caller != d.Worker {
		panic("only the worker can submit")
	}
	d.mustBeActive()
	if m.Status != MsPending {
		panic("milestone is " + m.Status + ", not pending")
	}
	m.Note = cleanNote(note)
	m.Status = MsSubmitted
	m.ReviewDue = time.Now().Unix() + d.ReviewWindow
	d.log(caller, ufmt.Sprintf("Submitted milestone %d (%s); review due %s", idx+1, m.Title, fmtTime(m.ReviewDue)))
	chain.Emit("MilestoneSubmitted", "id", strconv.Itoa(id), "milestone", strconv.Itoa(idx))
}

// Approve is called by the client to pay a milestone. A pending milestone
// can be approved early.
func Approve(cur realm, id int, idx int) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	if caller != d.Client {
		panic("only the client can approve")
	}
	d.mustBeActive()
	if m.Status != MsSubmitted && m.Status != MsPending {
		panic("milestone is " + m.Status + " and cannot be approved")
	}
	d.payWorker(cur, idx, caller, "Client approved")
}

// RequestChanges is called by the client to send a submitted milestone back
// to the worker. The review clock stops until the worker submits again.
func RequestChanges(cur realm, id int, idx int, note string) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	if caller != d.Client {
		panic("only the client can request changes")
	}
	d.mustBeActive()
	if m.Status != MsSubmitted {
		panic("only a submitted milestone can be sent back")
	}
	m.Status = MsPending
	m.ReviewDue = 0
	d.log(caller, ufmt.Sprintf("Client asked for changes on milestone %d: %s", idx+1, cleanNote(note)))
	chain.Emit("ChangesRequested", "id", strconv.Itoa(id), "milestone", strconv.Itoa(idx))
}

// ReleaseAfterReview pays a submitted milestone to the worker once the
// review window has passed without a decision. Anyone can call it.
func ReleaseAfterReview(cur realm, id int, idx int) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	d.mustBeActive()
	if m.Status != MsSubmitted {
		panic("milestone is not waiting for review")
	}
	if time.Now().Unix() < m.ReviewDue {
		panic("review window is still open until " + fmtTime(m.ReviewDue))
	}
	d.payWorker(cur, idx, caller, "Review window ended with no decision; released")
}

// Dispute freezes a pending or submitted milestone until the arbiter
// settles it. Either party can open one, only on deals with an arbiter.
func Dispute(cur realm, id int, idx int, reason string) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	if caller != d.Client && caller != d.Worker {
		panic("only the client or the worker can open a dispute")
	}
	if d.Arbiter == "" {
		panic("this deal has no arbiter")
	}
	d.mustBeActive()
	if m.Status != MsPending && m.Status != MsSubmitted {
		panic("milestone is " + m.Status + " and cannot be disputed")
	}
	m.Status = MsDisputed
	m.ReviewDue = 0
	who := "Worker"
	if caller == d.Client {
		who = "Client"
	}
	d.log(caller, ufmt.Sprintf("%s disputed milestone %d: %s", who, idx+1, cleanNote(reason)))
	chain.Emit("MilestoneDisputed", "id", strconv.Itoa(id), "milestone", strconv.Itoa(idx))
}

// Resolve is called by the arbiter to settle a disputed milestone.
// workerPercent (0 to 100) goes to the worker, the rest back to the client.
func Resolve(cur realm, id int, idx int, workerPercent int) {
	caller := cur.Previous().Address()
	d, m := mustGetMs(id, idx)
	if d.Arbiter == "" || caller != d.Arbiter {
		panic("only the arbiter can resolve")
	}
	if m.Status != MsDisputed {
		panic("milestone is not disputed")
	}
	if workerPercent < 0 || workerPercent > 100 {
		panic("workerPercent must be between 0 and 100")
	}
	toWorker := m.Amount * int64(workerPercent) / 100
	toClient := m.Amount - toWorker
	m.Status = MsSplit
	m.ToWorker = toWorker
	m.ToClient = toClient
	d.log(caller, ufmt.Sprintf("Arbiter settled milestone %d: %d%% (%s) to worker, %s to client",
		idx+1, workerPercent, fmtGNOT(toWorker), fmtGNOT(toClient)))
	pay(cur, d.Worker, toWorker, true)
	pay(cur, d.Client, toClient, false)
	d.closeIfDone()
	chain.Emit("MilestoneResolved", "id", strconv.Itoa(id), "milestone", strconv.Itoa(idx),
		"toWorker", strconv.FormatInt(toWorker, 10), "toClient", strconv.FormatInt(toClient, 10))
}

// Reclaim returns every still-pending milestone to the client once the deal
// deadline has passed. Submitted and disputed milestones are not touched.
// It also works on a deal the worker never accepted.
func Reclaim(cur realm, id int) {
	caller := cur.Previous().Address()
	d := mustGet(id)
	if caller != d.Client {
		panic("only the client can reclaim")
	}
	if d.Status != DealActive && d.Status != DealOpen {
		panic("deal is " + d.Status)
	}
	if time.Now().Unix() < d.Deadline {
		panic("deal deadline has not passed yet (" + fmtTime(d.Deadline) + ")")
	}
	var total int64
	for _, m := range d.Milestones {
		if m.Status == MsPending {
			m.Status = MsRefunded
			m.ToClient = m.Amount
			total += m.Amount
		}
	}
	if total == 0 {
		panic("no pending milestones to reclaim")
	}
	d.log(caller, ufmt.Sprintf("Deadline passed; client reclaimed %s", fmtGNOT(total)))
	pay(cur, d.Client, total, false)
	if d.Status == DealOpen {
		d.Status = DealCancelled
	} else {
		d.closeIfDone()
	}
	chain.Emit("DealReclaimed", "id", strconv.Itoa(id), "amount", strconv.FormatInt(total, 10))
}

// StepDown is called by the worker to leave a deal. Every pending milestone
// is refunded to the client; paid ones stay paid.
func StepDown(cur realm, id int) {
	caller := cur.Previous().Address()
	d := mustGet(id)
	if caller != d.Worker {
		panic("only the worker can step down")
	}
	if d.Status != DealActive && d.Status != DealOpen {
		panic("deal is " + d.Status)
	}
	var total int64
	for _, m := range d.Milestones {
		if m.Status == MsPending || m.Status == MsSubmitted {
			m.Status = MsRefunded
			m.ToClient = m.Amount
			total += m.Amount
		}
	}
	d.log(caller, ufmt.Sprintf("Worker stepped down; %s refunded to client", fmtGNOT(total)))
	pay(cur, d.Client, total, false)
	if d.Status == DealOpen {
		d.Status = DealCancelled
	} else {
		d.closeIfDone()
	}
	chain.Emit("WorkerSteppedDown", "id", strconv.Itoa(id), "amount", strconv.FormatInt(total, 10))
}

// ---------------------------------------------------------------------------
// Read-only helpers

// Escrowed returns the ugnot currently held for unsettled milestones.
func Escrowed() int64 { return escrowed }

// Totals returns escrowed, paid to workers and refunded to clients, in ugnot.
func Totals() (int64, int64, int64) { return escrowed, paidOut, refunded }

// EscrowAddress returns the address that holds the escrowed GNOT, so
// anyone can compare its bank balance with Escrowed().
func EscrowAddress() address { return escrowAddr }

// DealCount returns how many deals have been opened.
func DealCount() int { return lastID }

// DealStatus returns a deal's status and its milestones' statuses.
func DealStatus(id int) (string, []string) {
	d := mustGet(id)
	out := make([]string, len(d.Milestones))
	for i, m := range d.Milestones {
		out[i] = m.Status
	}
	return d.Status, out
}

// ---------------------------------------------------------------------------
// Internals

func (d *Deal) mustBeActive() {
	if d.Status != DealActive {
		panic("deal is " + d.Status + ", not active")
	}
}

func (d *Deal) log(by address, text string) {
	d.History = append(d.History, Event{At: time.Now().Unix(), By: by, Text: text})
}

func (d *Deal) payWorker(cur realm, idx int, by address, why string) {
	m := d.Milestones[idx]
	m.Status = MsPaid
	m.ToWorker = m.Amount
	m.ReviewDue = 0
	d.log(by, ufmt.Sprintf("%s: milestone %d (%s) paid, %s to worker", why, idx+1, m.Title, fmtGNOT(m.Amount)))
	pay(cur, d.Worker, m.Amount, true)
	d.closeIfDone()
	chain.Emit("MilestonePaid", "id", strconv.Itoa(d.ID), "milestone", strconv.Itoa(idx),
		"amount", strconv.FormatInt(m.Amount, 10))
}

func (d *Deal) closeIfDone() {
	for _, m := range d.Milestones {
		if m.Status == MsPending || m.Status == MsSubmitted || m.Status == MsDisputed {
			return
		}
	}
	if d.Status == DealActive {
		d.Status = DealCompleted
		d.History = append(d.History, Event{At: time.Now().Unix(), Text: "All milestones settled; deal completed"})
	}
}

// pay sends ugnot out of escrow and checks the realm can still cover the
// rest of what it owes.
func pay(cur realm, to address, amount int64, toWorker bool) {
	if amount <= 0 {
		return
	}
	if amount > escrowed {
		panic("escrow accounting error")
	}
	escrowed -= amount
	if toWorker {
		paidOut += amount
	} else {
		refunded += amount
	}
	self := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(self, to, chain.Coins{chain.NewCoin(denom, amount)})
	if b.GetCoin(self, denom) < escrowed {
		panic("escrow balance below obligations")
	}
}

func parseMilestones(s string) ([]*Milestone, int64) {
	parts := strings.Split(s, ",")
	if len(parts) == 0 || strings.TrimSpace(s) == "" {
		panic("list at least one milestone as Title:amount")
	}
	if len(parts) > maxMilestones {
		panic(ufmt.Sprintf("at most %d milestones", maxMilestones))
	}
	var total int64
	ms := make([]*Milestone, 0, len(parts))
	for _, p := range parts {
		i := strings.LastIndex(p, ":")
		if i < 0 {
			panic("milestone \"" + p + "\" must be Title:amount")
		}
		title := strings.TrimSpace(p[:i])
		if title == "" || len(title) > maxTitleLen {
			panic(ufmt.Sprintf("milestone titles must be 1 to %d characters", maxTitleLen))
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(p[i+1:]), 10, 64)
		if err != nil || amt <= 0 || amt > maxAmount {
			panic("milestone \"" + title + "\" needs a positive ugnot amount")
		}
		total += amt
		if total > maxAmount {
			panic("deal total too large")
		}
		ms = append(ms, &Milestone{Title: title, Amount: amt, Status: MsPending})
	}
	return ms, total
}

func cleanNote(s string) string {
	s = strings.TrimSpace(s)
	s = strings.ReplaceAll(s, "\n", " ")
	if len(s) > maxNoteLen {
		s = s[:maxNoteLen]
	}
	return s
}

func dealKey(id int) string {
	return padLeft(strconv.Itoa(id), 10)
}

func index(addr address, id int) {
	var ids []int
	if v := byUser.Get(addr.String()); v != nil {
		ids = v.([]int)
	}
	byUser.Set(addr.String(), append(ids, id))
}

func mustGet(id int) *Deal {
	v := deals.Get(dealKey(id))
	if v == nil {
		panic(ufmt.Sprintf("deal %d not found", id))
	}
	return v.(*Deal)
}

func mustGetMs(id int, idx int) (*Deal, *Milestone) {
	d := mustGet(id)
	if idx < 0 || idx >= len(d.Milestones) {
		panic(ufmt.Sprintf("deal %d has no milestone %d", id, idx))
	}
	return d, d.Milestones[idx]
}
