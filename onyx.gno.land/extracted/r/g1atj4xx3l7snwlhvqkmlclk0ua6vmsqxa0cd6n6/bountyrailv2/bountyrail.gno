// Package bountyrail is the BountyRail contribution marketplace realm.
//
// Phase 3 implements funding verification, escrow accounting and
// one-time settlement (blueprint §5, §9). Phase 4 implements submission
// review: one live submission per developer per bounty, approve/reject
// with a recorded reason, and the Phase 6 dispute seam on release.
// Phase 5 wires the Contribution Passport to settlement: releaseReward
// updates the developer's profile (Completed, TotalEarned) only on a
// verified release, so the Passport derives from settled work alone.
// Phase 8 (hardening) adds deadline enforcement on submit/open,
// transition heights on the Bounty record (funded/opened/closed), and
// the ListBounties read helper for the frontend's marketplace list.
//
// Funding verification follows the documented Gno pattern
// (docs/resources/effective-gno.md "Verifying inbound Coin payments" and
// gno-security-guide.md §5.5): a funding call must come directly from an
// EOA — cur.Previous().IsUserCall() — and the attached send envelope,
// unsafe.OriginSend(), must equal exactly the bounty budget in ugnot.
// With a direct EOA caller the -send coins are guaranteed to have landed
// at this realm's address, so OriginSend and receipt agree. IsUser() is
// NOT used: it accepts maketx-run ephemeral realms, which can consume
// the envelope before calling us and bypass the check. Payment flow is
// push-only (no transferFrom exists in Gno); the OriginSend check +
// IsUserCall guard is the only pattern available.
//
// Caller identity follows current Gno convention: crossing functions read
// the caller from cur.Previous().Address() (see docs/resources/
// effective-gno.md and gno-interrealm.md in the Gno repo). Time is block
// height: Gno v1.8.1 exposes no wall-clock API, so Deadline and CreatedAt
// are block heights (chain/runtime.ChainHeight).
//
// Deploy path note: the realm deploys under the owner's address namespace,
// gno.land/r/g1atj4xx3l7snwlhvqkmlclk0ua6vmsqxa0cd6n6/bountyrailv2 (Onyx testnet).
// Local gnodev loads it at the same module path (see README).
package bountyrailv2

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// ---------------------------------------------------------------------------
// Statuses
// ---------------------------------------------------------------------------

// BountyStatus is the lifecycle state of a bounty.
// Draft -> Funded -> Open -> Submitted -> Approved -> Paid (see blueprint §5).
// Closed and Disputed are terminal/locking states.
type BountyStatus string

const (
	StatusDraft     BountyStatus = "draft"
	StatusFunded    BountyStatus = "funded"
	StatusOpen      BountyStatus = "open"
	StatusSubmitted BountyStatus = "submitted"
	StatusApproved  BountyStatus = "approved"
	StatusPaid      BountyStatus = "paid"
	StatusClosed    BountyStatus = "closed"
	StatusDisputed  BountyStatus = "disputed"
)

// SubmissionStatus is the state of one developer's submission.
type SubmissionStatus string

const (
	SubPending  SubmissionStatus = "pending"
	SubApproved SubmissionStatus = "approved"
	SubRejected SubmissionStatus = "rejected"
	SubDisputed SubmissionStatus = "disputed"
)

// Input limits. Title, description and criteria already had on-chain
// caps (200 / 5000 / 5000); skills was the one unbounded field, so it
// gets the same treatment here and in the frontend forms: 500 characters
// for the comma-joined skills string.
const maxSkillsLength = 500

// ---------------------------------------------------------------------------
// State types
// ---------------------------------------------------------------------------

// Bounty is a funded task published by a project owner.
// Transition heights (Phase 8): FundedAt / OpenedAt / ClosedAt record
// the block height of each lifecycle transition (0 = never happened),
// so the activity feed can date funding, opening and closing instead
// of showing them as undated status-derived events. Settlement already
// carries its own PaidAt on the Settlement record.
type Bounty struct {
	ID           int
	Owner        address
	Reviewer     address
	Title        string
	Description  string
	Skills       string // comma-separated skills
	Budget       int64  // ugnot
	Deadline     int64  // block height by which work must be submitted
	Criteria     string
	Status       BountyStatus
	FundedAmount int64 // ugnot actually received; verified in Phase 3
	CreatedAt    int64 // block height at creation
	FundedAt     int64 // block height funded (0 = never)
	OpenedAt     int64 // block height opened for submissions (0 = never)
	ClosedAt     int64 // block height closed or refunded (0 = never)
}

