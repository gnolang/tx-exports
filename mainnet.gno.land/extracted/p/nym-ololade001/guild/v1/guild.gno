// Package guild implements the multi-worker quest state machines used by
// the Guildhall bounty board (r/nym-ololade001/guildhall/v2). Two kinds on
// one board: a Slots quest splits its escrow into equal shares, one per
// slot (1 slot behaves like the v0 quest); a Contest quest collects up to
// maxEntries entries and is settled by an award, an equal split, a refund
// or a cancel. The package holds no coins and keeps no globals: a realm
// escrows the reward itself and drives the quest through these pure
// transition methods.
//
// Every field is unexported and every getter returns values or copies —
// importers can read a quest but never reach inside it (the v0 audit
// finding was exported mutable fields).
package guild

import (
	"errors"
	"strings"
)

// Field limits, in bytes; block-count bounds; per-quest cardinality bounds.
const (
	MaxTitle   = 80
	MaxSpec    = 2000
	MaxURL     = 300
	MaxNote    = 500
	MinBlocks  = 100
	MaxBlocks  = 500000
	MaxSlots   = 10
	MaxEntries = 20
)

var (
	ErrInvalidPoster      = errors.New("guild: invalid poster address")
	ErrEmptyTitle         = errors.New("guild: title is required")
	ErrTitleTooLong       = errors.New("guild: title exceeds 80 bytes")
	ErrSpecTooLong        = errors.New("guild: spec exceeds 2000 bytes")
	ErrInvalidReward      = errors.New("guild: reward must be positive")
	ErrInvalidLease       = errors.New("guild: lease blocks out of range [100, 500000]")
	ErrInvalidReview      = errors.New("guild: review blocks out of range [100, 500000]")
	ErrInvalidDeadline    = errors.New("guild: deadline must be later than height plus lease")
	ErrNotOpen            = errors.New("guild: quest is not open")
	ErrNotClaimed         = errors.New("guild: quest is not claimed")
	ErrNotSubmitted       = errors.New("guild: quest is not submitted")
	ErrNotPoster          = errors.New("guild: caller is not the poster")
	ErrNotWorker          = errors.New("guild: caller is not the worker")
	ErrSelfClaim          = errors.New("guild: poster cannot claim their own quest")
	ErrPastDeadline       = errors.New("guild: deadline has passed")
	ErrLeaseExpired       = errors.New("guild: lease has expired")
	ErrReviewOpen         = errors.New("guild: review window is still open")
	ErrReviewClosed       = errors.New("guild: review window has closed")
	ErrBeforeDeadline     = errors.New("guild: deadline has not passed")
	ErrSubmittedPending   = errors.New("guild: quest has a pending submission")
	ErrProofURLEmpty      = errors.New("guild: proof URL is required")
	ErrProofURLTooLong    = errors.New("guild: proof URL exceeds 300 bytes")
	ErrNoteTooLong        = errors.New("guild: note exceeds 500 bytes")
	ErrReasonTooLong      = errors.New("guild: reason exceeds 500 bytes")
	ErrInvalidSlots       = errors.New("guild: slots out of range [1, 10]")
	ErrRewardNotDivisible = errors.New("guild: reward must split evenly across slots")
	ErrInvalidMaxEntries  = errors.New("guild: max entries out of range [1, 20]")
	ErrRewardTooSmall     = errors.New("guild: reward must be at least one ugnot per possible entry")
	ErrAlreadyWorking     = errors.New("guild: caller already holds a slot on this quest")
	ErrNoFreeSlot         = errors.New("guild: no free slot on this quest")
	ErrQuestClosed        = errors.New("guild: quest is closed")
	ErrWrongKind          = errors.New("guild: wrong quest kind")
	ErrAlreadyEntered     = errors.New("guild: caller already entered this contest")
	ErrContestFull        = errors.New("guild: contest is full")
	ErrBadIndex           = errors.New("guild: bad index")
	ErrEntryDisqualified  = errors.New("guild: entry is disqualified")
	ErrWinnerChosen       = errors.New("guild: winner already chosen")
	ErrJudgingNotOver     = errors.New("guild: review window after the deadline is still open")
	ErrJudgingOver        = errors.New("guild: judging window has closed")
	ErrNoValidEntries     = errors.New("guild: no valid entries")
	ErrHasEntries         = errors.New("guild: quest has entries")
	ErrNothingToRefund    = errors.New("guild: nothing left to refund")
)

