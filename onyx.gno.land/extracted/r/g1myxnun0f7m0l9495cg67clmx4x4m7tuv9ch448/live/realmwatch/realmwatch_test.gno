package realmwatch

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"
)

// Test actors. In the test harness the deploy-time origin capture
// is empty, so the test owner claims ownership explicitly in the
// first test (the same path a deployer would use if the capture
// ever came back empty on-chain).
var (
	ownerTestAddr = testutils.TestAddress("rw-owner")
	agentAddr     = testutils.TestAddress("rw-agent")
	randoAddr     = testutils.TestAddress("rw-rando")
)

// NOTE: testing.SetRealm is frame-scoped — it must be called
// directly in the test body, not via a helper, or it is lost when
// the helper returns. Hence the longhand SetRealm calls below.

// Ownership is claimable exactly once, by whoever calls first while
// it is unclaimed; afterwards the claim path is closed forever.
func TestClaimOwnership(cur realm, t *testing.T) {
	urequire.Equal(t, Owner(), "")
	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	ClaimOwnership(cross(cur))
	urequire.Equal(t, Owner(), string(ownerTestAddr))

	testing.SetRealm(testing.NewUserRealm(randoAddr))
	urequire.AbortsContains(t, cur, "already claimed", func() {
		ClaimOwnership(cross(cur))
	})
}

// The realm is born STOPPED: before the owner arms it, even a
// correctly registered agent cannot post.
func TestBornStopped(cur realm, t *testing.T) {
	urequire.True(t, IsStopped(), "realm must be born stopped")
	urequire.Equal(t, LogCount(), uint64(0))

	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	SetAgent(cross(cur), agentAddr)
	AddWatch(cross(cur), "w1", "realm", "gno.land/r/demo/counter", "demo counter realm")

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	urequire.AbortsContains(t, cur, "STOP is set", func() {
		PostAlert(cross(cur), "BASELINE", "INFO", "w1", "baseline fp=abc")
	})
	urequire.Equal(t, LogCount(), uint64(0))
}

// Configuration is owner-only, and the owner is not the agent:
// holding the leash does not let you write the log.
func TestOwnerOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(randoAddr))
	urequire.AbortsContains(t, cur, "owner only", func() {
		SetAgent(cross(cur), randoAddr)
	})
	urequire.AbortsContains(t, cur, "owner only", func() {
		SetStopped(cross(cur), false)
	})
	urequire.AbortsContains(t, cur, "owner only", func() {
		AddWatch(cross(cur), "evil", "realm", "gno.land/r/demo/counter", "x")
	})

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	urequire.AbortsContains(t, cur, "owner only", func() {
		SetCap(cross(cur), 999, 100)
	})
}

// Happy path: owner arms the realm, the agent posts, the log and
// the cap accounting move exactly as specified.
func TestArmAndPost(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	SetStopped(cross(cur), false)
	urequire.False(t, IsStopped())

	before := RemainingActions()
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	seqStr := PostAlert(cross(cur), "BASELINE", "INFO", "w1", "baseline fp=abc")
	urequire.Equal(t, seqStr, "1")
	urequire.Equal(t, LogCount(), uint64(1))
	urequire.Equal(t, RemainingActions(), before-1)

	entry := EntryAt(1)
	urequire.True(t, strings.Contains(entry, "|BASELINE|INFO|w1|baseline fp=abc"),
		"entry round-trip mismatch: "+entry)
	urequire.Equal(t, EntryAt(0), "")
	urequire.Equal(t, EntryAt(99), "")
	urequire.Equal(t, WatchTarget("w1"), "realm|gno.land/r/demo/counter|1")
	urequire.Equal(t, WatchIDs(), "w1")
}

// Only the registered agent may write — not a stranger, and not
// even the owner.
func TestAgentOnly(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(randoAddr))
	urequire.AbortsContains(t, cur, "agent only", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "", "intrusion attempt")
	})
	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	urequire.AbortsContains(t, cur, "agent only", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "", "owner self-post")
	})
	urequire.Equal(t, LogCount(), uint64(1))
}

// Malformed posts are rejected before anything is written.
func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	urequire.AbortsContains(t, cur, "bad entry kind", func() {
		PostAlert(cross(cur), "EXPLODE", "INFO", "w1", "boom")
	})
	urequire.AbortsContains(t, cur, "bad severity", func() {
		PostAlert(cross(cur), "NOTE", "MEH", "w1", "meh")
	})
	urequire.AbortsContains(t, cur, "one line", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "w1", "two\nlines")
	})
	urequire.AbortsContains(t, cur, "no such watch", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "ghost", "boo")
	})
	urequire.AbortsContains(t, cur, "1..280", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "w1", "")
	})
	urequire.Equal(t, LogCount(), uint64(1))
}

// A paused watch rejects posts; a system entry (no watch) is fine.
func TestPausedWatch(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	AddWatch(cross(cur), "w2", "balance", string(randoAddr), "rando balance")
	SetWatchActive(cross(cur), "w2", false)
	urequire.Equal(t, WatchTarget("w2"), "balance|"+string(randoAddr)+"|0")

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	urequire.AbortsContains(t, cur, "watch is paused", func() {
		PostAlert(cross(cur), "CHANGE", "WARN", "w2", "balance moved")
	})
	PostAlert(cross(cur), "NOTE", "INFO", "", "system note: watch w2 paused by owner")
	urequire.Equal(t, LogCount(), uint64(2))
}

// The cap is enforced by the realm: the (cap+1)-th post in an epoch
// reverts, and RemainingActions reads 0.
func TestCapExhaustion(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	SetCap(cross(cur), 2, 100000) // long epoch: no roll during the test
	urequire.Equal(t, RemainingActions(), uint64(2))

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostAlert(cross(cur), "HEARTBEAT", "INFO", "", "hb 1")
	PostAlert(cross(cur), "HEARTBEAT", "INFO", "", "hb 2")
	urequire.Equal(t, RemainingActions(), uint64(0))
	urequire.AbortsContains(t, cur, "cap exhausted", func() {
		PostAlert(cross(cur), "HEARTBEAT", "INFO", "", "hb 3 — one too many")
	})

	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	SetCap(cross(cur), 12, 100) // restore defaults for later tests
	urequire.Equal(t, RemainingActions(), uint64(12))
}

// The agent can arrest itself; only the owner can release it.
func TestTripStop(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	TripStop(cross(cur))
	urequire.True(t, IsStopped())
	urequire.AbortsContains(t, cur, "STOP is set", func() {
		PostAlert(cross(cur), "NOTE", "INFO", "", "posting while arrested")
	})
	urequire.AbortsContains(t, cur, "owner only", func() {
		SetStopped(cross(cur), false)
	})

	testing.SetRealm(testing.NewUserRealm(randoAddr))
	urequire.AbortsContains(t, cur, "owner or agent only", func() {
		TripStop(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(ownerTestAddr))
	SetStopped(cross(cur), false)
	urequire.False(t, IsStopped())
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	PostAlert(cross(cur), "NOTE", "INFO", "", "released by owner; resuming")
}

// Render shows the leash state to any human with a browser.
func TestRender(cur realm, t *testing.T) {
	out := Render("")
	urequire.True(t, strings.Contains(out, "STATUS: RUNNING"))
	urequire.True(t, strings.Contains(out, "## Watches"))
	urequire.True(t, strings.Contains(out, "w1"))
	urequire.True(t, strings.Contains(out, "Read its leash"))
}