// Submission is one developer's contribution to a bounty.
type Submission struct {
	ID           int
	BountyID     int
	Developer    address
	EvidenceHash string // content hash of the evidence (IPFS CID or sha256)
	EvidenceRef  string // human-readable evidence link/reference
	Status       SubmissionStatus
	Reason       string // reviewer reason for approve/reject
	CreatedAt    int64 // block height at submission
	DecidedAt    int64 // block height at decision
}

// DisputeStatus is the state of one challenge to a rejection.
type DisputeStatus string

const (
	DisputeOpen       DisputeStatus = "open"
	DisputeUpheld     DisputeStatus = "upheld"
	DisputeOverturned DisputeStatus = "overturned"
)

// Dispute is one developer's challenge to a reviewer's rejection
// (Phase 6). A dispute exists only for a rejected submission: the
// developer claims the rejection was wrong, and the bounty owner —
// who appointed the reviewer and holds the escrow — resolves it.
// The resolver is the bounty owner for the MVP: the reviewer cannot
// judge their own decision, and a dedicated resolver role (named at
// bounty creation, or a DAO) is future work. The resolution is binary:
// uphold the rejection (work stays rejected, escrow intact) or overturn
// it (the submission becomes approved and releasable).
//
// PrevBountyStatus is the bounty status the dispute interrupted
// (Submitted, or Approved when another submission had already won).
// Resolving an upheld dispute restores it, so the bounty resumes
// exactly where it was.
type Dispute struct {
	ID               int
	SubmissionID     int
	BountyID         int
	Disputer         address // the rejected developer
	Reason           string  // why the developer disputes the rejection
	Status           DisputeStatus
	Resolution       string       // the resolver's reason
	PrevBountyStatus BountyStatus // bounty status before the dispute opened
	OpenedAt         int64        // block height the dispute opened
	ResolvedAt       int64        // block height the dispute resolved (0 while open)
}

// Settlement is the on-chain record of one escrow release. It is the
// idempotency guard for one-time settlement: a second release for the
// same submission is refused because this record already exists.
type Settlement struct {
	ID           int
	SubmissionID int
	BountyID     int
	Recipient    address // the approved developer who was paid
	Amount       int64   // ugnot released
	PaidAt       int64   // block height at release
}

// DeveloperProfile is the Contribution Passport record for one developer.
// It is updated only after verified approval + settlement (Phase 5).
type DeveloperProfile struct {
	Address     address
	Completed   int   // bounties completed and settled
	TotalEarned int64 // ugnot earned from settled bounties
	Submissions int   // total submissions made
}

// ---------------------------------------------------------------------------
// Realm state
// ---------------------------------------------------------------------------

var bounties []*Bounty
var submissions []*Submission
var settlements []*Settlement
var profiles []*DeveloperProfile
var disputes []*Dispute

// ---------------------------------------------------------------------------
// Internal helpers (pure logic; crossing wrappers add the caller)
// ---------------------------------------------------------------------------

func findBounty(id int) (*Bounty, error) {
	for _, b := range bounties {
		if b.ID == id {
			return b, nil
		}
	}
	return nil, errBountyNotFound
}

func findSubmission(id int) (*Submission, error) {
	for _, s := range submissions {
		if s.ID == id {
			return s, nil
		}
	}
	return nil, errSubmissionNotFound
}

func findSettlement(submissionID int) (*Settlement, error) {
	for _, st := range settlements {
		if st.SubmissionID == submissionID {
			return st, nil
		}
	}
	return nil, errSettlementNotFound
}

func findDispute(id int) (*Dispute, error) {
	for _, d := range disputes {
		if d.ID == id {
			return d, nil
		}
	}
	return nil, errDisputeNotFound
}

// findOpenDisputeForSubmission returns the open dispute on a submission,
// or nil when none is open (a resolved dispute is history, not a lock).
func findOpenDisputeForSubmission(submissionID int) *Dispute {
	for _, d := range disputes {
		if d.SubmissionID == submissionID && d.Status == DisputeOpen {
			return d
		}
	}
	return nil
}

