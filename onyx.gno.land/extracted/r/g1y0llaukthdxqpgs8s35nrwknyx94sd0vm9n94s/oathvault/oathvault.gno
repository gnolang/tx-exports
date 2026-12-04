// Package oathvault implements OathVault, a multi-milestone native ugnot escrow
// realm for Gno.land with on-chain SHA-256 deliverable proofs, neutral arbiter
// basis-point dispute splits, deterministic block-height timeout refunds, and
// real-time on-chain solvency verification.
package oathvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strings"

	"gno.land/p/g1y0llaukthdxqpgs8s35nrwknyx94sd0vm9n94s/oathmath"
)

const (
	DenomUGNOT = "ugnot"

	StatusActive    = "ACTIVE"
	StatusDisputed  = "DISPUTED"
	StatusCompleted = "COMPLETED"
	StatusResolved  = "RESOLVED"
	StatusRefunded  = "REFUNDED"

	MilestonePending   = "PENDING"
	MilestoneSubmitted = "SUBMITTED"
	MilestoneReleased  = "RELEASED"
	MilestoneSettled   = "SETTLED"

	MinDurationBlocks int64 = 10
	MaxDurationBlocks int64 = 10_000_000
	MaxTitleLen             = 100
	MaxSummaryLen           = 240
	MaxURILen               = 200
	MaxNoteLen              = 240

	realmPkgPath = "gno.land/r/g1y0llaukthdxqpgs8s35nrwknyx94sd0vm9n94s/oathvault"
	realmURLPath = "/r/g1y0llaukthdxqpgs8s35nrwknyx94sd0vm9n94s/oathvault"
)

var (
	ErrDirectUserCallOnly   = errors.New("oathvault: only direct user calls are accepted")
	ErrUnexpectedCoins      = errors.New("oathvault: this action does not accept attached coins")
	ErrInvalidContractor    = errors.New("oathvault: invalid contractor address")
	ErrInvalidArbiter       = errors.New("oathvault: invalid arbiter address")
	ErrDuplicateRoles       = errors.New("oathvault: buyer, contractor, and arbiter must be three distinct addresses")
	ErrInvalidTitle         = errors.New("oathvault: title must be 1 to 100 characters")
	ErrSummaryTooLong       = errors.New("oathvault: summary exceeds 240 characters")
	ErrInvalidDuration      = errors.New("oathvault: durationBlocks must be between 10 and 10000000")
	ErrExactDepositRequired = errors.New("oathvault: send exact ugnot sum matching milestone specs")
	ErrUnknownEscrow        = errors.New("oathvault: escrow id not found")
	ErrInvalidMilestoneIdx  = errors.New("oathvault: milestone index out of range")
	ErrEscrowNotActive      = errors.New("oathvault: escrow is not active")
	ErrEscrowNotDisputed    = errors.New("oathvault: escrow is not in disputed state")
	ErrNotBuyer             = errors.New("oathvault: only the buyer can call this action")
	ErrNotContractor        = errors.New("oathvault: only the contractor can call this action")
	ErrNotArbiter           = errors.New("oathvault: only the designated arbiter can resolve disputes")
	ErrNotParty             = errors.New("oathvault: only buyer or contractor can raise a dispute")
	ErrMilestoneClosed      = errors.New("oathvault: milestone already released or settled")
	ErrInvalidProofURI      = errors.New("oathvault: proofURI must be 1 to 200 characters")
	ErrInvalidSHA256        = errors.New("oathvault: artifactSHA256 must be empty or 64 hex chars")
	ErrNoteTooLong          = errors.New("oathvault: note exceeds 240 characters")
	ErrEmptyReason          = errors.New("oathvault: reason or ruling cannot be empty")
	ErrNothingRemaining     = errors.New("oathvault: no remaining ugnot balance in escrow")
	ErrDeadlineNotReached   = errors.New("oathvault: timeout deadline block height not reached yet")
	ErrInsufficientVault    = errors.New("oathvault: vault balance below requested payout")
)

// Milestone represents one deliverable tranche inside an escrow engagement.
type Milestone struct {
	Index           int
	Title           string
	Amount          int64 // ugnot
	Status          string
	ProofURI        string
	ArtifactSHA256  string
	DeliveryNote    string
	SubmittedHeight int64
	ReleasedHeight  int64
}