// Kind distinguishes the two quest shapes on one board.
type Kind int

const (
	Slots   Kind = iota // equal shares, one claim each
	Contest             // entries judged by the poster, or split after judging
)

func (k Kind) String() string {
	if k == Contest {
		return "contest"
	}
	return "slots"
}

// Event records one state change in a quest's history.
type Event struct {
	Height int64
	Actor  address
	Action string
	Detail string
}

func checkPoster(p address) error {
	if p == "" {
		return ErrInvalidPoster
	}
	return nil
}

func checkTitleSpec(title, spec string) error {
	if strings.TrimSpace(title) == "" {
		return ErrEmptyTitle
	}
	if len(title) > MaxTitle {
		return ErrTitleTooLong
	}
	if len(spec) > MaxSpec {
		return ErrSpecTooLong
	}
	return nil
}

func checkProofNote(proofURL, note string) error {
	if strings.TrimSpace(proofURL) == "" {
		return ErrProofURLEmpty
	}
	if len(proofURL) > MaxURL {
		return ErrProofURLTooLong
	}
	if len(note) > MaxNote {
		return ErrNoteTooLong
	}
	return nil
}

// ── Slots quest ─────────────────────────────────────────────────────────

// SlotStatus is one slot's lifecycle state.
type SlotStatus int

const (
	SlotFree SlotStatus = iota
	SlotClaimed
	SlotSubmitted
	SlotPaid
	SlotRefunded
)

func (s SlotStatus) String() string {
	switch s {
	case SlotFree:
		return "free"
	case SlotClaimed:
		return "claimed"
	case SlotSubmitted:
		return "submitted"
	case SlotPaid:
		return "paid"
	case SlotRefunded:
		return "refunded"
	}
	return "unknown"
}

type slot struct {
	status      SlotStatus
	worker      address
	leaseEnd    int64
	proofURL    string
	note        string
	submittedAt int64
	autoPaid    bool
}

// statusAt mirrors Quest.StatusAt from v0: a Claimed slot whose lease ran
// out reads Free again.
func (s *slot) statusAt(h int64) SlotStatus {
	if s.status == SlotClaimed && h > s.leaseEnd {
		return SlotFree
	}
	return s.status
}

// SlotView is a copied, read-only snapshot of one slot.
type SlotView struct {
	Status      SlotStatus
	Worker      address
	LeaseEnd    int64
	ProofURL    string
	Note        string
	SubmittedAt int64
	AutoPaid    bool
}

// SlotsQuest is one escrowed bounty split into equal shares, one claim per
// slot and at most one live slot per address.
type SlotsQuest struct {
	id           uint64
	poster       address
	title        string
	spec         string
	share        int64
	leaseBlocks  int64
	reviewBlocks int64
	deadline     int64
	closed       bool
	slots        []slot
	history      []Event
}

// NewSlots validates its inputs and returns a quest with `slots` free slots
// of share total/slots and a "posted" event at height h.
func NewSlots(id uint64, poster address, title, spec string, total int64, slots int, leaseBlocks, reviewBlocks, deadline, h int64) (*SlotsQuest, error) {
	if err := checkPoster(poster); err != nil {
		return nil, err
	}
	if err := checkTitleSpec(title, spec); err != nil {
		return nil, err
	}
	if total <= 0 {
		return nil, ErrInvalidReward
	}
	if slots < 1 || slots > MaxSlots {
		return nil, ErrInvalidSlots
	}
	if total%int64(slots) != 0 {
		return nil, ErrRewardNotDivisible
	}
	if leaseBlocks < MinBlocks || leaseBlocks > MaxBlocks {
		return nil, ErrInvalidLease
	}
	if reviewBlocks < MinBlocks || reviewBlocks > MaxBlocks {
		return nil, ErrInvalidReview
	}
	if deadline <= h+leaseBlocks {
		return nil, ErrInvalidDeadline
	}
	q := &SlotsQuest{
		id:           id,
		poster:       poster,
		title:        title,
		spec:         spec,
		share:        total / int64(slots),
		leaseBlocks:  leaseBlocks,
		reviewBlocks: reviewBlocks,
		deadline:     deadline,
		slots:        make([]slot, slots),
	}
	q.appendEvent(h, poster, "posted", "")
	return q, nil
}