// findOpenDisputeForBounty returns the open dispute on a bounty, or nil.
// Only one dispute may be open on a bounty at a time: a second dispute
// would need to restore a bounty status that is itself Disputed, so the
// first dispute must resolve before another can open.
func findOpenDisputeForBounty(bountyID int) *Dispute {
	for _, d := range disputes {
		if d.BountyID == bountyID && d.Status == DisputeOpen {
			return d
		}
	}
	return nil
}

func findProfile(addr address) *DeveloperProfile {
	for _, p := range profiles {
		if p.Address == addr {
			return p
		}
	}
	return nil
}

func getOrCreateProfile(addr address) *DeveloperProfile {
	if p := findProfile(addr); p != nil {
		return p
	}
	p := &DeveloperProfile{Address: addr}
	profiles = append(profiles, p)
	return p
}

func hasPendingSubmission(bountyID int) bool {
	for _, s := range submissions {
		if s.BountyID == bountyID && s.Status == SubPending {
			return true
		}
	}
	return false
}

// hasLiveSubmissionBy reports whether a developer already has a submission
// on this bounty that is still undecided (pending) or contested
// (disputed). A rejected submission is decided: the developer may submit
// again with corrected work. An approved submission ends the bounty for
// everyone (the bounty leaves Open/Submitted), so it cannot collide.
func hasLiveSubmissionBy(bountyID int, developer address) bool {
	for _, s := range submissions {
		if s.BountyID == bountyID && s.Developer == developer &&
			(s.Status == SubPending || s.Status == SubDisputed) {
			return true
		}
	}
	return false
}

func createBounty(caller address, title, description, skills string, budget, deadline int64, criteria string, reviewer address) (int, error) {
	if strings.TrimSpace(title) == "" {
		return 0, errEmptyTitle
	}
	if len(title) > 200 || len(description) > 5000 || len(criteria) > 5000 || len(skills) > maxSkillsLength {
		return 0, errInputTooLong
	}
	if budget <= 0 {
		return 0, errBadBudget
	}
	if deadline <= now() {
		return 0, errBadDeadline
	}
	if reviewer == "" {
		return 0, errNoReviewer
	}
	// Reviewer independence: the owner decides disputes, so the owner
	// must not also be the reviewer who makes the first decision.
	if reviewer == caller {
		return 0, errSelfReview
	}
	id := len(bounties) + 1
	b := &Bounty{
		ID:           id,
		Owner:        caller,
		Reviewer:     reviewer,
		Title:        title,
		Description:  description,
		Skills:       skills,
		Budget:       budget,
		Deadline:     deadline,
		Criteria:     criteria,
		Status:       StatusDraft,
		FundedAmount: 0,
		CreatedAt:    now(),
	}
	bounties = append(bounties, b)
	return id, nil
}

func updateBounty(caller address, id int, title, description, skills, criteria string, deadline int64) error {
	b, err := findBounty(id)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotOwner
	}
	// Only before work begins: no submissions may exist yet. This check
	// comes first so the error names the real reason (work began) rather
	// than the resulting status.
	for _, s := range submissions {
		if s.BountyID == id {
			return errWorkBegun
		}
	}
	if b.Status != StatusDraft && b.Status != StatusFunded {
		return errBadStatus
	}
	if strings.TrimSpace(title) == "" {
		return errEmptyTitle
	}
	if len(title) > 200 || len(description) > 5000 || len(criteria) > 5000 || len(skills) > maxSkillsLength {
		return errInputTooLong
	}
	if deadline <= now() {
		return errBadDeadline
	}
	b.Title = title
	b.Description = description
	b.Skills = skills
	b.Criteria = criteria
	b.Deadline = deadline
	return nil
}

func closeBounty(caller address, id int) error {
	b, err := findBounty(id)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotOwner
	}
	if b.Status == StatusPaid || b.Status == StatusClosed {
		return errBadStatus
	}
	// Protect active submissions and escrow: refuse while one is pending.
	if hasPendingSubmission(id) {
		return errPendingSubmission
	}
	// A bounty holding escrow cannot be closed: closing would strand the
	// funds in the realm with no payout path. The owner must refund the
	// escrow first (RefundBounty), which closes the bounty.
	if b.FundedAmount > 0 {
		return errEscrowHeld
	}
	b.Status = StatusClosed
	b.ClosedAt = now()
	return nil
}

