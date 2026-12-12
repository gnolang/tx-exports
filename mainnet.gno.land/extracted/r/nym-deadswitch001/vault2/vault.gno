// Dead Man's Switch: an inheritance vault that must be kept alive.
//
// The owner registers heirs and a check-in period, then must call Ping within
// every check-in window. Missing the window ages the vault through three
// readable states ??? Ping (green), Aging (amber), Grace (red) ??? until it becomes
// claimable by the registered heirs. The owner recovers a non-claimable vault
// with a single Ping; once claimable, the owner's exit is closed and the heirs
// are protected.
//
// State is derived from timestamps, never stored: Expired is computed on read,
// so no transaction has to "flip a bit" for the switch to throw. The only
// stored times are the ones that mark committed events: created, last ping,
// guardian-opened, closed, cancelled.
//
// Periods are chosen by the owner within hard bounds, so a vault can be strict
// (30d/1d/7d) or leisurely (365d/30d/30d) but never degenerate.
package vault2

import (
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	day = 24 * time.Hour

	// Defaults used by CreateDefaultVault.
	DefaultCheckIn = 90 * day
	DefaultAging   = 7 * day
	DefaultGrace   = 7 * day
	DefaultClaim   = 90 * day

	// GuardianVeto is how long the owner has to prove they are alive after a
	// guardian quorum has opened the vault early. Guardians can shorten the
	// clock; they can never cut it to zero.
	GuardianVeto = 3 * day

	// Hard bounds accepted at creation.
	MinCheckIn = 7 * day
	MaxCheckIn = 365 * day
	MinWindow  = 1 * day
	MaxWindow  = 90 * day
	MinClaim   = 7 * day
	MaxClaim   = 365 * day

	// ShareTotal is the denominator for shares: 5000 = 50%.
	ShareTotal = 10000
)

// State is the derived condition of a vault at a point in time.
type State int

const (
	StatePing      State = iota // healthy: check-in is current
	StateAging                  // check-in missed; vault is visibly aging
	StateGrace                  // last chance; guardians may attest
	StateClaimable              // heirs may claim
	StateClosed                 // every share claimed
	StateCancelled              // owner cancelled while healthy
)

func (s State) String() string {
	switch s {
	case StatePing:
		return "ping"
	case StateAging:
		return "aging"
	case StateGrace:
		return "grace"
	case StateClaimable:
		return "claimable"
	case StateClosed:
		return "closed"
	case StateCancelled:
		return "cancelled"
	}
	return "unknown"
}

// Heir is a registered beneficiary with a fixed share of the vault.
type Heir struct {
	addr    address
	share   int64 // basis points of ShareTotal
	claimed bool
}

// Guardian is a registered death attestor. Guardians move the clock only.
type Guardian struct {
	addr     address
	attested bool
}

// Vault is one inheritance vault.
type Vault struct {
	id          int
	owner       address
	createdAt   time.Time
	lastPing    time.Time
	checkIn     time.Duration
	agingWindow time.Duration
	graceWindow time.Duration
	claimWindow time.Duration
	words       string

	heirs       avl.Tree // address string -> *Heir
	guardians   avl.Tree // address string -> *Guardian
	attestations int

	// openedAt is set when a guardian quorum opens the vault early; zero while
	// the timeout path is in force. vetoed records that the owner overruled a
	// quorum, which retires the guardian path for good.
	openedAt time.Time
	vetoed   bool

	cancelledAt time.Time
	closedAt    time.Time

	// Money. gnot is this vault's live balance; gnotBase is the balance
	// snapshotted at the first claim, against which every share is paid.
	gnot          int64
	gnotBase      int64
	claimedShares int64

	// GRC20 pots, keyed by the registry's realm.symbol key. tokenKeys keeps
	// registration order so payout iteration is deterministic.
	tokens    avl.Tree
	tokenKeys []string
}

// --- derived time (the switch itself) ---

