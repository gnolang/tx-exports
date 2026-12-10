// Package escrow is a deterministic milestone escrow state machine for
// grants, bounties and freelance contracts.
//
// A funder locks an exact amount for an ordered list of milestones and names
// N reviewers plus a quorum M. A builder claims the vault, delivers each
// milestone in order and submits a proof link. Once M distinct reviewers
// approve the current submission, that milestone's payout is released. Any
// reviewer can send the milestone back for revision, which resets the tally.
// If the deadline passes, the funder can claw back whatever is still
// escrowed, except that a milestone submitted before the deadline keeps a
// ReviewGrace window so reviewers can still pay for delivered work.
//
// The package holds no coins and calls no banker. Every transition returns the
// exact amount the caller must move, so a realm owns custody and this package
// owns the rules. All amounts are int64 ugnot with overflow checks; there is
// no floating point anywhere.
//
// Typical use from a realm:
//
//	v, err := escrow.NewVault(escrow.Params{...})
//	err = v.Claim(builder, time.Now())
//	err = v.Submit(builder, 0, "https://github.com/org/repo/pull/1", time.Now())
//	payout, err := v.Approve(reviewer, 0, time.Now()) // payout > 0 once quorum is reached
package escrow

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

// Limits keep every vault small enough to render and iterate cheaply on-chain.
const (
	MaxMilestones        = 8
	MaxReviewers         = 7
	MaxTitleLen          = 64
	MaxMilestoneTitleLen = 48
	MaxProofLen          = 256
	MaxNoteLen           = 280
	MinDuration          = time.Hour
	MaxDuration          = 365 * 24 * time.Hour
	// ReviewGrace is how long after the deadline reviewers can still settle a
	// milestone that was submitted on time. Clawback waits for it.
	ReviewGrace = 72 * time.Hour

	maxInt64 = int64(9223372036854775807)
)

// Errors returned by the state machine. Realms usually panic with Error().
var (
	ErrInvalidTitle     = errors.New("escrow: title must be 1-64 characters on one line")
	ErrMilestoneCount   = errors.New("escrow: a vault needs 1-8 milestones")
	ErrInvalidMilestone = errors.New("escrow: each milestone must look like <title>=<ugnot>, title 1-48 characters")
	ErrInvalidAmount    = errors.New("escrow: milestone amounts must be positive whole ugnot")
	ErrOverflow         = errors.New("escrow: total amount overflows int64")
	ErrInvalidReviewers = errors.New("escrow: need 1-7 unique, valid reviewer addresses")
	ErrInvalidQuorum    = errors.New("escrow: quorum must be between 1 and the number of reviewers")
	ErrInvalidBuilder   = errors.New("escrow: builder must be a valid address that is neither the funder nor a reviewer")
	ErrInvalidDuration  = errors.New("escrow: deadline must be between 1 hour and 365 days away")
	ErrNotFunder        = errors.New("escrow: only the funder can do this")
	ErrNotBuilder       = errors.New("escrow: only the builder can do this")
	ErrNotReviewer      = errors.New("escrow: only a reviewer can do this")
	ErrNotOpen          = errors.New("escrow: vault is not open for claims")
	ErrNotActive        = errors.New("escrow: vault is not active")
	ErrClosed           = errors.New("escrow: vault is already closed")
	ErrExpired          = errors.New("escrow: vault deadline has passed")
	ErrNotExpired       = errors.New("escrow: vault deadline has not passed yet")
	ErrInGrace          = errors.New("escrow: an on-time submission is still inside its review grace window")
	ErrBadIndex         = errors.New("escrow: no milestone at that index")
	ErrOutOfOrder       = errors.New("escrow: milestones are delivered in order and this is not the current one")
	ErrNotSubmittable   = errors.New("escrow: milestone cannot be submitted in its current state")
	ErrNotSubmitted     = errors.New("escrow: milestone is not awaiting review")
	ErrAlreadyApproved  = errors.New("escrow: reviewer already approved this submission")
	ErrInvalidProof     = errors.New("escrow: proof must be 1-256 characters on one line")
	ErrInvalidNote      = errors.New("escrow: revision note must be 1-280 characters on one line")
)