// Claim reserves the lowest-index Free slot for w. One live share per
// address per quest: holding a Claimed-live, Submitted or Paid slot blocks
// a second claim.
func (q *SlotsQuest) Claim(w address, h int64) (int, error) {
	if q.closed {
		return -1, ErrQuestClosed
	}
	if w == q.poster {
		return -1, ErrSelfClaim
	}
	if h >= q.deadline {
		return -1, ErrPastDeadline
	}
	for i := range q.slots {
		st := q.slots[i].statusAt(h)
		if q.slots[i].worker == w &&
			(st == SlotClaimed || st == SlotSubmitted || st == SlotPaid) {
			return -1, ErrAlreadyWorking
		}
	}
	idx := -1
	for i := range q.slots {
		if q.slots[i].statusAt(h) == SlotFree {
			idx = i
			break
		}
	}
	if idx < 0 {
		return -1, ErrNoFreeSlot
	}
	s := &q.slots[idx]
	if s.status == SlotClaimed {
		// Lapsed claim being recycled: record the expiry first, as v0.
		q.appendEvent(h, s.worker, "expired", "")
	}
	s.status = SlotClaimed
	s.worker = w
	s.leaseEnd = h + q.leaseBlocks
	s.proofURL = ""
	s.note = ""
	s.submittedAt = 0
	s.autoPaid = false
	q.appendEvent(h, w, "claimed", "slot="+itoa(int64(idx)))
	return idx, nil
}

// Submit turns in w's proof on w's live Claimed slot.
func (q *SlotsQuest) Submit(w address, h int64, proofURL, note string) (int, error) {
	idx := -1
	for i := range q.slots {
		if q.slots[i].worker == w && q.slots[i].status == SlotClaimed {
			idx = i
			break
		}
	}
	if idx < 0 {
		return -1, ErrNotClaimed
	}
	s := &q.slots[idx]
	if h > s.leaseEnd {
		return -1, ErrLeaseExpired
	}
	if err := checkProofNote(proofURL, note); err != nil {
		return -1, err
	}
	s.status = SlotSubmitted
	s.proofURL = proofURL
	s.note = note
	s.submittedAt = h
	q.appendEvent(h, w, "submitted", "slot="+itoa(int64(idx))+" proof="+proofURL)
	return idx, nil
}

// Accept pays the share on slot idx; poster only, no time limit (as v0).
func (q *SlotsQuest) Accept(p address, h int64, idx int) error {
	if p != q.poster {
		return ErrNotPoster
	}
	if idx < 0 || idx >= len(q.slots) {
		return ErrBadIndex
	}
	s := &q.slots[idx]
	if s.status != SlotSubmitted {
		return ErrNotSubmitted
	}
	s.status = SlotPaid
	q.appendEvent(h, p, "accepted", "slot="+itoa(int64(idx)))
	return nil
}

