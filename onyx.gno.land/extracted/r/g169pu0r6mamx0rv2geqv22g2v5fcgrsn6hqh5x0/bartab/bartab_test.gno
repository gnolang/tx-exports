package bartab

// Tests for BarTab. Only the standard library is used: test addresses are
// derived with chain.PackageAddress, caller simulation with
// testing.SetRealm(testing.NewUserRealm(...)), attached payments with
// testing.SetOriginSend, and realm funding with testing.IssueCoins.
//
// Calling-convention notes (all learned the hard way from the GnoVM):
//   - testing.SetRealm is frame-indexed: it attaches the override to the
//     frame that calls it. It MUST be called directly in the test
//     function body — never through a helper, or the override dies with
//     the helper's frame and cur.Previous() resolves to the realm itself.
//   - The guarded entrypoints call runtime.AssertOriginCall(), which
//     enforces an exact call-frame budget in `gno test`: it only passes
//     when the entrypoint is called directly from the test function.
//     So happy paths call the entrypoints directly (no helpers in
//     between), validation failures are asserted through the inner logic
//     functions with expectPanic (defer+recover, same-realm), and the
//     relay test asserts through revive() that a call from another
//     realm is rejected with "invalid non-origin call".
import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// testPkgPath must match gnomod.toml: the realm address is derived from it.
const testPkgPath = "gno.land/r/g169pu0r6mamx0rv2geqv22g2v5fcgrsn6hqh5x0/bartab"

// addr returns a deterministic test address for a name.
func addr(name string) address {
	return chain.PackageAddress("gno.land/r/bartab/test/" + name)
}

// fundRealm issues coins to the realm address so Settle payouts can move.
// (In gno test, OriginSend coins are mocked and do not credit the realm
// balance, so the realm must be funded explicitly.)
func fundRealm(amount int64) {
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: Denom, Amount: amount}})
}

// balanceOf reads a live ugnot balance.
func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}

// abortString renders a panic value as text.
func abortString(r any) string {
	switch v := r.(type) {
	case string:
		return v
	case error:
		return v.Error()
	default:
		return "unknown panic value"
	}
}

// checkPanic runs f and reports whether it panicked (same realm) and with
// what message. Mirrors the uassert helper: named returns carry the
// values out of the deferred recover.
func checkPanic(f func()) (didPanic bool, message string) {
	didPanic = true
	defer func() {
		if r := recover(); r != nil {
			message = abortString(r)
			return
		}
		message = "nil"
	}()
	f()
	didPanic = false
	return
}