func submitContribution(caller address, bountyID int, evidenceHash, evidenceRef string) (int, error) {
	b, err := findBounty(bountyID)
	if err != nil {
		return 0, err
	}
	if b.Status != StatusOpen && b.Status != StatusSubmitted {
		return 0, errNotOpen
	}
	// Deadline enforcement (Phase 8, blueprint §9: "expired ... bounty
	// submissions" are rejected). The deadline is a block height; once
	// the chain has passed it, no new work is accepted — even though the
	// bounty is still nominally Open. Work submitted before the
	// deadline may still be reviewed and paid afterwards: approval,
	// rejection and release do not check the deadline.
	if now() > b.Deadline {
		return 0, errDeadlinePassed
	}
	if strings.TrimSpace(evidenceHash) == "" && strings.TrimSpace(evidenceRef) == "" {
		return 0, errNoEvidence
	}
	if len(evidenceHash) > 200 || len(evidenceRef) > 500 {
		return 0, errInputTooLong
	}
	// One live submission per developer per bounty (blueprint §9:
	// "duplicate actions" are rejected). A rejected submission is
	// decided, so the same developer may submit corrected work after a
	// rejection; other developers are unaffected.
	if hasLiveSubmissionBy(bountyID, caller) {
		return 0, errDuplicateSubmission
	}
	id := len(submissions) + 1
	s := &Submission{
		ID:           id,
		BountyID:     bountyID,
		Developer:    caller,
		EvidenceHash: evidenceHash,
		EvidenceRef:  evidenceRef,
		Status:       SubPending,
		CreatedAt:    now(),
	}
	submissions = append(submissions, s)
	p := getOrCreateProfile(caller)
	p.Submissions++
	if b.Status == StatusOpen {
		b.Status = StatusSubmitted
	}
	return id, nil
}

func approveContribution(caller address, submissionID int, reason string) error {
	s, err := findSubmission(submissionID)
	if err != nil {
		return err
	}
	if s.Status != SubPending {
		return errBadStatus
	}
	b, err := findBounty(s.BountyID)
	if err != nil {
		return err
	}
	if b.Reviewer != caller {
		return errNotReviewer
	}
	if b.Status == StatusDisputed {
		return errDisputed
	}
	// Single-winner MVP (blueprint §5): approval is only valid while the
	// bounty is still undecided (Submitted). Once one submission is
	// approved — or the bounty is Paid/Closed — no further approval may
	// flip its state back.
	if b.Status != StatusSubmitted {
		return errBadStatus
	}
	if len(reason) > 1000 {
		return errInputTooLong
	}
	s.Status = SubApproved
	s.Reason = reason
	s.DecidedAt = now()
	b.Status = StatusApproved
	// Settlement (escrow release) happens in Phase 3 via ReleaseReward;
	// approval alone never pays.
	return nil
}

func rejectContribution(caller address, submissionID int, reason string) error {
	s, err := findSubmission(submissionID)
	if err != nil {
		return err
	}
	if s.Status != SubPending {
		return errBadStatus
	}
	b, err := findBounty(s.BountyID)
	if err != nil {
		return err
	}
	if b.Reviewer != caller {
		return errNotReviewer
	}
	// Like approveContribution: no new decisions while a dispute is
	// open — the resolver settles the contested state first.
	if b.Status == StatusDisputed {
		return errDisputed
	}
	if len(reason) > 1000 {
		return errInputTooLong
	}
	s.Status = SubRejected
	s.Reason = reason
	s.DecidedAt = now()
	// A rejection does not release escrow and does not close the bounty:
	// other submissions may still be reviewed, and a dispute may follow.
	return nil
}

// ---------------------------------------------------------------------------
// Funding and escrow (Phase 3)
// ---------------------------------------------------------------------------

