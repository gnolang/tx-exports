package kinlock

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1ysmk55202gxjkzxvgv8gzkdkm8a6axfzc4qe8x/kinlock/policy/v1"
)

// Role of a member inside a circle.
type Role int

const (
	RoleMember Role = iota
	RoleAdmin
)

func (r Role) String() string {
	if r == RoleAdmin {
		return "admin"
	}
	return "member"
}

// Member is a family member, identified by the wallet they joined with.
// Money paid to this member always goes to Addr.
type Member struct {
	ID       uint64
	Addr     address
	Handle   string
	Role     Role
	JoinedAt time.Time
	Active   bool

	// Fast-path accounting.
	WindowStart time.Time
	WindowSpent int64
}

// ReqKind is what a request asks for.
type ReqKind int

const (
	KindWithdraw ReqKind = iota
	KindAddMember
	KindRemoveMember
	KindChangeAddress
	KindChangePolicy
	KindUnfreeze
)

func (k ReqKind) String() string {
	switch k {
	case KindWithdraw:
		return "withdraw"
	case KindAddMember:
		return "add member"
	case KindRemoveMember:
		return "remove member"
	case KindChangeAddress:
		return "change wallet"
	case KindChangePolicy:
		return "change rules"
	case KindUnfreeze:
		return "unfreeze"
	}
	return "unknown"
}

// ReqStatus is where a request is in its lifecycle. Expired is computed on
// read from CreatedAt + RequestTTL, never stored.
type ReqStatus int

const (
	StatusPending ReqStatus = iota
	StatusExecuted
	StatusVetoed
	StatusCancelled
	StatusExpired
)

func (s ReqStatus) String() string {
	switch s {
	case StatusPending:
		return "pending"
	case StatusExecuted:
		return "executed"
	case StatusVetoed:
		return "vetoed"
	case StatusCancelled:
		return "cancelled"
	case StatusExpired:
		return "expired"
	}
	return "unknown"
}

// Request is a protected action waiting for approvals and a cool-off.
// A withdraw request has no recipient field on purpose: it always pays the
// requester's registered address at execution time.
type Request struct {
	ID        uint64
	Kind      ReqKind
	Requester *Member
	Amount    int64          // KindWithdraw, ugnot
	Reason    string         // KindWithdraw
	Target    *Member        // KindRemoveMember, KindChangeAddress
	NewAddr   address        // KindAddMember, KindChangeAddress
	NewHandle string         // KindAddMember
	NewPolicy *policy.Policy // KindChangePolicy
	Fast      bool           // paid immediately via the fast path
	CreatedAt time.Time
	UnlockAt  time.Time
	Approvals *avl.Tree // member ID key -> true
	Status    ReqStatus
	VetoedBy  *Member
	DoneAt    time.Time
}

// StatusAt returns the request status, treating stale pending requests as expired.
func (r *Request) StatusAt(now time.Time) ReqStatus {
	if r.Status == StatusPending && !now.Before(r.CreatedAt.Add(RequestTTL)) {
		return StatusExpired
	}
	return r.Status
}

// CheckStatus is the state of a "prove it's you" check.
type CheckStatus int

const (
	CheckPending CheckStatus = iota
	CheckConfirmed
	CheckExpired
)

func (s CheckStatus) String() string {
	switch s {
	case CheckPending:
		return "waiting"
	case CheckConfirmed:
		return "confirmed"
	case CheckExpired:
		return "not confirmed"
	}
	return "unknown"
}

// Check asks Target to prove, by signing with their own key, that they are
// really the person on the phone.
type Check struct {
	ID          uint64
	Asker       *Member
	Target      *Member
	CreatedAt   time.Time
	ExpiresAt   time.Time
	ConfirmedAt time.Time
	Confirmed   bool
}

// StatusAt computes the check status at now.
func (c *Check) StatusAt(now time.Time) CheckStatus {
	if c.Confirmed {
		return CheckConfirmed
	}
	if !now.Before(c.ExpiresAt) {
		return CheckExpired
	}
	return CheckPending
}

// Invite lets a specific address join. It is usable only once Ready.
type Invite struct {
	Addr   address
	Handle string
	Ready  bool
	ReqID  uint64 // add-member request, 0 if invited during setup
}

// LogEntry is one line of a circle's activity log.
type LogEntry struct {
	At    time.Time
	Actor string
	Text  string
}

// Circle is one family's shared pot and its rules.
type Circle struct {
	ID          uint64
	Name        string
	CreatedAt   time.Time
	SetupUntil  time.Time // admin may invite directly before this
	Policy      policy.Policy
	Balance     int64
	FrozenUntil time.Time

	Members     *avl.Tree // address string -> *Member
	MembersByID *avl.Tree // padded id -> *Member
	Invites     *avl.Tree // address string -> *Invite
	Requests    *avl.Tree // padded id -> *Request
	Checks      *avl.Tree // padded id -> *Check
	Log         []LogEntry

	NextMemberID uint64
	NextReqID    uint64
	NextCheckID  uint64
}

func (c *Circle) Frozen(now time.Time) bool {
	return now.Before(c.FrozenUntil)
}

func (c *Circle) InSetup(now time.Time) bool {
	return now.Before(c.SetupUntil)
}

func padID(id uint64) string {
	return ufmt.Sprintf("%010d", id)
}