// expectPanic fails unless f panics with a message containing substr.
func expectPanic(t *testing.T, substr string, f func()) {
	didPanic, msg := checkPanic(f)
	if !didPanic {
		t.Fatalf("expected panic containing %q, got none", substr)
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

// resetState clears realm state between tests.
func resetState() {
	tabs = make(map[int]*Tab)
	nextTabID = 0
}

// noCoins clears any mocked attached payment.
func noCoins() {
	testing.SetOriginSend(chain.Coins{})
}

func TestCreateTab(cur realm, t *testing.T) {
	resetState()
	alice := addr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	if id != 1 {
		t.Fatalf("want tab ID 1, got %d", id)
	}
	if TabStatus(id) != "Open" {
		t.Fatalf("want status Open, got %s", TabStatus(id))
	}
	// Creator is automatically a member and the default payer.
	owed, paid := MyShare(cross(cur), id)
	if owed != 0 || paid != 0 {
		t.Fatalf("want share (0, 0), got (%d, %d)", owed, paid)
	}
	if tabs[id].Payer != alice {
		t.Fatalf("want payer to default to creator")
	}
	// Validation (through the inner logic function).
	expectPanic(t, "must not be empty", func() {
		createTabInner(alice, "")
	})
	expectPanic(t, "too long", func() {
		createTabInner(alice, "this tab name is deliberately far longer than sixty-four characters allowed here")
	})
}

func TestAddMember(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol, dave := addr("alice"), addr("bob"), addr("carol"), addr("dave")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	if len(tabs[id].Members) != 3 {
		t.Fatalf("want 3 members, got %d", len(tabs[id].Members))
	}
	// Any member may add, not just the creator.
	testing.SetRealm(testing.NewUserRealm(bob))
	noCoins()
	AddMember(cross(cur), id, dave)
	if len(tabs[id].Members) != 4 {
		t.Fatalf("want 4 members, got %d", len(tabs[id].Members))
	}
	// Duplicate, zero address, and non-member callers are rejected.
	expectPanic(t, "already a member", func() {
		addMemberInner(bob, id, bob)
	})
	expectPanic(t, "invalid address", func() {
		addMemberInner(bob, id, address(""))
	})
	expectPanic(t, "only the creator or a member", func() {
		addMemberInner(addr("outsider"), id, addr("mallory"))
	})
	expectPanic(t, "unknown tab", func() {
		addMemberInner(bob, id+99, bob)
	})
	_ = carol
}

func TestEqualSplit(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	// 1000 ugnot among 3: remainder (1) goes to the first member.
	AddExpense(cross(cur), id, "Nasi Padang", 1000, "equal", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	owed, _ := MyShare(cross(cur), id)
	if owed != 334 {
		t.Fatalf("alice: want owed 334, got %d", owed)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ = MyShare(cross(cur), id)
	if owed != 333 {
		t.Fatalf("bob: want owed 333, got %d", owed)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	owed, _ = MyShare(cross(cur), id)
	if owed != 333 {
		t.Fatalf("carol: want owed 333, got %d", owed)
	}
	if totalOwed(tabs[id]) != 1000 {
		t.Fatalf("want total owed 1000, got %d", totalOwed(tabs[id]))
	}
	// A second equal expense stacks on top.
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	AddExpense(cross(cur), id, "Es Teh", 300, "equal", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ = MyShare(cross(cur), id)
	if owed != 433 {
		t.Fatalf("bob: want owed 433 after second expense, got %d", owed)
	}
}

func TestCustomSplitPercent(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	// Shares summing to 100 are percentages.
	AddExpense(cross(cur), id, "Sate", 1000, "custom", "50,30,20")
	testing.SetRealm(testing.NewUserRealm(alice))
	owed, _ := MyShare(cross(cur), id)
	if owed != 500 {
		t.Fatalf("alice: want owed 500, got %d", owed)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ = MyShare(cross(cur), id)
	if owed != 300 {
		t.Fatalf("bob: want owed 300, got %d", owed)
	}
	testing.SetRealm(testing.NewUserRealm(carol))
	owed, _ = MyShare(cross(cur), id)
	if owed != 200 {
		t.Fatalf("carol: want owed 200, got %d", owed)
	}
}

func TestCustomSplitAbsolute(cur realm, t *testing.T) {
	resetState()
	alice, bob := addr("alice"), addr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, addr("carol"))
	// Shares summing to the amount are absolute ugnot.
	AddExpense(cross(cur), id, "Gado-gado", 1000, "custom", "400,350,250")
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ := MyShare(cross(cur), id)
	if owed != 350 {
		t.Fatalf("bob: want owed 350, got %d", owed)
	}
	// Percent rounding: 10 ugnot at 33/33/34 -> 4/3/3 (remainder to first).
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	AddExpense(cross(cur), id, "Kerupuk", 10, "custom", "33,33,34")
	testing.SetRealm(testing.NewUserRealm(alice))
	owed, _ = MyShare(cross(cur), id)
	if owed != 404 {
		t.Fatalf("alice: want owed 404, got %d", owed)
	}
}

func TestCustomSplitInvalid(cur realm, t *testing.T) {
	resetState()
	alice := addr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, addr("bob"))
	AddMember(cross(cur), id, addr("carol"))
	expectPanic(t, "must sum to 100", func() {
		addExpenseInner(alice, id, "Bad sum", 1000, "custom", "50,40,0")
	})
	expectPanic(t, "comma-separated integers", func() {
		addExpenseInner(alice, id, "Bad format", 1000, "custom", "50,xx,20")
	})
	expectPanic(t, "one entry per member", func() {
		addExpenseInner(alice, id, "Bad length", 1000, "custom", "50,50")
	})
	expectPanic(t, "must not be negative", func() {
		addExpenseInner(alice, id, "Negative", 1000, "custom", "120,-10,-10")
	})
	expectPanic(t, `splitMode must be "equal" or "custom"`, func() {
		addExpenseInner(alice, id, "Bad mode", 1000, "weird", "")
	})
	expectPanic(t, "must be positive", func() {
		addExpenseInner(alice, id, "Zero", 0, "equal", "")
	})
	expectPanic(t, "must not be empty", func() {
		addExpenseInner(alice, id, "", 100, "equal", "")
	})
	// Non-members cannot add expenses.
	expectPanic(t, "only members can add expenses", func() {
		addExpenseInner(addr("outsider"), id, "Sneaky", 100, "equal", "")
	})
}

func TestPayShareExact(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	// Bob pays his exact share of 300.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	if tabs[id].Escrow != 300 {
		t.Fatalf("want escrow 300, got %d", tabs[id].Escrow)
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	_, paid := MyShare(cross(cur), id)
	if paid != 300 {
		t.Fatalf("bob: want paid 300, got %d", paid)
	}
	// Paying again is rejected: nothing is owed anymore.
	expectPanic(t, "already paid in full", func() {
		payShareInner(bob, id, chain.Coins{{Denom: Denom, Amount: 300}})
	})
	// Carol still owes her share; a payment of 0 is rejected too.
	expectPanic(t, "must equal exactly", func() {
		payShareInner(carol, id, chain.Coins{{Denom: Denom, Amount: 0}})
	})
}

func TestPayShareWrongAmount(cur realm, t *testing.T) {
	resetState()
	alice, bob := addr("alice"), addr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, addr("carol"))
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	// Underpayment is rejected.
	expectPanic(t, "must equal exactly 300", func() {
		payShareInner(bob, id, chain.Coins{{Denom: Denom, Amount: 299}})
	})
	// Overpayment is rejected.
	expectPanic(t, "must equal exactly 300", func() {
		payShareInner(bob, id, chain.Coins{{Denom: Denom, Amount: 301}})
	})
	// A foreign denom is rejected even at the right number.
	expectPanic(t, "must equal exactly 300", func() {
		payShareInner(bob, id, chain.Coins{{Denom: "gnot", Amount: 300}})
	})
	// Nothing was accepted: escrow is still empty.
	if tabs[id].Escrow != 0 {
		t.Fatalf("want escrow 0 after rejected payments, got %d", tabs[id].Escrow)
	}
	// Non-members cannot pay at all.
	expectPanic(t, "not a member", func() {
		payShareInner(addr("outsider"), id, chain.Coins{{Denom: Denom, Amount: 300}})
	})
}

func TestPayShareRelayRejected(cur realm, t *testing.T) {
	resetState()
	alice := addr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, addr("bob"))
	AddMember(cross(cur), id, addr("carol"))
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	// A call relayed through another realm is not a direct user call.
	// AssertOriginCall rejects it before any payment logic runs; under
	// gno test the rejection surfaces as "invalid non-origin call" (the
	// same message a relayed call produces on chain).
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/bartab/test/attacker"))
	r := revive(func() { PayShare(cross(cur), id) })
	if r == nil {
		t.Fatalf("expected abort for relayed PayShare, got none")
	}
	if msg := abortString(r); !strings.Contains(msg, "invalid non-origin call") {
		t.Fatalf("unexpected abort value: %q", msg)
	}
}

func TestSettlePremature(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	fundRealm(1000000)
	// Nobody has paid yet.
	expectPanic(t, "not all members have paid", func() {
		settleInner(cur, alice, id)
	})
	// Bob paid, the others have not.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	expectPanic(t, "not all members have paid", func() {
		settleInner(cur, alice, id)
	})
	// Everyone pays, then settle succeeds.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	Settle(cross(cur), id)
	if TabStatus(id) != "Settled" {
		t.Fatalf("want status Settled, got %s", TabStatus(id))
	}
}

func TestSettlePaysPayer(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	fundRealm(1000000)
	realmAddr := chain.PackageAddress(testPkgPath)
	realmBefore := balanceOf(realmAddr)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	// The payer is alice, who is also a member: she paid her own 300 in
	// and gets the full 900 back, i.e. her own share is refunded to her.
	testing.SetRealm(testing.NewUserRealm(carol))
	noCoins()
	Settle(cross(cur), id)
	if got := balanceOf(alice); got != 900 {
		t.Fatalf("alice: want balance 900 after settle, got %d", got)
	}
	if got := balanceOf(realmAddr); got != realmBefore-900 {
		t.Fatalf("realm: want balance %d after settle, got %d", realmBefore-900, got)
	}
	// Settling twice is rejected.
	expectPanic(t, "already settled", func() {
		settleInner(cur, alice, id)
	})
}

func TestSetPayer(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	// Only the creator can change the payer.
	expectPanic(t, "only the creator can change the payer", func() {
		setPayerInner(bob, id, carol)
	})
	// The creator points the payout at carol (not a fronting member).
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	SetPayer(cross(cur), id, carol)
	if tabs[id].Payer != carol {
		t.Fatalf("want payer carol")
	}
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	fundRealm(1000000)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	Settle(cross(cur), id)
	if got := balanceOf(carol); got != 900 {
		t.Fatalf("carol: want balance 900 after settle, got %d", got)
	}
	// After payments started, the payer is locked. New tab for this check.
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id2 := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id2, bob)
	AddMember(cross(cur), id2, carol)
	AddExpense(cross(cur), id2, "Nasi Padang", 900, "equal", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id2)
	expectPanic(t, "cannot change the payer after payments", func() {
		setPayerInner(alice, id2, bob)
	})
}