// VaultStatus is the lifecycle state of a vault.
type VaultStatus int

const (
	VaultOpen       VaultStatus = iota // funded, waiting for a builder to claim
	VaultActive                        // claimed, milestones in progress
	VaultCompleted                     // every milestone released
	VaultCancelled                     // funder cancelled before anyone claimed
	VaultClawedBack                    // deadline passed, remainder refunded
)

func (s VaultStatus) String() string {
	switch s {
	case VaultOpen:
		return "open"
	case VaultActive:
		return "active"
	case VaultCompleted:
		return "completed"
	case VaultCancelled:
		return "cancelled"
	case VaultClawedBack:
		return "clawed back"
	}
	return "unknown"
}

// IsClosed reports whether the vault can no longer move coins.
func (s VaultStatus) IsClosed() bool {
	return s == VaultCompleted || s == VaultCancelled || s == VaultClawedBack
}

// MilestoneStatus is the delivery state of one milestone.
type MilestoneStatus int

const (
	MilestonePending   MilestoneStatus = iota // not delivered yet
	MilestoneSubmitted                        // proof submitted, reviewers voting
	MilestoneDisputed                         // a reviewer asked for a revision
	MilestoneReleased                         // quorum approved, payout sent
	MilestoneRefunded                         // returned to the funder
)

func (s MilestoneStatus) String() string {
	switch s {
	case MilestonePending:
		return "pending"
	case MilestoneSubmitted:
		return "in review"
	case MilestoneDisputed:
		return "revision requested"
	case MilestoneReleased:
		return "released"
	case MilestoneRefunded:
		return "refunded"
	}
	return "unknown"
}

// Spec is a milestone as written by the funder.
type Spec struct {
	Title  string
	Amount int64
}

// Milestone is one deliverable and its payout.
type Milestone struct {
	Title       string
	Amount      int64
	Status      MilestoneStatus
	Proof       string    // latest proof link or reference
	Note        string    // latest revision request
	Approvals   []address // reviewers who approved the latest submission
	Round       int       // number of submissions so far
	SubmittedAt time.Time
	SettledAt   time.Time // released or refunded
}

// Vault is one escrow agreement.
type Vault struct {
	ID         int
	Title      string
	Funder     address
	Builder    address // empty until claimed, unless assigned at creation
	Reviewers  []address
	Quorum     int
	Milestones []*Milestone
	Total      int64
	Released   int64
	Refunded   int64
	Status     VaultStatus
	CreatedAt  time.Time
	ClaimedAt  time.Time
	Deadline   time.Time
	ClosedAt   time.Time
}

// Params describes a new vault.
type Params struct {
	ID         int
	Title      string
	Funder     address
	Builder    address // optional: empty means anyone eligible can claim
	Reviewers  []address
	Quorum     int
	Milestones []Spec
	Now        time.Time
	Duration   time.Duration // deadline = Now + Duration
}

// ParseMilestones reads "Design=1000000|Build=3000000" into specs. The last
// '=' in each item separates the title from the amount, so titles may
// contain '='.
func ParseMilestones(s string) ([]Spec, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil, ErrMilestoneCount
	}
	parts := strings.Split(s, "|")
	if len(parts) > MaxMilestones {
		return nil, ErrMilestoneCount
	}
	specs := make([]Spec, 0, len(parts))
	for _, part := range parts {
		i := strings.LastIndex(part, "=")
		if i < 0 {
			return nil, ErrInvalidMilestone
		}
		title := strings.TrimSpace(part[:i])
		amount, err := parseAmount(strings.TrimSpace(part[i+1:]))
		if err != nil {
			return nil, err
		}
		specs = append(specs, Spec{Title: title, Amount: amount})
	}
	return specs, nil
}

func parseAmount(s string) (int64, error) {
	if s == "" {
		return 0, ErrInvalidAmount
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, ErrInvalidAmount
		}
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n <= 0 {
		return 0, ErrInvalidAmount
	}
	return n, nil
}

