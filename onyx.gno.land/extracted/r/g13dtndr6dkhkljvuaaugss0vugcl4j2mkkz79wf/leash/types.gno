package leash

import (
	"errors"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	lp "gno.land/p/g13dtndr6dkhkljvuaaugss0vugcl4j2mkkz79wf/leashpolicy"
)

const (
	Denom            = "ugnot"
	MinDeposit int64 = 1_000_000
	MaxPayees        = 20
	RecentOnHome     = 10
	LogPageSize      = 50
)

type Status uint8

const (
	StatusActive Status = iota
	StatusPaused
	StatusRevoked
	StatusExpired
)

func (s Status) String() string {
	switch s {
	case StatusActive:
		return "active"
	case StatusPaused:
		return "paused"
	case StatusRevoked:
		return "revoked"
	case StatusExpired:
		return "expired"
	}
	return "unknown"
}

type Payee struct {
	Addr    address
	Label   string // sanitized
	AddedAt time.Time
}

type Mandate struct {
	ID                 seqid.ID
	Owner              address
	Agent              address
	Balance            int64
	Policy             lp.Policy
	Status             Status
	PauseCause         string    // "", "owner", "agent", "tripped"
	Payees             *avl.Tree // string(addr) -> *Payee
	Spends             lp.SpendRing
	Denials            lp.DenialRing
	Log                lp.AttemptLog
	TotalSpent         int64
	SpendCount         int64
	TotalDenied        int64
	BlockedWhilePaused int64 // attempts while status != active (all inactive states)
	CreatedAt          time.Time
	TrippedAt          time.Time
}

var (
	ErrNotUser         = errors.New("leash: caller must be a user account, not a realm")
	ErrNotAgent        = errors.New("leash: caller is not the agent")
	ErrNotOwner        = errors.New("leash: caller is not the owner")
	ErrNotOwnerOrAgent = errors.New("leash: caller is not the owner or agent")
	ErrNoCoins         = errors.New("leash: this function does not accept coins")
	ErrBadDeposit      = errors.New("leash: deposit must be exactly one ugnot coin with amount > 0")
	ErrMinDeposit      = errors.New("leash: deposit below minimum of 1000000ugnot")
	ErrBadAgent        = errors.New("leash: invalid agent address")
	ErrAgentIsOwner    = errors.New("leash: agent must differ from owner")
	ErrNotFound        = errors.New("leash: mandate not found")
	ErrBadPayee        = errors.New("leash: invalid payee address")
	ErrPayeeForbidden  = errors.New("leash: payee cannot be the agent, the owner or the realm")
	ErrTooManyPayees   = errors.New("leash: payee limit (20) reached")
	ErrPayeeMissing    = errors.New("leash: payee not on allowlist")
	ErrBadState        = errors.New("leash: operation not allowed in current status")
	ErrOverflow        = errors.New("leash: amount overflow")
	ErrInsolvent       = errors.New("leash: solvency check failed")
)
