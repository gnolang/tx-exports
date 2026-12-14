package agentledger

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetForTest() {
	entries = nil
	policies = make(map[address]*Policy)
	usage = make(map[address]map[int64]int)
}

// An agent with no policy can do nothing: the safe default is denial, and the
// denial is recorded.
func TestNoPolicyDenies(cur realm, t *testing.T) {
	resetForTest()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	got := Request(cross(cur), "swap", "hash1")
	uassert.Equal(t, got, "denied: no policy configured")
	uassert.Equal(t, Size(), 1)
	a, d := Counts(alice)
	uassert.Equal(t, a, 0)
	uassert.Equal(t, d, 1)
}

// Owner configures, agent is gated by the whitelist, and the trail shows both
// verdicts with reasons.
func TestWhitelistAndBudget(cur realm, t *testing.T) {
	resetForTest()
	alice := testutils.TestAddress("alice") // owner
	bob := testutils.TestAddress("bob")     // agent

	testing.SetRealm(testing.NewUserRealm(alice))
	msg := SetPolicy(cross(cur), bob, 2, 100, "swap, read")
	uassert.True(t, strings.Contains(msg, "policy set"), "expected policy acknowledgement, got "+msg)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, Request(cross(cur), "swap", "h1"), "allowed")
	uassert.Equal(t, Request(cross(cur), "delete_all", "h2"), "denied: action not in whitelist")
	uassert.Equal(t, Request(cross(cur), "read", "h3"), "allowed")
	// budget is 2 per epoch: the third allowed-kind request must be refused
	uassert.Equal(t, Request(cross(cur), "swap", "h4"), "denied: epoch budget exhausted")

	allowed, denied := Counts(bob)
	uassert.Equal(t, allowed, 2)
	uassert.Equal(t, denied, 2)

	page := Render("")
	uassert.True(t, strings.Contains(page, "Agent Ledger"), "render must have a title")
	uassert.True(t, strings.Contains(page, "action not in whitelist"), "denial reason must be in the trail")
	uassert.True(t, strings.Contains(page, "epoch budget exhausted"), "budget denial must be in the trail")
}

// Only the recorded owner may change a policy.
func TestOnlyOwnerCanChangePolicy(cur realm, t *testing.T) {
	resetForTest()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	charlie := testutils.TestAddress("charlie")

	testing.SetRealm(testing.NewUserRealm(alice))
	SetPolicy(cross(cur), bob, 5, 100, "swap")

	testing.SetRealm(testing.NewUserRealm(charlie))
	msg := SetPolicy(cross(cur), bob, 100, 100, "*")
	uassert.True(t, strings.Contains(msg, "only the owner"), "charlie must not be able to widen bob's policy, got "+msg)
}