func TestAddMemberAfterPaymentRejected(cur realm, t *testing.T) {
	resetState()
	alice, bob := addr("alice"), addr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, addr("carol"))
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	// No new members once money has moved.
	expectPanic(t, "cannot add a member after payments", func() {
		addMemberInner(alice, id, addr("dave"))
	})
	// But a member added BEFORE any payment owes nothing for the earlier
	// expense and only joins later ones.
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id2 := CreateTab(cross(cur), "Bukber")
	AddExpense(cross(cur), id2, "Nasi Padang", 900, "equal", "")
	AddMember(cross(cur), id2, bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ := MyShare(cross(cur), id2)
	if owed != 0 {
		t.Fatalf("bob: want owed 0 for pre-join expense, got %d", owed)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	AddExpense(cross(cur), id2, "Es Teh", 200, "equal", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	owed, _ = MyShare(cross(cur), id2)
	if owed != 100 {
		t.Fatalf("bob: want owed 100 after joining, got %d", owed)
	}
}

func TestMutationsAfterSettle(cur realm, t *testing.T) {
	resetState()
	alice, bob := addr("alice"), addr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, addr("carol"))
	AddExpense(cross(cur), id, "Nasi Padang", 600, "equal", "")
	fundRealm(1000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	// Carol still owes 200, so settle first needs her payment.
	testing.SetRealm(testing.NewUserRealm(addr("carol")))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	Settle(cross(cur), id)
	// Everything mutating is now rejected.
	expectPanic(t, "already settled", func() {
		addMemberInner(alice, id, addr("dave"))
	})
	expectPanic(t, "already settled", func() {
		addExpenseInner(alice, id, "Late", 100, "equal", "")
	})
	expectPanic(t, "already settled", func() {
		payShareInner(bob, id, chain.Coins{{Denom: Denom, Amount: 100}})
	})
	expectPanic(t, "already settled", func() {
		setPayerInner(alice, id, bob)
	})
}

func TestSettleForwardsExcessEscrow(cur realm, t *testing.T) {
	resetState()
	alice, bob := addr("alice"), addr("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, addr("carol"))
	AddExpense(cross(cur), id, "Nasi Padang", 600, "equal", "")
	fundRealm(1000000)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(addr("carol")))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 200}})
	PayShare(cross(cur), id)
	// Simulate stray coins landing in the escrow (e.g. someone sent ugnot
	// straight to the realm address). Settle must forward everything to
	// the payer so no funds can get stuck.
	tabs[id].Escrow += 777
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	Settle(cross(cur), id)
	if got := balanceOf(alice); got != 600+777 {
		t.Fatalf("alice: want balance 1377 after settle, got %d", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	alice, bob, carol := addr("alice"), addr("bob"), addr("carol")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, bob)
	AddMember(cross(cur), id, carol)
	AddExpense(cross(cur), id, "Nasi Padang", 900, "equal", "")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 300}})
	PayShare(cross(cur), id)
	list := Render("")
	if !strings.Contains(list, "Bukber") || !strings.Contains(list, "Open") {
		t.Fatalf("list render missing tab: %q", list)
	}
	if !strings.Contains(list, "900 ugnot") {
		t.Fatalf("list render missing total: %q", list)
	}
	detail := Render("1")
	for _, want := range []string{
		"Bukber", "Nasi Padang", "equal", "900",
		shortAddr(bob), shortAddr(carol), "paid in full", "owes 300",
	} {
		if !strings.Contains(detail, want) {
			t.Fatalf("detail render missing %q:\n%s", want, detail)
		}
	}
	if got := Render("999"); got != "Tab not found." {
		t.Fatalf("want 'Tab not found.', got %q", got)
	}
	if got := Render("abc"); got != "Tab not found." {
		t.Fatalf("want 'Tab not found.' for bad path, got %q", got)
	}
	_ = id
}

func TestMyShareRejectsNonMember(cur realm, t *testing.T) {
	resetState()
	alice := addr("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	noCoins()
	id := CreateTab(cross(cur), "Bukber")
	AddMember(cross(cur), id, addr("bob"))
	AddMember(cross(cur), id, addr("carol"))
	// MyShare has no AssertOriginCall guard (it is a read), so revive
	// observes the real validation panic here.
	testing.SetRealm(testing.NewUserRealm(addr("outsider")))
	r := revive(func() { MyShare(cross(cur), id) })
	if r == nil {
		t.Fatalf("expected abort for non-member MyShare, got none")
	}
	if msg := abortString(r); !strings.Contains(msg, "not a member") {
		t.Fatalf("unexpected abort value: %q", msg)
	}
}