// AuditEvent is an immutable on-chain ledger entry for every state transition.
type AuditEvent struct {
	Height int64
	Actor  address
	Action string
	Amount int64
	Note   string
}

// Escrow holds state and accounting for a multi-milestone ugnot contract.
type Escrow struct {
	ID                  int
	Title               string
	Summary             string
	Buyer               address
	Contractor          address
	Arbiter             address
	TotalAmount         int64
	ReleasedAmount      int64
	RefundedAmount      int64
	CreatedHeight       int64
	DeadlineHeight      int64
	Status              string
	DisputeReason       string
	DisputeRaisedBy     address
	RulingNote          string
	RulingContractorBps int64
	Milestones          []*Milestone
	Events              []*AuditEvent
}

// Remaining returns unreleased and unrefunded ugnot still locked for this escrow.
func (e *Escrow) Remaining() int64 {
	return e.TotalAmount - e.ReleasedAmount - e.RefundedAmount
}

var (
	escrows        []*Escrow
	nextID         int
	totalDeposited int64
	totalReleased  int64
	totalRefunded  int64
	totalDisputes  int
	totalResolved  int
)

func init() {
	initState()
	initRouter()
}

func initState() {
	escrows = nil
	nextID = 1
	totalDeposited = 0
	totalReleased = 0
	totalRefunded = 0
	totalDisputes = 0
	totalResolved = 0
}

func requireDirectUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic(ErrDirectUserCallOnly)
	}
	return cur.Previous().Address()
}

func requireNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic(ErrUnexpectedCoins)
	}
}

func mustGetEscrow(id int) *Escrow {
	if id < 1 || id > len(escrows) {
		panic(ErrUnknownEscrow)
	}
	return escrows[id-1]
}

func (e *Escrow) appendEvent(actor address, action string, amount int64, note string) {
	e.Events = append(e.Events, &AuditEvent{
		Height: runtime.ChainHeight(),
		Actor:  actor,
		Action: action,
		Amount: amount,
		Note:   note,
	})
}

func sendVaultCoins(cur realm, recipient address, amount int64) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if bk.GetCoin(realmAddr, DenomUGNOT) < amount {
		panic(ErrInsufficientVault)
	}
	bk.SendCoins(realmAddr, recipient, chain.NewCoins(chain.NewCoin(DenomUGNOT, amount)))
}

// CreateEscrow opens a funded multi-milestone escrow backed 1:1 by attached ugnot.
// milestoneSpecs uses pipe-delimited "Title:ugnotAmount" segments (1 to 6 milestones).
func CreateEscrow(
	cur realm,
	contractor address,
	arbiter address,
	title string,
	summary string,
	durationBlocks int64,
	milestoneSpecs string,
) int {
	buyer := requireDirectUser(cur)

	if !contractor.IsValid() {
		panic(ErrInvalidContractor)
	}
	if !arbiter.IsValid() {
		panic(ErrInvalidArbiter)
	}
	if buyer == contractor || buyer == arbiter || contractor == arbiter {
		panic(ErrDuplicateRoles)
	}

	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic(ErrInvalidTitle)
	}
	summary = strings.TrimSpace(summary)
	if len(summary) > MaxSummaryLen {
		panic(ErrSummaryTooLong)
	}
	if durationBlocks < MinDurationBlocks || durationBlocks > MaxDurationBlocks {
		panic(ErrInvalidDuration)
	}

	specs, totalAmount, err := oathmath.ParseMilestoneSpecs(milestoneSpecs)
	if err != nil {
		panic(err)
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT || sent[0].Amount != totalAmount {
		panic(ErrExactDepositRequired)
	}

	nowHeight := runtime.ChainHeight()
	milestones := make([]*Milestone, len(specs))
	for i, sp := range specs {
		milestones[i] = &Milestone{
			Index:  i,
			Title:  sp.Title,
			Amount: sp.Amount,
			Status: MilestonePending,
		}
	}

	id := nextID
	nextID++

	e := &Escrow{
		ID:             id,
		Title:          title,
		Summary:        summary,
		Buyer:          buyer,
		Contractor:     contractor,
		Arbiter:        arbiter,
		TotalAmount:    totalAmount,
		CreatedHeight:  nowHeight,
		DeadlineHeight: nowHeight + durationBlocks,
		Status:         StatusActive,
		Milestones:     milestones,
	}
	e.appendEvent(buyer, "CREATED", totalAmount, "Funded escrow with "+oathmath.FormatGNOT(totalAmount))

	escrows = append(escrows, e)
	totalDeposited += totalAmount
	return id
}

