// Package security_bounties defines the shared data types and upgrade
// interface for the Gno security bounty program.
//
// The types here are intentionally pure: they are used by the v1 realm and
// by future versioned implementations that the realm can route through its
// upgrade hook.  Payout request records are the exact structure GovDAO (or
// any future owner) must pass when approving a payout; the realm checks each
// record against the moderator-written bounty record before moving any coins.
package security_bounties

import (
	"chain"

	"gno.land/p/moul/authz/v0"
)

// Status is the payment status of a bounty.
type Status string

// Bounty payment status values.
const (
	// StatusUnpaid means the bounty has not been paid out yet and its fields
	// may still be edited or removed by a moderator.
	StatusUnpaid Status = "unpaid"
	// StatusPaid means the bounty has been paid out and is immutable.
	StatusPaid Status = "paid"
)

// Bounty is a snapshot of a bounty record.  Values are returned by copy; the
// realm never exposes a pointer to its live internal state.
type Bounty struct {
	// ID is the unique, monotonic bounty identifier assigned by the realm.
	ID int64

	// Ref is an optional advisory reference such as a GHSA ID or an internal
	// tracking reference.  Several bounties may cite the same Ref.
	Ref string

	// Title, Link and Notes are optional descriptive fields maintained by
	// moderators.
	Title string
	Link  string
	Notes string

	// RecipientName is the display username of the bounty recipient.
	RecipientName string
	// RecipientAddr is the optional payout address.  It may be set later by
	// a moderator, but must be a valid address before a payout can succeed.
	// The first payment binds this username to its address across bounties.
	RecipientAddr address

	// Amount is the full bounty amount in native coins.
	Amount chain.Coins

	// Status is StatusUnpaid or StatusPaid.
	Status Status

	// PaidAt is the block height at which the bounty was paid (0 if unpaid).
	PaidAt int64
	// PaidTo is the address that received the payout (zero if unpaid).
	PaidTo address
	// PayoutID is the ID of the payout batch that paid this bounty (0 if unpaid).
	PayoutID int64
}

// Record is one entry in a payout request.
//
// ID must identify an existing unpaid bounty.  Target must equal the stored
// bounty's recipient address, and Amount must equal the stored bounty's full
// amount.  The realm compares all three fields and aborts the whole payout on
// any mismatch.  A request may pay any subset of unpaid bounties, but each
// bounty may appear at most once.
type Record struct {
	// ID is the existing unpaid bounty identifier.
	ID int64
	// Target is the bounty's stored payout address.
	Target address
	// Amount is the bounty's full coin amount.
	Amount chain.Coins
}

// Payout is a completed, immutable payout batch.
type Payout struct {
	// ID is the payout batch's unique, monotonically assigned identifier.
	ID int64
	// Height is the block height at which the batch executed.
	Height int64
	// Records are the normalized records paid in the batch.
	Records []Record
}

// UpgradeInfo identifies the program described to voters. Capture the realm
// from the live crossing method, and bind it to that method's receiver.
type UpgradeInfo struct {
	// program is the implementation instance this snapshot is bound to.
	program BountyProgram
	// path, version and config are the immutable governance-visible details.
	path, version, config string
}

// NewUpgradeInfo constructs an UpgradeInfo snapshot for program. It must be
// called with the implementation's live crossing cur token, and version and
// config must be non-empty strings describing the implementation and its
// governance-relevant configuration.
func NewUpgradeInfo(_ int, rlm realm, program BountyProgram, version, config string) UpgradeInfo {
	if !rlm.IsCurrent() || rlm.IsUser() || program == nil || version == "" || config == "" {
		panic("missing upgrade identity or configuration")
	}
	return UpgradeInfo{program: program, path: rlm.PkgPath(), version: version, config: config}
}

// Details rejects an unrelated or embedded program's description.
func (i UpgradeInfo) Details(program BountyProgram) (path, version, config string) {
	if i.program == nil || i.program != program {
		panic("upgrade identity does not match implementation")
	}
	return i.path, i.version, i.config
}

// BountyProgram is a trusted replacement implementation. Use a pointer
// receiver. UpgradeInfo and Render are crossing methods. Mutations receive
// the proxy's live realm token as data; check rlm.IsCurrent() and authorize
// rlm.Previous(). Never retain the token or a banker derived from it.
//
// The router keeps a rollback copy of successful writes. Implementations
// must migrate existing records, preserve IDs and perform each requested
// change exactly once, with no side effects on error. Proposal callbacks
// stay in v1 so calls always receive the funded proxy's realm token.
type BountyProgram interface {
	// UpgradeInfo returns a snapshot of the implementation realm path, version
	// and all configuration relevant to governance. It must be read-only.
	UpgradeInfo(cur realm) UpgradeInfo

	// Render renders the browsable markdown interface for the given path.
	Render(cur realm, path string) string

	// Read-only views.

	// BountyCount returns the number of live bounties.
	BountyCount() int64
	// GetBounty returns a snapshot of bounty id and whether it exists.
	GetBounty(id int64) (Bounty, bool)
	// ListBounties returns up to count bounties starting at offset.
	ListBounties(offset, count int) []Bounty
	// PayoutCount returns the number of payout batches.
	PayoutCount() int64
	// GetPayout returns a snapshot of payout id and whether it exists.
	GetPayout(id int64) (Payout, bool)
	// ListPayouts returns up to count payout batches starting at offset.
	ListPayouts(offset, count int) []Payout
	// ModeratorCount returns the number of configured moderators.
	ModeratorCount() int64
	// GetModerators returns all configured moderator addresses.
	GetModerators() []address
	// IsModerator reports whether addr is a configured moderator.
	IsModerator(addr address) bool
	// Outline returns the program's moderator-editable outline.
	Outline() string
	// Authority returns a human-readable description of the owner authority.
	Authority() string

	// Moderator actions.

	// AddBounty creates a bounty and returns its new ID.
	AddBounty(_ int, rlm realm, ref, title, link, notes, recipientName string, recipientAddr address, amount chain.Coins) (int64, error)
	// UpdateBounty replaces an unpaid bounty's editable fields.
	UpdateBounty(_ int, rlm realm, id int64, ref, title, link, notes, recipientName string, recipientAddr address, amount chain.Coins) error
	// RemoveBounty removes an unpaid bounty.
	RemoveBounty(_ int, rlm realm, id int64) error
	// SetOutline replaces the program outline.
	SetOutline(_ int, rlm realm, outline string) error

	// Owner actions.

	// AddModerator adds addr to the moderator set.
	AddModerator(_ int, rlm realm, addr address) error
	// RemoveModerator removes addr from the moderator set.
	RemoveModerator(_ int, rlm realm, addr address) error
	// TransferOwnership replaces the implementation's owner authority.
	TransferOwnership(_ int, rlm realm, newAuthority authz.Authority) error
	// Payout executes an atomic payout batch validated by the router.
	Payout(_ int, rlm realm, records []Record) error
}