// Reject sends a Submitted slot back to Free inside its review window —
// unless the quest can no longer be claimed (closed or past deadline), in
// which case the slot goes straight to Refunded and the share is returned
// for the realm to pay back in the same call.
func (q *SlotsQuest) Reject(p address, h int64, idx int, reason string) (int64, error) {
	if p != q.poster {
		return 0, ErrNotPoster
	}
	if idx < 0 || idx >= len(q.slots) {
		return 0, ErrBadIndex
	}
	s := &q.slots[idx]
	if s.status != SlotSubmitted {
		return 0, ErrNotSubmitted
	}
	if h > s.submittedAt+q.reviewBlocks {
		return 0, ErrReviewClosed
	}
	if len(reason) > MaxNote {
		return 0, ErrReasonTooLong
	}
	detail := "slot=" + itoa(int64(idx))
	if s.proofURL != "" {
		detail += " proof=" + s.proofURL
	}
	if s.note != "" {
		detail += " note=" + s.note
	}
	if reason != "" {
		detail += " reason=" + reason
	}
	worker := s.worker
	s.worker = ""
	s.leaseEnd = 0
	s.proofURL = ""
	s.note = ""
	s.submittedAt = 0
	s.autoPaid = false
	if q.closed || h >= q.deadline {
		s.status = SlotRefunded
		q.appendEvent(h, p, "rejected", detail)
		q.appendEvent(h, p, "refunded", "slot="+itoa(int64(idx))+" worker="+worker.String())
		return q.share, nil
	}
	s.status = SlotFree
	q.appendEvent(h, p, "rejected", detail)
	return 0, nil
}

// AutoAccept pays w's Submitted slot when the poster let the review window
// lapse: silence counts as acceptance.
func (q *SlotsQuest) AutoAccept(w address, h int64) (int, error) {
	idx := -1
	for i := range q.slots {
		if q.slots[i].worker == w && q.slots[i].status == SlotSubmitted {
			idx = i
			break
		}
	}
	if idx < 0 {
		return -1, ErrNotSubmitted
	}
	s := &q.slots[idx]
	if h <= s.submittedAt+q.reviewBlocks {
		return -1, ErrReviewOpen
	}
	s.status = SlotPaid
	s.autoPaid = true
	q.appendEvent(h, w, "auto-accepted", "slot="+itoa(int64(idx)))
	return idx, nil
}

// Cancel stops new claims: the quest closes, every currently Free slot is
// refunded, and the refund total is returned. Slots being worked or
// reviewed continue normally.
func (q *SlotsQuest) Cancel(p address, h int64) (int64, error) {
	if p != q.poster {
		return 0, ErrNotPoster
	}
	if q.closed {
		return 0, ErrQuestClosed
	}
	q.closed = true
	var refund int64
	for i := range q.slots {
		if q.slots[i].statusAt(h) == SlotFree {
			q.slots[i].status = SlotRefunded
			refund += q.share
		}
	}
	q.appendEvent(h, p, "cancelled", "")
	return refund, nil
}

// Refund closes the quest past its deadline and frees every Free slot's
// share to the poster. Submitted slots are never refunded — they settle by
// Accept, Reject or ClaimPayout.
func (q *SlotsQuest) Refund(p address, h int64) (int64, error) {
	if p != q.poster {
		return 0, ErrNotPoster
	}
	if h < q.deadline {
		return 0, ErrBeforeDeadline
	}
	q.closed = true
	var refund int64
	for i := range q.slots {
		if q.slots[i].statusAt(h) == SlotFree {
			q.slots[i].status = SlotRefunded
			refund += q.share
		}
	}
	if refund == 0 {
		return 0, ErrNothingToRefund
	}
	q.appendEvent(h, p, "refunded", "")
	return refund, nil
}

// Phase is the display status at height h.
func (q *SlotsQuest) Phase(h int64) string {
	free, live, terminal := 0, 0, 0
	for i := range q.slots {
		st := q.slots[i].statusAt(h)
		switch {
		case st == SlotFree:
			free++
		case st == SlotPaid || st == SlotRefunded:
			terminal++
		default:
			live++
		}
	}
	if !q.closed && h < q.deadline && free > 0 {
		return "open"
	}
	if terminal == len(q.slots) {
		return "done"
	}
	if live > 0 {
		return "in progress"
	}
	return "closed"
}

// Live reports whether any share is still unsettled — the realm's active
// index drops a quest when Live is false.
func (q *SlotsQuest) Live(h int64) bool {
	for i := range q.slots {
		if q.slots[i].status != SlotPaid && q.slots[i].status != SlotRefunded {
			return true
		}
	}
	return false
}