// fundBounty moves a Draft bounty to Funded once the owner has sent
// exactly the budget. `sent` is the send envelope the crossing wrapper
// read with unsafe.OriginSend() — the wrapper also enforces the direct
// EOA caller guard (see FundBounty), which is what makes the envelope a
// proof of receipt: with a direct EOA caller the -send coins are
// guaranteed to have landed at this realm's address.
//
// Exactness is deliberate: underpayment, overpayment and wrong
// denominations are all rejected before any state changes, so the escrow
// always holds exactly Budget ugnot — never dust, never a shortfall —
// and no funds are ever locked in the realm by a malformed funding tx.
func fundBounty(caller address, id int, sent chain.Coins) error {
	b, err := findBounty(id)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotOwner
	}
	if b.Status != StatusDraft {
		return errBadStatus
	}
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != b.Budget {
		return errBadFunding
	}
	b.FundedAmount = b.Budget
	b.FundedAt = now()
	b.Status = StatusFunded
	return nil
}

// openBounty moves a Funded bounty to Open so developers can submit work.
// Only the owner may open it, and only from Funded.
func openBounty(caller address, id int) error {
	b, err := findBounty(id)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotOwner
	}
	if b.Status != StatusFunded {
		return errBadStatus
	}
	// Opening a bounty whose deadline already passed would create a
	// bounty nobody can submit to (submit refuses expired bounties).
	// The owner can extend the deadline first — UpdateBounty is allowed
	// while Funded — then open.
	if now() > b.Deadline {
		return errDeadlinePassed
	}
	b.OpenedAt = now()
	b.Status = StatusOpen
	return nil
}

// releaseReward pays the escrowed budget to the approved developer of a
// submission, exactly once. The caller is not restricted: the payment can
// only ever go to the submission's developer, and the settlement record
// plus the bounty moving to Paid make a second release impossible — so
// there is no griefing angle in letting anyone trigger it.
//
// The payout uses a RealmSend banker bound to the live cur: it spends
// from the realm's own escrow balance (the funded ugnot sitting in the
// realm account). The banker is constructed fresh inside this call and
// never stored, so no spending capability outlives the transaction.
func releaseReward(cur realm, submissionID int) error {
	s, err := findSubmission(submissionID)
	if err != nil {
		return err
	}
	b, err := findBounty(s.BountyID)
	if err != nil {
		return err
	}
	// Phase 6 seam (dispute lock): a disputed bounty must never pay
	// out, whatever the submission's state. Checked first so the refusal
	// always names the dispute, not a generic bad status.
	if b.Status == StatusDisputed {
		return errDisputed
	}
	if s.Status != SubApproved {
		return errNotApproved
	}
	if _, err := findSettlement(submissionID); err == nil {
		return errAlreadyPaid
	}
	if b.Status != StatusApproved {
		return errBadStatus
	}
	if b.FundedAmount != b.Budget {
		return errBadStatus
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), s.Developer, chain.NewCoins(chain.NewCoin("ugnot", b.Budget)))
	settlements = append(settlements, &Settlement{
		ID:           len(settlements) + 1,
		SubmissionID: s.ID,
		BountyID:     b.ID,
		Recipient:    s.Developer,
		Amount:       b.Budget,
		PaidAt:       now(),
	})
	// Settlement-linked reputation (Phase 5): the developer's Passport
	// record updates only here — on verified settlement, never on
	// submission or approval alone. A rejected or merely approved (but
	// unpaid) submission never touches Completed or TotalEarned.
	p := getOrCreateProfile(s.Developer)
	p.Completed++
	p.TotalEarned += b.Budget
	b.FundedAmount = 0
	b.Status = StatusPaid
	return nil
}

// refundBounty returns the escrow to the owner and closes the bounty.
// It is the only way to unwind a funded bounty: closing a bounty that
// holds escrow is refused (see closeBounty), so funds can never be
// stranded in the realm.
//
// Allowed only while no payout is owed: a pending submission means work
// is in flight, and an approved submission means the developer must be
// paid via ReleaseReward instead. Rejected submissions do not block a
// refund.
func refundBounty(cur realm, id int) error {
	caller := cur.Previous().Address()
	b, err := findBounty(id)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotOwner
	}
	if b.Status != StatusFunded && b.Status != StatusOpen && b.Status != StatusSubmitted {
		return errBadStatus
	}
	if hasPendingSubmission(id) {
		return errPendingSubmission
	}
	for _, s := range submissions {
		if s.BountyID == id && s.Status == SubApproved {
			return errBadStatus
		}
	}
	if b.FundedAmount <= 0 {
		return errBadStatus
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), b.Owner, chain.NewCoins(chain.NewCoin("ugnot", b.FundedAmount)))
	b.FundedAmount = 0
	b.Status = StatusClosed
	b.ClosedAt = now()
	return nil
}

