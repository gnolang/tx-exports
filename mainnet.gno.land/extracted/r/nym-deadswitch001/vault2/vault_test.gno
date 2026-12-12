// M1 tests: the lifecycle itself. Every transition in docs/TEST-PLAN.md's
// table 1 (L1-L7) and the time boundaries (T1-T3), plus the owner rules that
// decide who is protected when.
//
// The clock is injected through testing.SetContext, so the full 90d/7d/7d
// lifecycle runs in microseconds. No test ever sleeps.
package vault2

import (
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetState() {
	vaults = avl.Tree{}
	ownerIndex = avl.Tree{}
	counter = 0
}

// advance moves the block clock forward by d.
func advance(d time.Duration) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(d)
	testing.SetContext(ctx)
}

// status reports the vault's derived state as a comparable string.
func status(id int) string {
	return mustVault(id).Status(time.Now()).String()
}

// createAs opens a vault for owner as a direct user call.
func createAs(cur realm, owner address) int {
	testing.SetRealm(testing.NewUserRealm(owner))
	return CreateDefaultVault(cross(cur), "to my people")
}

func TestCreateVaultIsHealthyAndOwned(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner1")
	id := createAs(cur, owner)

	v := mustVault(id)
	uassert.Equal(t, owner, v.owner, "L1: owner recorded")
	uassert.Equal(t, "ping", status(id), "L1: fresh vault is healthy")
	uassert.Equal(t, int64(DefaultCheckIn), int64(v.checkIn), "L1: default check-in period")
	uassert.Equal(t, int64(DefaultAging), int64(v.agingWindow), "L1: default aging window")
	uassert.Equal(t, int64(DefaultGrace), int64(v.graceWindow), "L1: default grace window")
	uassert.Equal(t, int64(DefaultClaim), int64(v.claimWindow), "L1: default claim window")
	uassert.True(t, CheckLiveness(owner), "liveness primitive: owner is live")
	uassert.Equal(t, id, VaultOf(owner), "liveness primitive: vault lookup")
}

func TestPingKeepsTheVaultAlive(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner2")
	id := createAs(cur, owner)

	// L2: a ping inside the window resets the clock.
	advance(30 * day)
	testing.SetRealm(testing.NewUserRealm(owner))
	Ping(cross(cur), id)
	uassert.Equal(t, "ping", status(id), "L2: still healthy after ping")

	// The clock really moved: 89 days later (no ping since) still healthy.
	advance(89 * day)
	uassert.Equal(t, "ping", status(id), "L2: clock was reset by the ping")

	// ...and one second past the fresh deadline it ages again.
	advance(day + time.Second)
	uassert.Equal(t, "aging", status(id), "fresh window expires as expected")
}

func TestLifecycleTransitionsAdvanceWithTheClock(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner3")
	id := createAs(cur, owner)

	// T1: one second before the deadline, nothing has changed.
	advance(DefaultCheckIn - time.Second)
	uassert.Equal(t, "ping", status(id), "T1: deadline-1s is still healthy")

	// T2: one second later it ages. (L4)
	advance(2 * time.Second)
	uassert.Equal(t, "aging", status(id), "L4/T2: aging transition")

	// L5: the aging window runs out and grace opens.
	advance(DefaultAging)
	uassert.Equal(t, "grace", status(id), "L5: grace transition")

	// L7: grace runs out and the vault becomes claimable.
	advance(DefaultGrace)
	uassert.Equal(t, "claimable", status(id), "L7: claimable by timeout")
}

func TestPingRevivesAgingAndGrace(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner4")
	id := createAs(cur, owner)

	// Reach grace the hard way: no check-in at all.
	advance(DefaultCheckIn + DefaultAging + time.Second)
	uassert.Equal(t, "grace", status(id), "setup: vault is in grace")

	// L3: one transaction from the owner pulls it back to healthy.
	testing.SetRealm(testing.NewUserRealm(owner))
	Ping(cross(cur), id)
	uassert.Equal(t, "ping", status(id), "L3: revived from grace")

	// And the clock genuinely restarted.
	advance(DefaultCheckIn - time.Second)
	uassert.Equal(t, "ping", status(id), "L3: fresh full window after revive")
}

func TestLatePingIsRejected(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner5")
	id := createAs(cur, owner)

	advance(DefaultCheckIn + DefaultAging + DefaultGrace + time.Second)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")

	// O4: once claimable the owner's clock is spent ??? no more pings.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "too late: the vault is claimable", func() {
		Ping(cross(cur), id)
	})
}

func TestOnlyTheOwnerCanPingOrCancel(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner6")
	stranger := testutils.TestAddress("stranger6")
	id := createAs(cur, owner)

	// O6: a stranger cannot ping or cancel.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		Ping(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		Cancel(cross(cur), id)
	})

	// O3: the owner cannot cancel once aging has begun ??? only a healthy
	// vault can be cancelled, which is what stops an owner from stringing
	// heirs along and then withdrawing.
	advance(DefaultCheckIn + time.Second)
	uassert.Equal(t, "aging", status(id), "setup: aging")
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "only a healthy vault can be cancelled", func() {
		Cancel(cross(cur), id)
	})
}

func TestCancelClosesAndFreesTheOwner(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner7")
	id := createAs(cur, owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	Cancel(cross(cur), id)
	uassert.Equal(t, "cancelled", status(id), "L10: cancelled state")
	uassert.False(t, CheckLiveness(owner), "cancelled vault is not live")

	// A terminal vault frees the slot: the owner may start again.
	id2 := CreateDefaultVault(cross(cur), "second attempt")
	uassert.Equal(t, id+1, id2, "owner can create again after a terminal vault")

	// But not while the first one is still live.
	resetState()
	id = createAs(cur, owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "one live vault per owner", func() {
		CreateDefaultVault(cross(cur), "duplicate")
	})
	_ = id
}

func TestPeriodsAreBounded(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("owner8")
	testing.SetRealm(testing.NewUserRealm(owner))

	// T3: bounds are enforced at creation, not at claim time.
	uassert.AbortsWithMessage(t, cur, "check-in period below minimum", func() {
		CreateVault(cross(cur), 3, 7, 7, 90, "too impatient")
	})
	uassert.AbortsWithMessage(t, cur, "aging window above maximum", func() {
		CreateVault(cross(cur), 90, 400, 7, 90, "aging forever")
	})
	uassert.AbortsWithMessage(t, cur, "claim window below minimum", func() {
		CreateVault(cross(cur), 90, 7, 7, 2, "too short")
	})
	uassert.AbortsWithMessage(t, cur, "check-in period must be positive", func() {
		CreateVault(cross(cur), 0, 7, 7, 90, "no check-in at all")
	})

	// Bounds include their endpoints: the strictest legal vault is fine.
	id := CreateVault(cross(cur), 7, 1, 1, 7, "strict")
	uassert.Equal(t, "ping", mustVault(id).Status(time.Now()).String())
}

func TestUnknownAddressIsNotLive(cur realm, t *testing.T) {
	defer resetState()

	// P3: an address with no vault answers false rather than panicking.
	uassert.False(t, CheckLiveness(testutils.TestAddress("nobody")), "no vault, not live")
	uassert.Equal(t, 0, VaultOf(testutils.TestAddress("nobody")), "no vault, id 0")
}