// ParseReviewers reads a comma-separated address list.
func ParseReviewers(s string) ([]address, error) {
	s = strings.TrimSpace(s)
	if s == "" {
		return nil, ErrInvalidReviewers
	}
	parts := strings.Split(s, ",")
	out := make([]address, 0, len(parts))
	for _, p := range parts {
		out = append(out, address(strings.TrimSpace(p)))
	}
	if err := validateReviewers(out); err != nil {
		return nil, err
	}
	return out, nil
}

// SumSpecs adds milestone amounts with overflow and sign checks.
func SumSpecs(specs []Spec) (int64, error) {
	var total int64
	for _, sp := range specs {
		if sp.Amount <= 0 {
			return 0, ErrInvalidAmount
		}
		if total > maxInt64-sp.Amount {
			return 0, ErrOverflow
		}
		total += sp.Amount
	}
	return total, nil
}

func validateReviewers(rs []address) error {
	if len(rs) == 0 || len(rs) > MaxReviewers {
		return ErrInvalidReviewers
	}
	seen := map[address]bool{}
	for _, r := range rs {
		if !r.IsValid() || seen[r] {
			return ErrInvalidReviewers
		}
		seen[r] = true
	}
	return nil
}

func validLine(s string, max int) bool {
	return s != "" && len(s) <= max && !strings.ContainsAny(s, "\n\r")
}

// NewVault validates params and returns an open vault. The custodian must
// already hold exactly Total for it.
func NewVault(p Params) (*Vault, error) {
	title := strings.TrimSpace(p.Title)
	if !validLine(title, MaxTitleLen) {
		return nil, ErrInvalidTitle
	}
	if len(p.Milestones) == 0 || len(p.Milestones) > MaxMilestones {
		return nil, ErrMilestoneCount
	}
	if err := validateReviewers(p.Reviewers); err != nil {
		return nil, err
	}
	if p.Quorum < 1 || p.Quorum > len(p.Reviewers) {
		return nil, ErrInvalidQuorum
	}
	if p.Duration < MinDuration || p.Duration > MaxDuration {
		return nil, ErrInvalidDuration
	}
	if !p.Funder.IsValid() {
		return nil, ErrNotFunder
	}
	if p.Builder != "" {
		if !p.Builder.IsValid() || p.Builder == p.Funder || contains(p.Reviewers, p.Builder) {
			return nil, ErrInvalidBuilder
		}
	}
	total, err := SumSpecs(p.Milestones)
	if err != nil {
		return nil, err
	}
	ms := make([]*Milestone, 0, len(p.Milestones))
	for _, sp := range p.Milestones {
		t := strings.TrimSpace(sp.Title)
		if !validLine(t, MaxMilestoneTitleLen) {
			return nil, ErrInvalidMilestone
		}
		ms = append(ms, &Milestone{Title: t, Amount: sp.Amount})
	}
	reviewers := make([]address, len(p.Reviewers))
	copy(reviewers, p.Reviewers)
	return &Vault{
		ID:         p.ID,
		Title:      title,
		Funder:     p.Funder,
		Builder:    p.Builder,
		Reviewers:  reviewers,
		Quorum:     p.Quorum,
		Milestones: ms,
		Total:      total,
		Status:     VaultOpen,
		CreatedAt:  p.Now,
		Deadline:   p.Now.Add(p.Duration),
	}, nil
}