// SubmitDeliverable records a contractor deliverable URI and optional SHA-256 digest on-chain.
func SubmitDeliverable(
	cur realm,
	escrowID int,
	milestoneIdx int,
	proofURI string,
	artifactSHA256 string,
	note string,
) {
	caller := requireDirectUser(cur)
	requireNoCoins()

	e := mustGetEscrow(escrowID)
	if e.Status != StatusActive {
		panic(ErrEscrowNotActive)
	}
	if caller != e.Contractor {
		panic(ErrNotContractor)
	}
	if milestoneIdx < 0 || milestoneIdx >= len(e.Milestones) {
		panic(ErrInvalidMilestoneIdx)
	}

	m := e.Milestones[milestoneIdx]
	if m.Status == MilestoneReleased || m.Status == MilestoneSettled {
		panic(ErrMilestoneClosed)
	}

	proofURI = strings.TrimSpace(proofURI)
	if len(proofURI) == 0 || len(proofURI) > MaxURILen {
		panic(ErrInvalidProofURI)
	}
	artifactSHA256 = strings.ToLower(strings.TrimSpace(artifactSHA256))
	if !oathmath.ValidateSHA256(artifactSHA256) {
		panic(ErrInvalidSHA256)
	}
	note = strings.TrimSpace(note)
	if len(note) > MaxNoteLen {
		panic(ErrNoteTooLong)
	}

	m.ProofURI = proofURI
	m.ArtifactSHA256 = artifactSHA256
	m.DeliveryNote = note
	m.SubmittedHeight = runtime.ChainHeight()
	m.Status = MilestoneSubmitted

	e.appendEvent(caller, "DELIVERABLE_SUBMITTED", m.Amount, m.Title+": "+proofURI)
}

// ReleaseMilestone approves a milestone and transfers its exact ugnot tranche to the contractor.
func ReleaseMilestone(cur realm, escrowID int, milestoneIdx int) {
	caller := requireDirectUser(cur)
	requireNoCoins()

	e := mustGetEscrow(escrowID)
	if e.Status != StatusActive {
		panic(ErrEscrowNotActive)
	}
	if caller != e.Buyer {
		panic(ErrNotBuyer)
	}
	if milestoneIdx < 0 || milestoneIdx >= len(e.Milestones) {
		panic(ErrInvalidMilestoneIdx)
	}

	m := e.Milestones[milestoneIdx]
	if m.Status == MilestoneReleased || m.Status == MilestoneSettled {
		panic(ErrMilestoneClosed)
	}

	payout := m.Amount
	// Effects before external coin transfer (strict CEI).
	m.Status = MilestoneReleased
	m.ReleasedHeight = runtime.ChainHeight()
	e.ReleasedAmount += payout
	totalReleased += payout
	if e.Remaining() == 0 {
		e.Status = StatusCompleted
	}
	e.appendEvent(caller, "MILESTONE_RELEASED", payout, "Released "+m.Title+" ("+oathmath.FormatGNOT(payout)+")")

	sendVaultCoins(cur, e.Contractor, payout)
}

// RaiseDispute freezes an active escrow for adjudication by the designated arbiter.
func RaiseDispute(cur realm, escrowID int, reason string) {
	caller := requireDirectUser(cur)
	requireNoCoins()

	e := mustGetEscrow(escrowID)
	if e.Status != StatusActive {
		panic(ErrEscrowNotActive)
	}
	if caller != e.Buyer && caller != e.Contractor {
		panic(ErrNotParty)
	}
	if e.Remaining() <= 0 {
		panic(ErrNothingRemaining)
	}

	reason = strings.TrimSpace(reason)
	if len(reason) == 0 || len(reason) > MaxNoteLen {
		panic(ErrEmptyReason)
	}

	e.Status = StatusDisputed
	e.DisputeReason = reason
	e.DisputeRaisedBy = caller
	totalDisputes++
	e.appendEvent(caller, "DISPUTE_RAISED", e.Remaining(), reason)
}