// ---------------------------------------------------------------------------
// Disputes (Phase 6)
// ---------------------------------------------------------------------------

// openDispute lets the developer of a rejected submission challenge the
// rejection. The dispute rule, stated plainly:
//
//   - Only a REJECTED submission can be disputed, and only by its own
//     developer. An approved submission is on its way to payment — the
//     developer has no grievance — and the bounty owner appointed the
//     reviewer, so the owner does not get to second-guess their own
//     reviewer's approval. A pending submission has no decision to
//     challenge yet, and a settled (paid) submission is final.
//   - The bounty must still be in play (Submitted, or Approved because
//     another submission won). A Paid or Closed bounty has no escrow
//     left to argue over, and a bounty that is already Disputed has a
//     lock in force — one open dispute per bounty.
//   - Opening the dispute locks settlement: the bounty moves to
//     Disputed (its previous status is saved on the dispute record),
//     the submission moves to Disputed, and the developer cannot
//     resubmit while the dispute is open (hasLiveSubmissionBy treats
//     a disputed submission as live).
//   - A resolved dispute is final: the same submission cannot be
//     challenged a second time, even after an uphold returns it to
//     Rejected. The developer may still submit corrected work.
func openDispute(caller address, submissionID int, reason string) (int, error) {
	s, err := findSubmission(submissionID)
	if err != nil {
		return 0, err
	}
	if s.Status != SubRejected {
		return 0, errBadStatus
	}
	if s.Developer != caller {
		return 0, errNotDisputer
	}
	b, err := findBounty(s.BountyID)
	if err != nil {
		return 0, err
	}
	if b.Status != StatusSubmitted && b.Status != StatusApproved {
		return 0, errBadStatus
	}
	if findOpenDisputeForSubmission(submissionID) != nil {
		return 0, errAlreadyDisputed
	}
	if findOpenDisputeForBounty(s.BountyID) != nil {
		return 0, errAlreadyDisputed
	}
	// A resolved dispute is final: the developer may not challenge the
	// same submission a second time after the resolver has ruled.
	for _, d := range disputes {
		if d.SubmissionID == submissionID {
			return 0, errAlreadyDisputed
		}
	}
	if strings.TrimSpace(reason) == "" {
		return 0, errEmptyReason
	}
	if len(reason) > 1000 {
		return 0, errInputTooLong
	}
	id := len(disputes) + 1
	d := &Dispute{
		ID:               id,
		SubmissionID:     s.ID,
		BountyID:         b.ID,
		Disputer:         caller,
		Reason:           reason,
		Status:           DisputeOpen,
		PrevBountyStatus: b.Status,
		OpenedAt:         now(),
	}
	disputes = append(disputes, d)
	s.Status = SubDisputed
	b.Status = StatusDisputed
	return id, nil
}

// resolveDispute settles an open dispute. Only the bounty owner may
// resolve — the owner appointed the reviewer and holds the escrow, and
// the reviewer cannot judge their own decision (see the Dispute type
// comment for the MVP resolver choice).
//
//   - Uphold (overturn = false): the rejection stands. The submission
//     returns to Rejected (the developer may submit corrected work
//     again), the bounty returns to its pre-dispute status, and the
//     escrow is untouched.
//   - Overturn (overturn = true): the rejection was wrong. The
//     submission becomes Approved with the resolver's reason as the
//     operative decision reason (the reviewer's rejection reason stays
//     on the dispute record), and the bounty becomes Approved so the
//     reward can be released exactly once. Overturn is refused when
//     another submission on the bounty is already approved: the MVP is
//     single-winner, and two approved submissions cannot both be paid.
func resolveDispute(caller address, disputeID int, overturn bool, reason string) error {
	d, err := findDispute(disputeID)
	if err != nil {
		return err
	}
	if d.Status != DisputeOpen {
		return errBadStatus
	}
	b, err := findBounty(d.BountyID)
	if err != nil {
		return err
	}
	if b.Owner != caller {
		return errNotResolver
	}
	if strings.TrimSpace(reason) == "" {
		return errEmptyReason
	}
	if len(reason) > 1000 {
		return errInputTooLong
	}
	s, err := findSubmission(d.SubmissionID)
	if err != nil {
		return err
	}
	if overturn {
		for _, other := range submissions {
			if other.BountyID == b.ID && other.ID != s.ID && other.Status == SubApproved {
				return errAlreadyApproved
			}
		}
		s.Status = SubApproved
		s.Reason = reason
		s.DecidedAt = now()
		b.Status = StatusApproved
		d.Status = DisputeOverturned
	} else {
		s.Status = SubRejected
		s.DecidedAt = now()
		b.Status = d.PrevBountyStatus
		d.Status = DisputeUpheld
	}
	d.Resolution = reason
	d.ResolvedAt = now()
	return nil
}

