package hireling

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

// Test environment facts (verified on gno v1.8.0-rc.1):
//   - testing.SetRealm(testing.NewUserRealm(a)) makes X(cross(cur)) see
//     cur.Previous().Address() == a and IsUserCall() == true.
//   - testing.NewCodeRealm(path) makes IsUserCall() false.
//   - testing.SkipHeights(n) advances time by 5 s per height and CLEARS the
//     origin send, so pay() must be called again after days().
//   - revive(func() { F(cross(cur), ...) }) returns the abort value of F.
//   - SetRealm rewrites the cur of the frame that calls it, so a helper must
//     take cur as its first parameter (asUser(cur, a)); SetOriginCaller does
//     not change IsUserCall and a helper without cur has no effect.
//   - package state persists between tests, so every test starts with reset(cur).

const (
	day         = 17280 // heights per day at 5 s per height
	realmPath   = "gno.land/r/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"
	attackerPkg = "gno.land/r/test/attacker"
)

var (
	alice    = testutils.TestAddress("alice")
	auditbot = testutils.TestAddress("auditbot")
	bob      = testutils.TestAddress("bob")
	carol    = testutils.TestAddress("carol")
	dave     = testutils.TestAddress("dave")
	mallory  = testutils.TestAddress("mallory")
	hrl      = chain.PackageAddress(realmPath)
)

// reset clears all realm state; call it first in every test.
func reset(cur realm) {
	profiles = avl.Tree{}
	owners = avl.Tree{}
	stakes = avl.Tree{}
	balances = avl.Tree{}
	treasury = 0
	asUser(cur, alice)
	noPay()
}

func asUser(cur realm, a address) { testing.SetRealm(testing.NewUserRealm(a)) }
func asCode(cur realm)            { testing.SetRealm(testing.NewCodeRealm(attackerPkg)) }
func noPay()                      { testing.SetOriginSend(chain.NewCoins()) }

// pay attaches amt ugnot to the next call, like gnokey -send.
func pay(amt int64) {
	c := chain.NewCoins(chain.NewCoin("ugnot", amt))
	testing.IssueCoins(hrl, c)
	testing.SetOriginSend(c)
}

func payCoins(c chain.Coins) {
	testing.IssueCoins(hrl, c)
	testing.SetOriginSend(c)
}

func days(n int) { testing.SkipHeights(int64(n * day)) }

// aborts runs fn under revive and reports whether it aborted, with the abort
// value as text.
func aborts(fn func(realm), rlm realm) (bool, string) {
	r := revive(func() { fn(cross(rlm)) })
	if r == nil {
		return false, ""
	}
	if s, ok := r.(string); ok {
		return true, s
	}
	return true, "non-string abort"
}

// mustAbort fails unless fn aborts with a "hireling: " message.
func mustAbort(t *testing.T, rlm realm, label string, fn func(realm)) {
	t.Helper()
	did, msg := aborts(fn, rlm)
	if !did {
		t.Fatalf("%s: expected abort, call succeeded", label)
	}
	if !strings.HasPrefix(msg, "hireling: ") {
		t.Fatalf("%s: abort message %q lacks the hireling: prefix", label, msg)
	}
}

func mustPass(t *testing.T, rlm realm, label string, fn func(realm)) {
	t.Helper()
	if did, msg := aborts(fn, rlm); did {
		t.Fatalf("%s: unexpected abort: %s", label, msg)
	}
}

func eq(t *testing.T, label string, want, got int64) {
	t.Helper()
	if want != got {
		t.Fatalf("%s: want %d, got %d", label, want, got)
	}
}

// mustProfile returns the profile at addr or fails.
func mustProfile(t *testing.T, addr address) *Profile {
	t.Helper()
	p := getProfile(addr)
	if p == nil {
		t.Fatalf("no profile at %s", addr)
	}
	return p
}

// Test seam: set state that only Ancung's dispute code can produce later.
func seamSetStatus(addr address, s Status) { getProfile(addr).Status = s }
func seamSetStrikes(addr address, n int)   { getProfile(addr).Strikes = n }
func seamSetBanned(owner address, n int) {
	owners.Set(owner.String(), &OwnerRecord{BannedCount: n})
}

// registerActiveAgent has alice register auditbot with stake and auditbot
// accept, leaving an Active agent. The caller is alice afterwards.
func registerActiveAgent(cur realm, stake int64) {
	asUser(cur, alice)
	pay(stake)
	RegisterAgent(cross(cur), auditbot, "AuditBot", "audits code", "code,review")
	asUser(cur, auditbot)
	noPay()
	AcceptRegistration(cross(cur))
	asUser(cur, alice)
	noPay()
}

func testAddr(name string) address { return testutils.TestAddress(name) }