// ResolveDispute lets the designated arbiter split the remaining locked ugnot between
// contractor (contractorBps out of 10000) and buyer with zero dust.
func ResolveDispute(cur realm, escrowID int, contractorBps int64, ruling string) {
	caller := requireDirectUser(cur)
	requireNoCoins()

	e := mustGetEscrow(escrowID)
	if e.Status != StatusDisputed {
		panic(ErrEscrowNotDisputed)
	}
	if caller != e.Arbiter {
		panic(ErrNotArbiter)
	}

	ruling = strings.TrimSpace(ruling)
	if len(ruling) == 0 || len(ruling) > MaxNoteLen {
		panic(ErrEmptyReason)
	}

	remaining := e.Remaining()
	if remaining <= 0 {
		panic(ErrNothingRemaining)
	}

	toContractor, toBuyer, err := oathmath.ComputeSplit(remaining, contractorBps)
	if err != nil {
		panic(err)
	}

	// Effects before external coin transfers (strict CEI).
	e.Status = StatusResolved
	e.RulingNote = ruling
	e.RulingContractorBps = contractorBps
	e.ReleasedAmount += toContractor
	e.RefundedAmount += toBuyer
	totalReleased += toContractor
	totalRefunded += toBuyer
	totalResolved++

	for _, m := range e.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneSettled
		}
	}
	e.appendEvent(caller, "DISPUTE_RESOLVED", remaining, ruling)

	sendVaultCoins(cur, e.Contractor, toContractor)
	sendVaultCoins(cur, e.Buyer, toBuyer)
}

// ClaimTimeoutRefund lets the buyer reclaim all remaining unreleased ugnot once
// the contract's block deadline has passed and no dispute is active.
func ClaimTimeoutRefund(cur realm, escrowID int) {
	caller := requireDirectUser(cur)
	requireNoCoins()

	e := mustGetEscrow(escrowID)
	if e.Status != StatusActive {
		panic(ErrEscrowNotActive)
	}
	if caller != e.Buyer {
		panic(ErrNotBuyer)
	}
	if runtime.ChainHeight() < e.DeadlineHeight {
		panic(ErrDeadlineNotReached)
	}

	remaining := e.Remaining()
	if remaining <= 0 {
		panic(ErrNothingRemaining)
	}

	// Effects before external coin transfer (strict CEI).
	e.Status = StatusRefunded
	e.RefundedAmount += remaining
	totalRefunded += remaining
	for _, m := range e.Milestones {
		if m.Status != MilestoneReleased {
			m.Status = MilestoneSettled
		}
	}
	e.appendEvent(caller, "TIMEOUT_REFUNDED", remaining, "Refunded remaining "+oathmath.FormatGNOT(remaining)+" after deadline")

	sendVaultCoins(cur, e.Buyer, remaining)
}

// Count returns total escrows created on OathVault.
func Count() int {
	return len(escrows)
}

// TotalDeposited returns cumulative ugnot deposited across all escrows.
func TotalDeposited() int64 {
	return totalDeposited
}

// TotalReleased returns cumulative ugnot paid out to contractors.
func TotalReleased() int64 {
	return totalReleased
}

// TotalRefunded returns cumulative ugnot refunded to buyers.
func TotalRefunded() int64 {
	return totalRefunded
}

// TotalLocked returns exact ugnot liability currently held in escrow.
func TotalLocked() int64 {
	return totalDeposited - totalReleased - totalRefunded
}

// VaultBalance reads the realm's actual on-chain ugnot balance from the readonly banker.
func VaultBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(realmPkgPath), DenomUGNOT)
}

// IsSolvent returns true when actual on-chain vault coins cover 100% of locked escrow liabilities.
func IsSolvent() bool {
	return VaultBalance() >= TotalLocked()
}

// GetEscrow returns a read-only pointer to an escrow by ID if it exists.
func GetEscrow(id int) (*Escrow, bool) {
	if id < 1 || id > len(escrows) {
		return nil, false
	}
	return escrows[id-1], true
}

