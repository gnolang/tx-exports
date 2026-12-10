// Package antibody is a runtime immune system for Gno realms.
//
// A realm stores one *Shield as realm state and wraps each mutating exported
// function in Guard. After the function body runs, the Shield checks the
// pause switch, the caller against subscribed threat registries, every
// registered invariant and every rate meter, and reverts the whole
// transaction with a machine-readable panic if any check fails:
//
//	ANTIBODY:<CODE>:<rule-id>:<detail>     CODE = PAUSED | BLOCKED | INVARIANT | RATE
//
// Adoption (SRS 11.2):
//
//	var shield = antibody.New(antibody.Options{Owner: owner, Guardian: watcher, Name: "Vault A"})
//	var withdrawals = shield.Meter("withdraw-10blk", 10, 5_000_000_000)
//
//	func init() {
//		shield.Invariant("solvency", func() bool { return assets >= liabilities })
//		shield.Subscribe("antibody", registry.IsBlocked, 1)
//	}
//
//	func Withdraw(cur realm, amount int64) {
//		shield.Guard(0, cur, func() { withdrawals.Add(amount); ... })
//	}
//
//	func Trip(cur realm, reason string) { shield.Trip(0, cur, reason) }
//	func Unpause(cur realm)             { shield.Unpause(0, cur) }
//	func StatusJSON() string            { return shield.StatusJSON() }
//
// Persistent responses (pausing, publishing antibodies) cannot happen inside
// the reverted transaction (SRS C-2): an off-chain watcher reads the panic
// and calls Trip in a separate transaction.
package antibody

import (
	"chain/runtime"
	"strings"
)

// State is a Shield's breaker state (FR-G-02).
type State int

const (
	Active  State = iota // guarded calls run
	Paused               // guarded calls reject with PAUSED until the owner unpauses
	Retired              // terminal: the realm is decommissioned
)

func (s State) String() string {
	switch s {
	case Active:
		return "active"
	case Paused:
		return "paused"
	case Retired:
		return "retired"
	}
	return "unknown"
}

// Rejection codes (FR-G-11).
const (
	CodePaused    = "PAUSED"
	CodeBlocked   = "BLOCKED"
	CodeInvariant = "INVARIANT"
	CodeRate      = "RATE"
)

// Options configure a new Shield (FR-G-01).
type Options struct {
	Owner    address // may unpause, rotate the guardian, change checks
	Guardian address // may only trip (the watcher's key); optional
	Name     string  // display name for Render() and Mission Control
}

// BlockCheck reports whether a caller matches an active antibody of at least
// minSeverity, and its ID. A registry realm exports a function with this
// signature (for example registry.IsBlocked) and adopters pass it to
// Subscribe; a /p/ package cannot call a realm by string path.
type BlockCheck func(addr address, realmPath string, minSeverity int) (blocked bool, antibodyID string)

// Breaker is an external circuit breaker a Shield can delegate to, such as
// a KilnSwitch or Bastion flag (FR-G-40). Guard rejects with PAUSED while
// IsPaused is true, and Shield.Trip also calls Trip on it. Unpausing the
// external breaker stays with its own owner and its own rules. Without a
// Breaker, the Shield's own state machine is the breaker (FR-G-41).
type Breaker interface {
	IsPaused() bool
	Trip(reason string)
}

type subscription struct {
	name        string
	check       BlockCheck
	minSeverity int
}

// Shield guards one realm. Create it with New and keep it in realm state.
type Shield struct {
	owner    address
	guardian address
	name     string
	state    State

	invariants []*invariant
	meters     []*Meter
	subs       []*subscription
	ignored    []string // antibody IDs locally overridden (FR-G-33)
	trusted    []string // caller realm paths exempt from BLOCKED (FR-G-15)
	breaker    Breaker  // optional external breaker (FR-G-40)

	tripCount      int
	lastTripReason string
	lastTripHeight int64

	depth int // guard nesting depth (FR-G-14)
}

// New returns an Active Shield (FR-G-01, FR-G-02).
func New(opts Options) *Shield {
	if !opts.Owner.IsValid() {
		panic("antibody: Options.Owner must be a valid address")
	}
	if opts.Guardian != "" && !opts.Guardian.IsValid() {
		panic("antibody: Options.Guardian is not a valid address")
	}
	return &Shield{owner: opts.Owner, guardian: opts.Guardian, name: opts.Name, state: Active}
}

// Owner returns the owner address.
func (s *Shield) Owner() address { return s.owner }

// Guardian returns the guardian address ("" if none).
func (s *Shield) Guardian() address { return s.guardian }

// State returns the breaker state.
func (s *Shield) State() State { return s.state }