func (v *Vault) pingDeadline() time.Time  { return v.lastPing.Add(v.checkIn) }
func (v *Vault) agingDeadline() time.Time { return v.pingDeadline().Add(v.agingWindow) }
func (v *Vault) graceDeadline() time.Time { return v.agingDeadline().Add(v.graceWindow) }

// claimableAt is the earlier of the two ways a vault can open: the timeout
// running its full course, or a guardian quorum minus the owner's veto window.
func (v *Vault) claimableAt() time.Time {
	gd := v.graceDeadline()
	if !v.openedAt.IsZero() && v.openedAt.Before(gd) {
		return v.openedAt
	}
	return gd
}

// Status derives the vault's state at now. Nothing is stored for this.
func (v *Vault) Status(now time.Time) State {
	if !v.cancelledAt.IsZero() {
		return StateCancelled
	}
	if !v.closedAt.IsZero() {
		return StateClosed
	}
	if !now.Before(v.claimableAt()) {
		return StateClaimable
	}
	if !now.Before(v.agingDeadline()) {
		return StateGrace
	}
	if !now.Before(v.pingDeadline()) {
		return StateAging
	}
	return StatePing
}

// AgingLevel is the numeric urgency signal for the liveness primitive:
// 0 green (ping), 1 amber (aging), 2 red (grace), 3 claimable. A terminal
// vault answers -1 ??? the switch has fired or been retired, which is a
// settled fact, not a colour to keep alarming about.
func (v *Vault) AgingLevel(now time.Time) int {
	st := v.Status(now)
	if st.terminal() {
		return -1
	}
	return int(st)
}

// ClaimExpiry is when the current claim window ends. An expired window with
// shares still unclaimed re-opens rather than forfeiting, so this rolls
// forward in whole windows while claims remain outstanding.
func (v *Vault) ClaimExpiry(now time.Time) time.Time {
	start := v.claimableAt()
	if now.Before(start) {
		return start.Add(v.claimWindow)
	}
	elapsed := int(now.Sub(start) / v.claimWindow)
	return start.Add(time.Duration(elapsed+1) * v.claimWindow)
}

// Live reports whether the owner's check-in is current.
func (v *Vault) Live(now time.Time) bool { return v.Status(now) == StatePing }

// Quorum is a strict majority of the registered guardians.
func (v *Vault) Quorum() int { return v.guardians.Size()/2 + 1 }

// --- entry points ---

// CreateVault registers the caller's vault with explicit periods, in days.
func CreateVault(cur realm, checkInDays, agingDays, graceDays, claimDays int64, words string) int {
	owner := callerOf(cur)

	if raw := ownerIndex.Get(string(owner)); raw != nil {
		old := mustVault(raw.(int))
		require(old.Status(time.Now()).terminal(), "one live vault per owner")
	}

	// Validate everything before committing an id: a rejected creation costs
	// the caller nothing.
	checkIn := daysToDur(checkInDays, MinCheckIn, MaxCheckIn, "check-in period")
	aging := daysToDur(agingDays, MinWindow, MaxWindow, "aging window")
	grace := daysToDur(graceDays, MinWindow, MaxWindow, "grace window")
	claim := daysToDur(claimDays, MinClaim, MaxClaim, "claim window")

	now := time.Now()
	counter++
	id := counter

	v := &Vault{
		id:          id,
		owner:       owner,
		createdAt:   now,
		lastPing:    now,
		checkIn:     checkIn,
		agingWindow: aging,
		graceWindow: grace,
		claimWindow: claim,
		words:       words,
	}

	vaults.Set(strconv.Itoa(id), v)
	ownerIndex.Set(string(owner), id)
	return id
}

// CreateDefaultVault creates a vault with the default periods.
func CreateDefaultVault(cur realm, words string) int {
	return CreateVault(cur,
		int64(DefaultCheckIn/day),
		int64(DefaultAging/day),
		int64(DefaultGrace/day),
		int64(DefaultClaim/day),
		words,
	)
}