// Escrowed returns the ugnot still held: every unsettled slot's share.
func (q *SlotsQuest) Escrowed() int64 {
	var n int64
	for i := range q.slots {
		if q.slots[i].status != SlotPaid && q.slots[i].status != SlotRefunded {
			n++
		}
	}
	return n * q.share
}

// Getters — values and copies only.
func (q *SlotsQuest) ID() uint64           { return q.id }
func (q *SlotsQuest) Kind() Kind           { return Slots }
func (q *SlotsQuest) Poster() address      { return q.poster }
func (q *SlotsQuest) Title() string        { return q.title }
func (q *SlotsQuest) Spec() string         { return q.spec }
func (q *SlotsQuest) Share() int64         { return q.share }
func (q *SlotsQuest) Total() int64         { return q.share * int64(len(q.slots)) }
func (q *SlotsQuest) LeaseBlocks() int64   { return q.leaseBlocks }
func (q *SlotsQuest) ReviewBlocks() int64  { return q.reviewBlocks }
func (q *SlotsQuest) Deadline() int64      { return q.deadline }
func (q *SlotsQuest) Closed() bool         { return q.closed }
func (q *SlotsQuest) SlotCount() int       { return len(q.slots) }
func (q *SlotsQuest) History() []Event     { return append([]Event(nil), q.history...) }

// Slot returns a value copy of slot idx.
func (q *SlotsQuest) Slot(i int) SlotView {
	s := q.slots[i]
	return SlotView{
		Status:      s.status,
		Worker:      s.worker,
		LeaseEnd:    s.leaseEnd,
		ProofURL:    s.proofURL,
		Note:        s.note,
		SubmittedAt: s.submittedAt,
		AutoPaid:    s.autoPaid,
	}
}

func (q *SlotsQuest) appendEvent(h int64, actor address, action, detail string) {
	q.history = append(q.history, Event{Height: h, Actor: actor, Action: action, Detail: detail})
}

// ── Contest quest ───────────────────────────────────────────────────────

// ContestState is a contest's lifecycle state.
type ContestState int

const (
	ContestRunning ContestState = iota
	ContestAwarded
	ContestSplit
	ContestRefunded
	ContestCancelled
)

func (s ContestState) String() string {
	switch s {
	case ContestRunning:
		return "running"
	case ContestAwarded:
		return "awarded"
	case ContestSplit:
		return "split"
	case ContestRefunded:
		return "refunded"
	case ContestCancelled:
		return "cancelled"
	}
	return "unknown"
}

type entry struct {
	worker       address
	proofURL     string
	note         string
	height       int64
	disqualified bool
	reason       string
}

// EntryView is a copied, read-only snapshot of one contest entry.
type EntryView struct {
	Worker       address
	ProofURL     string
	Note         string
	Height       int64
	Disqualified bool
	Reason       string
}

// ContestQuest is a bounty judged by its poster: up to maxEntries final
// entries, then an award inside the judging window — or, if the poster
// goes quiet, an equal split among valid entries triggerable by anyone.
type ContestQuest struct {
	id           uint64
	poster       address
	title        string
	spec         string
	reward       int64
	reviewBlocks int64
	deadline     int64
	maxEntries   int
	entries      []entry
	winner       int
	state        ContestState
	history      []Event
}

// NewContest validates its inputs and returns a running contest with a
// "posted" event at height h. Deadline uses MinBlocks as the floor (there
// is no lease on a contest).
func NewContest(id uint64, poster address, title, spec string, reward int64, maxEntries int, reviewBlocks, deadline, h int64) (*ContestQuest, error) {
	if err := checkPoster(poster); err != nil {
		return nil, err
	}
	if err := checkTitleSpec(title, spec); err != nil {
		return nil, err
	}
	if reward <= 0 {
		return nil, ErrInvalidReward
	}
	if maxEntries < 1 || maxEntries > MaxEntries {
		return nil, ErrInvalidMaxEntries
	}
	if reward < int64(maxEntries) {
		return nil, ErrRewardTooSmall
	}
	if reviewBlocks < MinBlocks || reviewBlocks > MaxBlocks {
		return nil, ErrInvalidReview
	}
	if deadline <= h+MinBlocks {
		return nil, ErrInvalidDeadline
	}
	q := &ContestQuest{
		id:           id,
		poster:       poster,
		title:        title,
		spec:         spec,
		reward:       reward,
		reviewBlocks: reviewBlocks,
		deadline:     deadline,
		maxEntries:   maxEntries,
		winner:       -1,
	}
	q.appendEvent(h, poster, "posted", "")
	return q, nil
}