// IsPaused reports whether guarded calls are currently rejected: the
// Shield's own state (FR-G-41) or a delegated Breaker (FR-G-40).
func (s *Shield) IsPaused() bool {
	return s.state != Active || (s.breaker != nil && s.breaker.IsPaused())
}

// SetBreaker delegates pausing to an external breaker as well (FR-G-40).
// Call from init, like Invariant; nil removes it.
func (s *Shield) SetBreaker(b Breaker) { s.breaker = b }

// Name returns the display name.
func (s *Shield) Name() string { return s.name }

// Every method that needs the caller takes (_ int, rlm realm): Gno treats a
// function whose first parameter is a realm as crossing, which a /p/ package
// may not declare, so this follows the p/nt/ownable convention. Pass 0 and
// the adopting realm's own cur; rlm.Previous() is then the caller of the
// realm's exported function.

// actor is the address that invoked the adopting realm's exported function.
func actor(_ int, rlm realm) address { return rlm.Previous().Address() }

func (s *Shield) mustOwner(_ int, rlm realm) {
	if actor(0, rlm) != s.owner {
		panic("antibody: unauthorized: owner only")
	}
}

// Trip moves Active to Paused (FR-G-03). Owner or guardian only. Tripping a
// paused Shield is a no-op, so a watcher can retry safely (FR-W-24).
// A reason of the form "ANTIBODY:INVARIANT:<id>..." marks that invariant's
// last result as failed in Status, since the failing call itself reverted.
func (s *Shield) Trip(_ int, rlm realm, reason string) {
	a := actor(0, rlm)
	if a != s.owner && (s.guardian == "" || a != s.guardian) {
		panic("antibody: unauthorized: owner or guardian only")
	}
	switch s.state {
	case Paused:
		return
	case Retired:
		panic("antibody: shield is retired")
	}
	s.state = Paused
	s.tripCount++
	s.lastTripReason = clip(reason, 256)
	s.lastTripHeight = runtime.ChainHeight()
	if id, ok := ruleFromReason(reason, CodeInvariant); ok {
		if inv := s.findInvariant(id); inv != nil {
			inv.last = resultFail
		}
	}
	if s.breaker != nil {
		s.breaker.Trip(s.lastTripReason)
	}
}

// Unpause moves Paused to Active (FR-G-04). Owner only: the guardian can
// never unpause (TH-03).
func (s *Shield) Unpause(_ int, rlm realm) {
	s.mustOwner(0, rlm)
	if s.state == Retired {
		panic("antibody: shield is retired")
	}
	if s.state == Paused {
		s.state = Active
		for _, inv := range s.invariants {
			if inv.last == resultFail {
				inv.last = resultUnchecked
			}
		}
	}
}

// Retire permanently disables guarded calls. Owner only; irreversible.
func (s *Shield) Retire(_ int, rlm realm) {
	s.mustOwner(0, rlm)
	s.state = Retired
}

// SetGuardian rotates the guardian; "" removes it (FR-G-05). Owner only.
func (s *Shield) SetGuardian(_ int, rlm realm, g address) {
	s.mustOwner(0, rlm)
	if g != "" && !g.IsValid() {
		panic("antibody: invalid guardian address")
	}
	s.guardian = g
}

// TransferOwner hands ownership to another address (FR-G-05). Owner only.
func (s *Shield) TransferOwner(_ int, rlm realm, o address) {
	s.mustOwner(0, rlm)
	if !o.IsValid() {
		panic("antibody: invalid owner address")
	}
	s.owner = o
}

// Ignore locally overrides one antibody ID, for false positives the registry
// has not retired yet (FR-G-33). Owner only.
func (s *Shield) Ignore(_ int, rlm realm, antibodyID string) {
	s.mustOwner(0, rlm)
	if !s.isIgnored(antibodyID) {
		s.ignored = append(s.ignored, antibodyID)
	}
}

// Unignore removes a local override. Owner only.
func (s *Shield) Unignore(_ int, rlm realm, antibodyID string) {
	s.mustOwner(0, rlm)
	for i, id := range s.ignored {
		if id == antibodyID {
			s.ignored = append(s.ignored[:i], s.ignored[i+1:]...)
			return
		}
	}
}

func (s *Shield) isIgnored(id string) bool {
	for _, x := range s.ignored {
		if x == id {
			return true
		}
	}
	return false
}

// ruleFromReason extracts <id> from "ANTIBODY:<code>:<id>:..." anywhere in s.
func ruleFromReason(s, code string) (string, bool) {
	prefix := "ANTIBODY:" + code + ":"
	i := strings.Index(s, prefix)
	if i < 0 {
		return "", false
	}
	rest := s[i+len(prefix):]
	if j := strings.IndexAny(rest, ": \n"); j >= 0 {
		rest = rest[:j]
	}
	return rest, rest != ""
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