// ---------------------------------------------------------------------------
// Crossing functions (transaction entry points)
// ---------------------------------------------------------------------------

// CreateBounty creates a bounty in Draft status. Funding (Phase 3) moves it
// to Funded, and opening it for work moves it to Open.
func CreateBounty(cur realm, title, description, skills string, budget, deadline int64, criteria string, reviewer address) int {
	id, err := createBounty(cur.Previous().Address(), title, description, skills, budget, deadline, criteria, reviewer)
	if err != nil {
		panic(err)
	}
	return id
}

// UpdateBounty lets only the owner edit permitted fields before work begins.
func UpdateBounty(cur realm, id int, title, description, skills, criteria string, deadline int64) {
	if err := updateBounty(cur.Previous().Address(), id, title, description, skills, criteria, deadline); err != nil {
		panic(err)
	}
}

// CloseBounty closes an open bounty. Refused while a submission is pending.
func CloseBounty(cur realm, id int) {
	if err := closeBounty(cur.Previous().Address(), id); err != nil {
		panic(err)
	}
}

// SubmitContribution records a developer's work with an evidence reference
// or content hash.
func SubmitContribution(cur realm, bountyID int, evidenceHash, evidenceRef string) int {
	id, err := submitContribution(cur.Previous().Address(), bountyID, evidenceHash, evidenceRef)
	if err != nil {
		panic(err)
	}
	return id
}

// ApproveContribution lets the authorized reviewer approve a pending
// submission with a reason. Approval alone does not pay; settlement is a
// separate step.
func ApproveContribution(cur realm, submissionID int, reason string) {
	if err := approveContribution(cur.Previous().Address(), submissionID, reason); err != nil {
		panic(err)
	}
}

// RejectContribution lets the authorized reviewer reject with a reason.
func RejectContribution(cur realm, submissionID int, reason string) {
	if err := rejectContribution(cur.Previous().Address(), submissionID, reason); err != nil {
		panic(err)
	}
}

// FundBounty funds a Draft bounty with exactly its budget in ugnot.
//
// Payment verification (see the package comment): the caller must be a
// direct EOA — cur.Previous().IsUserCall() — so the -send coins attached
// to this transaction are guaranteed to have landed at this realm's
// address, and unsafe.OriginSend() is then a proof of receipt, not just
// a claim. A code realm or maketx-run script in between would fail the
// guard, so it cannot pass the check with coins it kept for itself.
func FundBounty(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic(errNotEOA)
	}
	if err := fundBounty(cur.Previous().Address(), id, unsafe.OriginSend()); err != nil {
		panic(err)
	}
}

// OpenBounty opens a Funded bounty for submissions.
func OpenBounty(cur realm, id int) {
	if err := openBounty(cur.Previous().Address(), id); err != nil {
		panic(err)
	}
}

// ReleaseReward releases the escrowed budget to the approved developer
// of a submission, exactly once. Anyone may trigger it: the payment can
// only go to that developer, and the settlement record makes a second
// release impossible.
func ReleaseReward(cur realm, submissionID int) {
	if err := releaseReward(cur, submissionID); err != nil {
		panic(err)
	}
}

// RefundBounty returns the escrow to the bounty owner and closes the
// bounty. Refused while a submission is pending or approved.
func RefundBounty(cur realm, id int) {
	if err := refundBounty(cur, id); err != nil {
		panic(err)
	}
}