// JudgeEnd is the last height the poster may disqualify or award.
func (q *ContestQuest) JudgeEnd() int64 { return q.deadline + q.reviewBlocks }

// Enter files w's proof as a contest entry. Entries are final.
func (q *ContestQuest) Enter(w address, h int64, proofURL, note string) (int, error) {
	if q.state != ContestRunning {
		return -1, ErrQuestClosed
	}
	if h >= q.deadline {
		return -1, ErrPastDeadline
	}
	if w == q.poster {
		return -1, ErrSelfClaim
	}
	for i := range q.entries {
		if q.entries[i].worker == w {
			return -1, ErrAlreadyEntered
		}
	}
	if len(q.entries) >= q.maxEntries {
		return -1, ErrContestFull
	}
	if err := checkProofNote(proofURL, note); err != nil {
		return -1, err
	}
	q.entries = append(q.entries, entry{worker: w, proofURL: proofURL, note: note, height: h})
	q.appendEvent(h, w, "entered", "entry="+itoa(int64(len(q.entries)-1))+" proof="+proofURL)
	return len(q.entries) - 1, nil
}

// Disqualify marks entry idx out of the running; poster only, inside the
// judging window (and while entries are still open).
func (q *ContestQuest) Disqualify(p address, h int64, idx int, reason string) error {
	if p != q.poster {
		return ErrNotPoster
	}
	if q.state != ContestRunning {
		return ErrQuestClosed
	}
	if idx < 0 || idx >= len(q.entries) {
		return ErrBadIndex
	}
	if q.entries[idx].disqualified {
		return ErrEntryDisqualified
	}
	if h > q.JudgeEnd() {
		return ErrJudgingOver
	}
	if len(reason) > MaxNote {
		return ErrReasonTooLong
	}
	q.entries[idx].disqualified = true
	q.entries[idx].reason = reason
	q.appendEvent(h, p, "disqualified", "entry="+itoa(int64(idx))+" reason="+reason)
	return nil
}

// Award picks entry idx as the winner; poster only, inside the judging
// window that opens at the deadline.
func (q *ContestQuest) Award(p address, h int64, idx int) error {
	if p != q.poster {
		return ErrNotPoster
	}
	if q.state == ContestAwarded {
		return ErrWinnerChosen
	}
	if q.state != ContestRunning {
		return ErrQuestClosed
	}
	if h < q.deadline {
		return ErrBeforeDeadline
	}
	if h > q.JudgeEnd() {
		return ErrJudgingOver
	}
	if idx < 0 || idx >= len(q.entries) {
		return ErrBadIndex
	}
	if q.entries[idx].disqualified {
		return ErrEntryDisqualified
	}
	q.winner = idx
	q.state = ContestAwarded
	q.appendEvent(h, p, "awarded", "entry="+itoa(int64(idx)))
	return nil
}

// Split pays every non-disqualified entry an equal share and returns the
// remainder to the poster. Callable by anyone once judging has lapsed.
func (q *ContestQuest) Split(h int64) ([]address, int64, int64, error) {
	if q.state != ContestRunning {
		return nil, 0, 0, ErrQuestClosed
	}
	if h <= q.JudgeEnd() {
		return nil, 0, 0, ErrJudgingNotOver
	}
	payees := make([]address, 0, len(q.entries))
	for i := range q.entries {
		if !q.entries[i].disqualified {
			payees = append(payees, q.entries[i].worker)
		}
	}
	if len(payees) == 0 {
		return nil, 0, 0, ErrNoValidEntries
	}
	share := q.reward / int64(len(payees))
	remainder := q.reward - share*int64(len(payees))
	q.state = ContestSplit
	q.appendEvent(h, "", "split", "entrants="+itoa(int64(len(payees))))
	return payees, share, remainder, nil
}

