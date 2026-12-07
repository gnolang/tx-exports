package susucircle

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

const realmPath = "gno.land/r/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle"

var (
	realmAddr = chain.PackageAddress(realmPath)

	ama   = testutils.TestAddress("ama")
	kofi  = testutils.TestAddress("kofi")
	esi   = testutils.TestAddress("esi")
	yaw   = testutils.TestAddress("yaw")
	adjoa = testutils.TestAddress("adjoa")
)

// reset wipes all realm state so each test starts from an empty realm.
func reset() {
	ids = 0
	circles = avl.Tree{}
	openIdx = avl.Tree{}
	activeIdx = avl.Tree{}
	byMember = avl.Tree{}
	held = 0
	paidOutTotal = 0
	payoutCount = 0
	testing.SetOriginSend(nil)
}

// testing.SetRealm applies to the frame that calls it, so tests switch
// signer inline with testing.SetRealm(testing.NewUserRealm(addr)) right
// before each call. Coins are set first with these helpers, because
// updating the test context from a helper frame resets the signer.

// withCoins sends coins with the next call, crediting them to the realm the
// way the bank module does before a real `maketx call -send` runs.
func withCoins(coins chain.Coins) {
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

// withoutCoins clears any coins left over from a previous call.
func withoutCoins() { testing.SetOriginSend(nil) }

func ugnot(n int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: n}} }

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

// newFullCircle creates a circle organised by members[0] and seats the rest.
func newFullCircle(cur realm, t *testing.T, contribution int64, members ...address) uint64 {
	t.Helper()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(members[0]))
	id := CreateCircle(cross(cur), "Test circle", len(members), contribution)
	for _, m := range members[1:] {
		testing.SetRealm(testing.NewUserRealm(m))
		Join(cross(cur), id)
	}
	return id
}

// assertMembers checks a circle's seating, in order.
func assertMembers(t *testing.T, got []address, want ...address) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("got %d members %v, want %d %v", len(got), got, len(want), want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("seat %d: got %s, want %s", i+1, got[i], want[i])
		}
	}
}