// Ping is the heartbeat. It is accepted while the vault is anything but
// claimable: from a healthy green state it simply resets the clock, and from
// aging or grace it revives the vault and retires any pending attestation.
func Ping(cur realm, id int) {
	v := mustOwnedVault(cur, id)
	now := time.Now()

	st := v.Status(now)
	require(st == StatePing || st == StateAging || st == StateGrace,
		"too late: the vault is "+st.String())

	v.lastPing = now
	v.clearAttestation()
}

// Cancel closes a healthy vault. Only ever available before any deadline has
// passed, which is what keeps an owner from collecting heirs' goodwill and
// then pulling the funds.
func Cancel(cur realm, id int) {
	v := mustOwnedVault(cur, id)
	now := time.Now()

	require(v.Status(now) == StatePing, "only a healthy vault can be cancelled")
	v.cancelledAt = now
	v.refund(cur)
	v.refundTokens(cur)
}

// --- queries (also the liveness primitive other realms can consume) ---

// VaultStatus reports the derived state of a vault, or StateClosed for an
// unknown id.
func VaultStatus(id int) State {
	raw := vaults.Get(strconv.Itoa(id))
	if raw == nil {
		return StateClosed
	}
	return raw.(*Vault).Status(time.Now())
}

// CheckLiveness reports whether addr's vault currently has a current
// check-in. False means "no signal", which covers an unknown address, a
// cancelled vault and an expired one alike: a consuming realm must treat it
// as not-live. Liveness here means "the owner has been checking in", never
// "the person is biologically alive".
func CheckLiveness(addr address) bool {
	raw := ownerIndex.Get(string(addr))
	if raw == nil {
		return false
	}
	return mustVault(raw.(int)).Live(time.Now())
}

// VaultOf returns the id of addr's vault, or 0 if none.
func VaultOf(addr address) int {
	raw := ownerIndex.Get(string(addr))
	if raw == nil {
		return 0
	}
	return raw.(int)
}

// Urgency is the dashboard-facing signal for one vault: -1 when the id is
// unknown or the vault is settled, otherwise 0 green, 1 amber, 2 red,
// 3 claimable. Consuming realms should treat anything but 0-2 as "no live
// obligation" rather than inferring liveness from it.
func Urgency(id int) int {
	raw := vaults.Get(strconv.Itoa(id))
	if raw == nil {
		return -1
	}
	return raw.(*Vault).AgingLevel(time.Now())
}

// --- internals ---

var (
	vaults     avl.Tree // id string -> *Vault
	ownerIndex avl.Tree // owner address string -> id int
	counter    int
)

func (s State) terminal() bool {
	return s == StateClosed || s == StateCancelled
}

func callerOf(cur realm) address {
	require(cur.Previous().IsUserCall(), "only direct user calls are accepted")
	return cur.Previous().Address()
}

func mustVault(id int) *Vault {
	raw := vaults.Get(strconv.Itoa(id))
	require(raw != nil, "unknown vault id")
	return raw.(*Vault)
}

// mustOwnedVault loads a vault and requires the caller to be its owner.
func mustOwnedVault(cur realm, id int) *Vault {
	v := mustVault(id)
	require(callerOf(cur) == v.owner, "only the vault owner")
	return v
}

func (v *Vault) clearAttestation() {
	v.openedAt = time.Time{}
	v.attestations = 0
	v.guardians.Iterate("", "", func(_ string, val any) bool {
		val.(*Guardian).attested = false
		return false
	})
}

func daysToDur(days int64, min, max time.Duration, name string) time.Duration {
	require(days > 0, name+" must be positive")
	d := time.Duration(days) * day
	require(d >= min, name+" below minimum")
	require(d <= max, name+" above maximum")
	return d
}

// require panics with msg when check fails. Every rejection in the threat
// model is one of these calls.
func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