// Refund returns the whole escrow to the poster once the deadline passed
// and no valid entries remain.
func (q *ContestQuest) Refund(p address, h int64) (int64, error) {
	if p != q.poster {
		return 0, ErrNotPoster
	}
	if q.state != ContestRunning {
		return 0, ErrQuestClosed
	}
	if h < q.deadline {
		return 0, ErrBeforeDeadline
	}
	for i := range q.entries {
		if !q.entries[i].disqualified {
			return 0, ErrHasEntries
		}
	}
	q.state = ContestRefunded
	q.appendEvent(h, p, "refunded", "")
	return q.reward, nil
}

// Cancel withdraws a contest that collected no entries, before its
// deadline, and returns the whole escrow to the poster.
func (q *ContestQuest) Cancel(p address, h int64) (int64, error) {
	if p != q.poster {
		return 0, ErrNotPoster
	}
	if q.state != ContestRunning {
		return 0, ErrQuestClosed
	}
	if h >= q.deadline {
		return 0, ErrPastDeadline
	}
	if len(q.entries) > 0 {
		return 0, ErrHasEntries
	}
	q.state = ContestCancelled
	q.appendEvent(h, p, "cancelled", "")
	return q.reward, nil
}

// Phase is the display status at height h.
func (q *ContestQuest) Phase(h int64) string {
	if q.state == ContestRunning {
		switch {
		case h < q.deadline:
			return "open"
		case h <= q.JudgeEnd():
			return "judging"
		default:
			return "unsettled"
		}
	}
	return q.state.String()
}

// Live reports whether the escrow is still unsettled.
func (q *ContestQuest) Live(h int64) bool { return q.state == ContestRunning }

// Escrowed returns the ugnot still held: the full reward while running.
func (q *ContestQuest) Escrowed() int64 {
	if q.state == ContestRunning {
		return q.reward
	}
	return 0
}

// Getters — values and copies only.
func (q *ContestQuest) ID() uint64          { return q.id }
func (q *ContestQuest) Kind() Kind          { return Contest }
func (q *ContestQuest) Poster() address     { return q.poster }
func (q *ContestQuest) Title() string       { return q.title }
func (q *ContestQuest) Spec() string        { return q.spec }
func (q *ContestQuest) Reward() int64       { return q.reward }
func (q *ContestQuest) ReviewBlocks() int64 { return q.reviewBlocks }
func (q *ContestQuest) Deadline() int64     { return q.deadline }
func (q *ContestQuest) MaxEntries() int     { return q.maxEntries }
func (q *ContestQuest) EntryCount() int     { return len(q.entries) }
func (q *ContestQuest) Winner() int         { return q.winner }
func (q *ContestQuest) State() ContestState { return q.state }
func (q *ContestQuest) History() []Event    { return append([]Event(nil), q.history...) }

// Entry returns a value copy of entry idx.
func (q *ContestQuest) Entry(i int) EntryView {
	e := q.entries[i]
	return EntryView{
		Worker:       e.worker,
		ProofURL:     e.proofURL,
		Note:         e.note,
		Height:       e.height,
		Disqualified: e.disqualified,
		Reason:       e.reason,
	}
}

func (q *ContestQuest) appendEvent(h int64, actor address, action, detail string) {
	q.history = append(q.history, Event{Height: h, Actor: actor, Action: action, Detail: detail})
}

// itoa renders a non-negative int64 (ids, indices, heights are all >= 0 here).
func itoa(v int64) string {
	if v == 0 {
		return "0"
	}
	s := ""
	for v > 0 {
		s = string(rune(48+v%10)) + s
		v /= 10
	}
	return s
}
