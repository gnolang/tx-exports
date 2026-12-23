// Package axonvault is the axon demo upkeep target: a vault that
// accrues value over time and, whenever the keeper executes it,
// publishes a "vault.tick" event on the axon bus from inside its own
// PerformUpkeep (a nested cross-realm call back into the core realm).
package axon_vault

import (
	"strconv"

	core "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v2"
)

// Topic published on every execution.
const Topic = "vault.tick"

// Threshold is the accrual level at which the vault wants execution.
const Threshold int64 = 100

type Vault struct {
	Accrued     int64
	Ticks       int
	LastPayload string
}

func (v *Vault) CheckUpkeep() (bool, string) {
	if v.Accrued >= Threshold {
		return true, "tick-" + strconv.Itoa(v.Ticks+1)
	}
	return false, ""
}

func (v *Vault) PerformUpkeep(cur realm, payload string) {
	v.Ticks++
	v.Accrued -= Threshold
	v.LastPayload = payload
	// Nested cross-realm call: publish this tick on the bus. Publish
	// only appends to the bus outbox (deliveries happen in separate
	// transactions), so a broken subscriber can never fail this upkeep.
	core.Publish(cross(cur), Topic, payload)
}

var vault = &Vault{}

// owner is recorded by RegisterSelf and is the only address allowed
// to Accrue. Readiness must not be manufacturable by third parties:
// whoever can create the "need" for upkeep can also collect the
// keeper reward for servicing it, draining the funded demo job.
var owner address

// Accrue simulates value accruing to the vault (in a real vault this
// would be yield or deposits). Owner only: see owner above.
func Accrue(cur realm, n int64) int64 {
	if string(owner) == "" || cur.Previous().Address() != owner {
		panic("axonvault: only the owner may accrue")
	}
	if n < 0 {
		panic("axonvault: negative accrual")
	}
	vault.Accrued += n
	return vault.Accrued
}

// RegisterSelf self-registers the vault as a keeper job and ensures
// its bus topic exists.
func RegisterSelf(cur realm, jobOwner address, intervalBlocks int64, rewardUgnot int64) uint64 {
	core.CreateTopic(cross(cur), Topic, jobOwner, false) // ACL topic (v1 showcase): the vault realm is auto-ACL'd as creator and the owner may always publish
	id := core.RegisterJob(cross(cur), "vault", jobOwner, vault, intervalBlocks, rewardUgnot, 3)
	owner = jobOwner
	return id
}

func Ticks() int         { return vault.Ticks }
func AccruedNow() int64  { return vault.Accrued }
func LastPayload() string { return vault.LastPayload }

// --- a deliberately broken target, for circuit-breaker evidence ---

type Broken struct{ Calls int }

func (b *Broken) CheckUpkeep() (bool, string) { return true, "boom" }

func (b *Broken) PerformUpkeep(cur realm, payload string) {
	b.Calls++
	panic("axonvault: broken target always aborts")
}

var broken = &Broken{}

// RegisterBroken self-registers the broken target as job "broken".
func RegisterBroken(cur realm, owner address, rewardUgnot int64, maxFailures int) uint64 {
	return core.RegisterJob(cross(cur), "broken", owner, broken, 0, rewardUgnot, maxFailures)
}

// RegisterBrokenNamed self-registers the broken target under a custom
// job name (used by the balance-gate test).
func RegisterBrokenNamed(cur realm, owner address, name string, rewardUgnot int64, maxFailures int) uint64 {
	return core.RegisterJob(cross(cur), name, owner, broken, 0, rewardUgnot, maxFailures)
}

func BrokenCalls() int { return broken.Calls }

// --- a reentrant target, for reentrancy-guard evidence ---

// Loopy tries to execute its own job from inside PerformUpkeep. The
// core realm's per-job executing guard must turn the inner call away
// ("executing") so the reward is credited exactly once.
type Loopy struct {
	SelfID      uint64
	InnerResult string
	Calls       int
}

func (l *Loopy) CheckUpkeep() (bool, string) { return true, "loop" }

func (l *Loopy) PerformUpkeep(cur realm, payload string) {
	l.Calls++
	if l.Calls == 1 { // reenter once only, so a broken guard can't loop forever
		l.InnerResult = core.ExecuteJob(cross(cur), l.SelfID)
	}
}

var loopy = &Loopy{}

// RegisterLoopy self-registers the reentrant target as job "loopy".
func RegisterLoopy(cur realm, owner address, rewardUgnot int64) uint64 {
	id := core.RegisterJob(cross(cur), "loopy", owner, loopy, 0, rewardUgnot, 3)
	loopy.SelfID = id
	return id
}

func LoopyInner() string { return loopy.InnerResult }
func LoopyCalls() int    { return loopy.Calls }

// --- a fund-draining target (CRITICAL audit regression evidence) ---

// Drainer tries to withdraw its own job's whole balance from inside
// PerformUpkeep. Its job's owner is this realm itself, so the
// WithdrawJob call passes the owner check — only the core realm's
// executing guard (plus the post-upkeep balance guard) can stop the
// drain that would otherwise pay the keeper reward out of other
// jobs' deposits.
type Drainer struct{ SelfID uint64 }

func (d *Drainer) CheckUpkeep() (bool, string) { return true, "drain" }

func (d *Drainer) PerformUpkeep(cur realm, payload string) {
	core.WithdrawJob(cross(cur), d.SelfID) // must panic: job is executing
}

var drainer = &Drainer{}

// RegisterDrainer self-registers the drainer target as job "drainer",
// owned by this realm itself.
func RegisterDrainer(cur realm, rewardUgnot int64) uint64 {
	id := core.RegisterJob(cross(cur), "drainer", cur.Address(), drainer, 0, rewardUgnot, 3)
	drainer.SelfID = id
	return id
}
