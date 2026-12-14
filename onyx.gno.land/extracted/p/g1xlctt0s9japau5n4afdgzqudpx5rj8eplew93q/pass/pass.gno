// Package pass implements the Wristband access-pass state machine.
//
// A pass has an owner, an optional delegate, an expiry, and a venue scope.
// Status is always computed from the current block time; it is never stored.
// The package is pure: it has no realm imports and never reads the clock.
// Callers pass `now` so the same code runs in tests, realms, and renders.
package pass

import "errors"

// Status is the computed state of a pass at a given time.
type Status int

const (
	Active Status = iota
	Lent
	Expired
	Revoked
)

// String returns the lowercase name used in JSON and Markdown.
func (s Status) String() string {
	switch s {
	case Active:
		return "active"
	case Lent:
		return "lent"
	case Expired:
		return "expired"
	case Revoked:
		return "revoked"
	default:
		return "unknown"
	}
}

// Policy describes issuer-wide pass defaults.
type Policy struct {
	DurationSeconds      int64
	Delegable            bool
	MaxDelegationSeconds int64
	PriceUGNOT           int64
}

// Pass is the stored state of one access pass.
type Pass struct {
	passID       string
	ownerAddr    address
	delegateAddr address
	issued       int64
	expires      int64
	delegatedEnd int64
	revokedFlag  bool
	scope        string
}

// View is a read-only snapshot of a pass at a point in time.
type View struct {
	ID                    string
	Owner                 address
	Delegate              address
	Status                Status
	IssuedAt              int64
	ExpiresAt             int64
	DelegatedUntil        int64
	VenueScope            string
	SecondsLeft           int64
	DelegationSecondsLeft int64
	Holder                address
	HolderRole            string
}

// New validates and creates a pass.
func New(id string, owner address, now, durationSeconds int64, venueScope string) (*Pass, error) {
	if id == "" {
		return nil, errors.New("pass: empty id")
	}
	if owner == address("") {
		return nil, errors.New("pass: empty owner")
	}
	if durationSeconds <= 0 {
		return nil, errors.New("pass: duration must be positive")
	}
	if venueScope == "" {
		return nil, errors.New("pass: empty venue scope")
	}
	return &Pass{
		passID:    id,
		ownerAddr: owner,
		issued:    now,
		expires:   now + durationSeconds,
		scope:     venueScope,
	}, nil
}

// ID returns the pass identifier.
func (p *Pass) ID() string {
	return p.passID
}

// Owner returns the pass owner.
func (p *Pass) Owner() address {
	return p.ownerAddr
}

// DelegateAddress returns the current delegate, or the zero address.
func (p *Pass) DelegateAddress() address {
	return p.delegateAddr
}

// IssuedAt returns the issue timestamp.
func (p *Pass) IssuedAt() int64 {
	return p.issued
}

// ExpiresAt returns the expiry timestamp.
func (p *Pass) ExpiresAt() int64 {
	return p.expires
}

// DelegatedUntil returns the delegation end timestamp.
func (p *Pass) DelegatedUntil() int64 {
	return p.delegatedEnd
}

// Revoked reports whether the pass was permanently revoked.
func (p *Pass) Revoked() bool {
	return p.revokedFlag
}

// VenueScope returns "*" or the single venue ID the pass is scoped to.
func (p *Pass) VenueScope() string {
	return p.scope
}

// StatusAt computes the status at `now`.
// Revoked wins, then expiry, then an unexpired delegation window.
func (p *Pass) StatusAt(now int64) Status {
	if p.revokedFlag {
		return Revoked
	}
	if now >= p.expires {
		return Expired
	}
	if p.delegateAddr != address("") && now < p.delegatedEnd {
		return Lent
	}
	return Active
}

// IsValid reports whether `addr` may use this pass at `venueID` at `now`.
// The owner is suspended while the pass is lent; the delegate is the only
// valid holder during the delegation window.
func (p *Pass) IsValid(addr address, venueID string, now int64) bool {
	if addr == address("") {
		return false
	}
	if p.scope != "*" && p.scope != venueID {
		return false
	}
	switch p.StatusAt(now) {
	case Active:
		return addr == p.ownerAddr
	case Lent:
		return addr == p.delegateAddr
	default:
		return false
	}
}

// Delegate starts an exclusive delegation window ending at `until`.
// The caller is responsible for owner-only and policy checks.
func (p *Pass) Delegate(to address, now, until int64) error {
	if to == address("") {
		return errors.New("pass: empty delegate")
	}
	if to == p.ownerAddr {
		return errors.New("pass: delegate is the owner")
	}
	if until <= now {
		return errors.New("pass: delegation must end in the future")
	}
	if until > p.expires {
		return errors.New("pass: delegation outlives the pass")
	}
	if p.StatusAt(now) != Active {
		return errors.New("pass: not active")
	}
	p.delegateAddr = to
	p.delegatedEnd = until
	return nil
}

// Recall clears the delegation. The caller is responsible for owner-only checks.
func (p *Pass) Recall(now int64) error {
	switch p.StatusAt(now) {
	case Active, Lent:
		p.delegateAddr = address("")
		p.delegatedEnd = 0
		return nil
	default:
		return errors.New("pass: not active")
	}
}

// Revoke permanently closes the pass and clears any delegation.
// The caller is responsible for owner-only checks.
func (p *Pass) Revoke() error {
	if p.revokedFlag {
		return errors.New("pass: already revoked")
	}
	p.revokedFlag = true
	p.delegateAddr = address("")
	p.delegatedEnd = 0
	return nil
}

// ViewAt returns a value snapshot at `now`.
func (p *Pass) ViewAt(now int64) View {
	status := p.StatusAt(now)
	holder := p.ownerAddr
	role := "none"
	switch status {
	case Active:
		role = "owner"
	case Lent:
		holder = p.delegateAddr
		role = "delegate"
	}

	secondsLeft := p.expires - now
	if secondsLeft < 0 {
		secondsLeft = 0
	}

	delegationLeft := int64(0)
	if status == Lent {
		delegationLeft = p.delegatedEnd - now
		if delegationLeft < 0 {
			delegationLeft = 0
		}
	}

	return View{
		ID:                    p.passID,
		Owner:                 p.ownerAddr,
		Delegate:              p.delegateAddr,
		Status:                status,
		IssuedAt:              p.issued,
		ExpiresAt:             p.expires,
		DelegatedUntil:        p.delegatedEnd,
		VenueScope:            p.scope,
		SecondsLeft:           secondsLeft,
		DelegationSecondsLeft: delegationLeft,
		Holder:                holder,
		HolderRole:            role,
	}
}