func contains(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// IsReviewer reports whether a is one of the vault's reviewers.
func (v *Vault) IsReviewer(a address) bool { return contains(v.Reviewers, a) }

// Escrowed is what the custodian must still hold for this vault.
func (v *Vault) Escrowed() int64 { return v.Total - v.Released - v.Refunded }

// CurrentIndex is the first milestone not yet released, or -1.
func (v *Vault) CurrentIndex() int {
	for i, m := range v.Milestones {
		if m.Status != MilestoneReleased {
			return i
		}
	}
	return -1
}

// ReleasedCount returns how many milestones have been paid out.
func (v *Vault) ReleasedCount() int {
	n := 0
	for _, m := range v.Milestones {
		if m.Status == MilestoneReleased {
			n++
		}
	}
	return n
}

// IsExpired reports whether now is past the deadline.
func (v *Vault) IsExpired(now time.Time) bool { return now.After(v.Deadline) }

// CanClawback reports whether Clawback would succeed for the funder now.
func (v *Vault) CanClawback(now time.Time) bool {
	return v.clawbackErr(now) == nil
}

func (v *Vault) milestone(idx int) (*Milestone, error) {
	if idx < 0 || idx >= len(v.Milestones) {
		return nil, ErrBadIndex
	}
	return v.Milestones[idx], nil
}

// Claim assigns the builder and starts the work.
func (v *Vault) Claim(caller address, now time.Time) error {
	if v.Status != VaultOpen {
		return ErrNotOpen
	}
	if v.IsExpired(now) {
		return ErrExpired
	}
	if v.Builder != "" {
		if caller != v.Builder {
			return ErrNotBuilder
		}
	} else if caller == v.Funder || v.IsReviewer(caller) || !caller.IsValid() {
		return ErrInvalidBuilder
	}
	v.Builder = caller
	v.Status = VaultActive
	v.ClaimedAt = now
	return nil
}

// Submit records proof for the current milestone and opens review.
func (v *Vault) Submit(caller address, idx int, proof string, now time.Time) error {
	if v.Status != VaultActive {
		return ErrNotActive
	}
	if caller != v.Builder {
		return ErrNotBuilder
	}
	if v.IsExpired(now) {
		return ErrExpired
	}
	m, err := v.milestone(idx)
	if err != nil {
		return err
	}
	if idx != v.CurrentIndex() {
		return ErrOutOfOrder
	}
	if m.Status != MilestonePending && m.Status != MilestoneDisputed {
		return ErrNotSubmittable
	}
	proof = strings.TrimSpace(proof)
	if !validLine(proof, MaxProofLen) {
		return ErrInvalidProof
	}
	m.Status = MilestoneSubmitted
	m.Proof = proof
	m.Approvals = nil
	m.Round++
	m.SubmittedAt = now
	return nil
}

// Approve adds a reviewer vote. It returns the payout to send to the builder
// when this vote reaches quorum, and 0 otherwise.
func (v *Vault) Approve(caller address, idx int, now time.Time) (int64, error) {
	if v.Status != VaultActive {
		return 0, ErrNotActive
	}
	if !v.IsReviewer(caller) {
		return 0, ErrNotReviewer
	}
	m, err := v.milestone(idx)
	if err != nil {
		return 0, err
	}
	if m.Status != MilestoneSubmitted {
		return 0, ErrNotSubmitted
	}
	if contains(m.Approvals, caller) {
		return 0, ErrAlreadyApproved
	}
	m.Approvals = append(m.Approvals, caller)
	if len(m.Approvals) < v.Quorum {
		return 0, nil
	}
	m.Status = MilestoneReleased
	m.SettledAt = now
	nextReleased, err := safeAdd(v.Released, m.Amount)
	if err != nil {
		return 0, err
	}
	v.Released = nextReleased
	if v.CurrentIndex() == -1 {
		v.Status = VaultCompleted
		v.ClosedAt = now
	}
	return m.Amount, nil
}

// RequestRevision sends the current submission back to the builder.
func (v *Vault) RequestRevision(caller address, idx int, note string, now time.Time) error {
	if v.Status != VaultActive {
		return ErrNotActive
	}
	if !v.IsReviewer(caller) {
		return ErrNotReviewer
	}
	m, err := v.milestone(idx)
	if err != nil {
		return err
	}
	if m.Status != MilestoneSubmitted {
		return ErrNotSubmitted
	}
	note = strings.TrimSpace(note)
	if !validLine(note, MaxNoteLen) {
		return ErrInvalidNote
	}
	m.Status = MilestoneDisputed
	m.Note = note
	m.Approvals = nil
	return nil
}

func (v *Vault) clawbackErr(now time.Time) error {
	if v.Status.IsClosed() {
		return ErrClosed
	}
	if !v.IsExpired(now) {
		return ErrNotExpired
	}
	if i := v.CurrentIndex(); i >= 0 {
		m := v.Milestones[i]
		if m.Status == MilestoneSubmitted && !now.After(v.Deadline.Add(ReviewGrace)) {
			return ErrInGrace
		}
	}
	return nil
}

// Clawback refunds everything still escrowed to the funder after the
// deadline (and after the review grace window for on-time submissions).
// It returns the refund amount.
func (v *Vault) Clawback(caller address, now time.Time) (int64, error) {
	if caller != v.Funder {
		return 0, ErrNotFunder
	}
	if err := v.clawbackErr(now); err != nil {
		return 0, err
	}
	refund := v.refundRemaining(now)
	v.Status = VaultClawedBack
	return refund, nil
}

// Cancel refunds an unclaimed vault in full.
func (v *Vault) Cancel(caller address, now time.Time) (int64, error) {
	if caller != v.Funder {
		return 0, ErrNotFunder
	}
	if v.Status != VaultOpen {
		return 0, ErrNotOpen
	}
	refund := v.refundRemaining(now)
	v.Status = VaultCancelled
	return refund, nil
}

func safeAdd(a, b int64) (int64, error) {
	if a < 0 || b < 0 || a > maxInt64-b {
		return 0, ErrOverflow
	}
	return a + b, nil
}

func (v *Vault) refundRemaining(now time.Time) int64 {
	refund := v.Escrowed()
	for _, m := range v.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneRefunded
			m.SettledAt = now
		}
	}
	nextRefunded, err := safeAdd(v.Refunded, refund)
	if err != nil {
		panic(err.Error())
	}
	v.Refunded = nextRefunded
	v.ClosedAt = now
	return refund
}