// OpenDispute lets the developer of a rejected submission challenge the
// rejection. Only that developer may open it, and only while the bounty
// is still in play. Opening the dispute locks settlement until it is
// resolved.
func OpenDispute(cur realm, submissionID int, reason string) int {
	id, err := openDispute(cur.Previous().Address(), submissionID, reason)
	if err != nil {
		panic(err)
	}
	return id
}

// ResolveDispute settles an open dispute. Only the bounty owner may
// resolve it. overturn = true approves the disputed submission (the
// rejection was wrong); overturn = false upholds the rejection.
func ResolveDispute(cur realm, disputeID int, overturn bool, reason string) {
	if err := resolveDispute(cur.Previous().Address(), disputeID, overturn, reason); err != nil {
		panic(err)
	}
}

// ---------------------------------------------------------------------------
// Read-only queries
// ---------------------------------------------------------------------------

// GetBounty returns a copy of the bounty with the given ID.
func GetBounty(id int) Bounty {
	b, err := findBounty(id)
	if err != nil {
		panic(err)
	}
	return *b
}

// GetBountyCount returns the number of bounties created so far.
func GetBountyCount() int {
	return len(bounties)
}

// ListBounties returns a page of bounties in creation order (Phase 8).
// It replaces the frontend's 1 + 2N read pattern (count, then one
// qeval + qobject per bounty) with a single qeval. Bounds are enforced
// on-chain: offset clamps to 0, limit defaults to 10 when <= 0 and caps
// at 100, so a caller can never ask the chain to serialise an unbounded
// slice. The returned values are copies, like GetBounty.
func ListBounties(offset, limit int) []Bounty {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = 10
	}
	if limit > 100 {
		limit = 100
	}
	if offset >= len(bounties) {
		return []Bounty{}
	}
	end := offset + limit
	if end > len(bounties) {
		end = len(bounties)
	}
	out := make([]Bounty, 0, end-offset)
	for _, b := range bounties[offset:end] {
		out = append(out, *b)
	}
	return out
}

// GetSubmission returns a copy of the submission with the given ID.
func GetSubmission(id int) Submission {
	s, err := findSubmission(id)
	if err != nil {
		panic(err)
	}
	return *s
}

// GetSubmissionCount returns the number of submissions recorded so far.
func GetSubmissionCount() int {
	return len(submissions)
}

// GetSettlement returns the settlement record for a submission.
func GetSettlement(submissionID int) Settlement {
	st, err := findSettlement(submissionID)
	if err != nil {
		panic(err)
	}
	return *st
}

// GetSettlementCount returns the number of escrow releases recorded so far.
func GetSettlementCount() int {
	return len(settlements)
}

// GetDispute returns a copy of the dispute with the given ID.
func GetDispute(id int) Dispute {
	d, err := findDispute(id)
	if err != nil {
		panic(err)
	}
	return *d
}

// GetDisputeCount returns the number of disputes opened so far.
func GetDisputeCount() int {
	return len(disputes)
}

// GetDisputeBySubmission returns the open dispute on a submission.
// It panics when no dispute is open for it — callers that only want to
// know whether one exists should treat the failure as "none".
func GetDisputeBySubmission(submissionID int) Dispute {
	d := findOpenDisputeForSubmission(submissionID)
	if d == nil {
		panic(errDisputeNotFound)
	}
	return *d
}

// GetDeveloperProfile returns the Contribution Passport record for an
// address. A zero record is returned for developers with no history yet.
func GetDeveloperProfile(addr address) DeveloperProfile {
	if p := findProfile(addr); p != nil {
		return *p
	}
	return DeveloperProfile{Address: addr}
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------

// Render returns a Markdown summary for gnoweb. It prints counts only:
// user-supplied strings (titles, descriptions) are never written into
// rendered output (see the Gno security guide: Render input is
// attacker-controlled).
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# BountyRail\n\n")
	sb.WriteString("Proof of Work. Proof of Contribution. Fair Rewards.\n\n")
	sb.WriteString("Bounties: " + strconv.Itoa(len(bounties)) + " · Submissions: " + strconv.Itoa(len(submissions)) + " · Settled: " + strconv.Itoa(len(settlements)) + "\n")
	return sb.String()
}

// now returns the current block height (Gno v1.8.1 exposes no wall-clock API).
func now() int64 {
	return runtime.ChainHeight()
}
