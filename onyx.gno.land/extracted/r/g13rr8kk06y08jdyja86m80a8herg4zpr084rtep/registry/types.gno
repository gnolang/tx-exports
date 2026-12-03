package registry

import (
	"time"

	"gno.land/p/nt/avl/v0"
)

// Internal storage types. None of these are ever returned to callers:
// public reads convert them into the *View value types in read.gno.

type guild struct {
	id          string
	name        string
	description string
	owner       address
	createdBy   address
	createdAt   time.Time
	createdH    int64

	// maintainers: address string -> *maintainer (current set only).
	maintainers *avl.Tree
	// events: append-only membership/ownership history.
	events []membershipEvent

	// contributions / attests: padID -> true, this guild's records in order.
	contributions *avl.Tree
	attests       *avl.Tree
	// byContributor: address string -> []int attestation IDs (in order).
	byContributor *avl.Tree
}

type maintainer struct {
	addr    address
	addedBy address
	addedAt time.Time
	addedH  int64
}

// Membership event actions.
const (
	EventGuildCreated      = "guild-created"
	EventMaintainerAdded   = "maintainer-added"
	EventMaintainerRemoved = "maintainer-removed"
	EventOwnerTransferred  = "ownership-transferred"
)

type membershipEvent struct {
	action  string
	subject address
	actor   address
	at      time.Time
	height  int64
}

// Contribution statuses.
const (
	ContributionPending  = "pending"
	ContributionAttested = "attested"
	ContributionRejected = "rejected"
)

type contribution struct {
	id          int
	guildID     string
	contributor address
	repo        string
	repoURL     string
	prNumber    int
	mergeCommit string
	submittedAt time.Time
	submittedH  int64

	status        string
	reviewedBy    address
	reviewedAt    time.Time
	reviewedH     int64
	rejectReason  string
	attestationID int // 0 when not attested
}

// attestation is written once and never modified afterwards.
type attestation struct {
	id             int
	guildID        string
	contributionID int
	contributor    address
	issuer         address
	repo           string
	repoURL        string
	prNumber       int
	mergeCommit    string
	note           string
	issuedAt       time.Time
	issuedH        int64
}

// revocation is a separate, append-only record pointing at an attestation.
type revocation struct {
	id            int
	attestationID int
	guildID       string
	revoker       address
	reason        string
	revokedAt     time.Time
	revokedH      int64
}

// Attestation statuses exposed through the public interface.
const (
	StatusValid   = "valid"
	StatusRevoked = "revoked"
)