// CheckInvariants verifies the accounting and voting rules of the vault.
// Realms can call it after each transition and tests call it everywhere.
func (v *Vault) CheckInvariants() error {
	var sum, released, refunded int64
	for _, m := range v.Milestones {
		if m.Amount <= 0 {
			return errors.New("invariant: non-positive milestone amount")
		}
		var err error
		sum, err = safeAdd(sum, m.Amount)
		if err != nil {
			return errors.New("invariant: milestone sum overflows int64")
		}
		switch m.Status {
		case MilestoneReleased:
			released, err = safeAdd(released, m.Amount)
			if err != nil {
				return errors.New("invariant: released sum overflows int64")
			}
			if len(m.Approvals) < v.Quorum {
				return errors.New("invariant: released without quorum")
			}
		case MilestoneRefunded:
			refunded, err = safeAdd(refunded, m.Amount)
			if err != nil {
				return errors.New("invariant: refunded sum overflows int64")
			}
		default:
			if len(m.Approvals) >= v.Quorum {
				return errors.New("invariant: quorum reached but not released")
			}
		}
		seen := map[address]bool{}
		for _, a := range m.Approvals {
			if seen[a] || !v.IsReviewer(a) {
				return errors.New("invariant: invalid or duplicate approval")
			}
			seen[a] = true
		}
	}
	if sum != v.Total {
		return errors.New("invariant: milestone sum differs from total")
	}
	if released != v.Released || refunded != v.Refunded {
		return errors.New("invariant: released or refunded counter drifted")
	}
	if v.Escrowed() < 0 {
		return errors.New("invariant: negative escrow")
	}
	switch v.Status {
	case VaultCompleted:
		if v.Released != v.Total {
			return errors.New("invariant: completed vault not fully released")
		}
	case VaultCancelled, VaultClawedBack:
		if v.Escrowed() != 0 {
			return errors.New("invariant: closed vault still holds funds")
		}
	case VaultOpen:
		if v.Released != 0 || v.Refunded != 0 {
			return errors.New("invariant: open vault already moved funds")
		}
	}
	return nil
}
