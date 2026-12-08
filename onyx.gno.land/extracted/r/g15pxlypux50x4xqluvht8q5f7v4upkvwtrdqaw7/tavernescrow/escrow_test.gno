package tavernescrow

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

// This test file deliberately uses only the standard library (plus the
// revive builtin) so `gno test` works anywhere with no chain downloads:
// the realm itself has zero external dependencies, and its tests match.
//
// One testing quirk worth knowing: testing.SetRealm must be called
// directly in the test function. The caller override binds to the
// frame that calls SetRealm, so hiding it inside a helper leaves the
// next cross(cur) call seeing a stale caller. SetOriginSend inside a
// helper is fine.

const pkgPath = "gno.land/r/g15pxlypux50x4xqluvht8q5f7v4upkvwtrdqaw7/tavernescrow"

// Fixed valid bech32 addresses (from the official Gno examples). Tests
// assert balance deltas, so sharing addresses across tests is safe.
var (
	payerAddr    = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
	payeeAddr    = address("g1wfjkx6tsd9jkuap3ta047h6lta047h6lkk20gv")
	arbiterAddr  = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	strangerAddr = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
)

func resetState() {
	escrows = nil
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func realmBalance() int64 {
	return balance(chain.PackageAddress(pkgPath))
}

// createLocked locks `amount` ugnot from whoever the test currently
// impersonates via SetRealm: SetOriginSend sets the tx envelope
// CreateEscrow reads, and IssueCoins credits the realm the way the
// chain would when the envelope lands.
func createLocked(cur realm, payee, arbiter address, title string, deadlineSeconds, amount int64) int {
	testing.SetOriginSend(chain.Coins{{Denom: denom, Amount: amount}})
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{{Denom: denom, Amount: amount}})
	id := CreateEscrow(cross(cur), payee, arbiter, title, deadlineSeconds)
	testing.SetOriginSend(chain.Coins{})
	return id
}

func assertEq(t *testing.T, want, got any) {
	t.Helper()
	if want != got {
		t.Fatalf("want %v, got %v", want, got)
	}
}

func assertTrue(t *testing.T, cond bool, msg string) {
	t.Helper()
	if !cond {
		t.Fatalf("assertion failed: %s", msg)
	}
}

// assertAborts requires f to abort (panic across the realm boundary)
// with a message containing substr. revive is the Gno builtin that
// captures cross-realm aborts, the same mechanism uassert builds on;
// the recover wrapper also catches plain local panics (e.g. EscrowInfo
// on an unknown id, which never crosses a realm boundary).
func assertAborts(t *testing.T, substr string, f func()) {
	t.Helper()
	var r any
	func() {
		defer func() {
			if rec := recover(); rec != nil {
				r = rec
			}
		}()
		r = revive(f)
	}()
	if r == nil {
		t.Fatalf("expected abort containing %q, but the call succeeded", substr)
	}
	msg, ok := r.(string)
	if !ok {
		t.Fatalf("expected abort containing %q, got non-string panic %v", substr, r)
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, msg)
	}
}

func TestHappyPath(cur realm, t *testing.T) {
	defer resetState()
	realmBefore := realmBalance()
	payeeBefore := balance(payeeAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Logo design", 3600, 1000)
	assertEq(t, 1, id)
	assertEq(t, 1, Count())
	status, p, q, a, amt, title, _, pct := EscrowInfo(id)
	assertEq(t, "open", status)
	assertEq(t, payerAddr, p)
	assertEq(t, payeeAddr, q)
	assertEq(t, arbiterAddr, a)
	assertEq(t, int64(1000), amt)
	assertEq(t, "Logo design", title)
	assertEq(t, 0, pct)
	assertEq(t, realmBefore+1000, realmBalance())

	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	MarkDone(cross(cur), id)
	status, _, _, _, _, _, _, _ = EscrowInfo(id)
	assertEq(t, "done", status)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	Release(cross(cur), id)
	status, _, _, _, _, _, _, pct = EscrowInfo(id)
	assertEq(t, "released", status)
	assertEq(t, 100, pct)
	assertEq(t, payeeBefore+1000, balance(payeeAddr))
	assertEq(t, realmBefore, realmBalance())

	// Terminal: nothing may mutate a released escrow again.
	assertAborts(t, "cannot be released", func() { Release(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	assertAborts(t, "not open", func() { MarkDone(cross(cur), id) })
	assertAborts(t, "cannot be disputed", func() { Dispute(cross(cur), id) })
	assertAborts(t, "only an open escrow", func() { RefundTimeout(cross(cur), id) })
}

func TestReleaseFromOpen(cur realm, t *testing.T) {
	defer resetState()
	payeeBefore := balance(payeeAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Quick gig", 3600, 500)
	Release(cross(cur), id) // payer happy early, no MarkDone needed
	assertEq(t, payeeBefore+500, balance(payeeAddr))
}

func TestDisputeResolveFull(cur realm, t *testing.T) {
	defer resetState()
	payeeBefore := balance(payeeAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Website copy", 3600, 2000)
	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	MarkDone(cross(cur), id)
	Dispute(cross(cur), id) // payer stalling; payee escalates
	status, _, _, _, _, _, _, _ := EscrowInfo(id)
	assertEq(t, "disputed", status)

	// Frozen while disputed: payer cannot release around the arbiter.
	testing.SetRealm(testing.NewUserRealm(payerAddr))
	assertAborts(t, "cannot be released", func() { Release(cross(cur), id) })
	assertAborts(t, "only the arbiter", func() { Resolve(cross(cur), id, 100) })

	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	Resolve(cross(cur), id, 100)
	status, _, _, _, _, _, _, pct := EscrowInfo(id)
	assertEq(t, "resolved", status)
	assertEq(t, 100, pct)
	assertEq(t, payeeBefore+2000, balance(payeeAddr))
	assertAborts(t, "not disputed", func() { Resolve(cross(cur), id, 100) })
}

func TestDisputeResolveSplit(cur realm, t *testing.T) {
	defer resetState()
	payerBefore := balance(payerAddr)
	payeeBefore := balance(payeeAddr)

	// Odd amount exercises the rounding: 70% of 1001 = 700, rest 301.
	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Half-delivered audit", 3600, 1001)
	Dispute(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	Resolve(cross(cur), id, 70)
	assertEq(t, payeeBefore+700, balance(payeeAddr))
	assertEq(t, payerBefore+301, balance(payerAddr))
	_, _, _, _, _, _, _, pct := EscrowInfo(id)
	assertEq(t, 70, pct)
}

func TestResolveZero(cur realm, t *testing.T) {
	defer resetState()
	payerBefore := balance(payerAddr)
	payeeBefore := balance(payeeAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "No-show work", 3600, 800)
	Dispute(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	Resolve(cross(cur), id, 0)
	assertEq(t, payerBefore+800, balance(payerAddr))
	assertEq(t, payeeBefore, balance(payeeAddr))
}

func TestRefundTimeout(cur realm, t *testing.T) {
	defer resetState()
	payerBefore := balance(payerAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Never delivered", 60, 1500)
	assertAborts(t, "deadline not reached", func() { RefundTimeout(cross(cur), id) })

	testing.SkipHeights(13) // +65s of block time, past the 60s deadline

	// Too late to mark done now; the refund path owns this escrow.
	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	assertAborts(t, "deadline passed", func() { MarkDone(cross(cur), id) })

	// Anyone may trigger the refund; funds still land with the payer.
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	RefundTimeout(cross(cur), id)
	status, _, _, _, _, _, _, pct := EscrowInfo(id)
	assertEq(t, "refunded", status)
	assertEq(t, 0, pct)
	assertEq(t, payerBefore+1500, balance(payerAddr))
	assertAborts(t, "only an open escrow", func() { RefundTimeout(cross(cur), id) })
}

func TestDoneNotRefundable(cur realm, t *testing.T) {
	defer resetState()
	payeeBefore := balance(payeeAddr)

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Delivered in time", 60, 900)
	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	MarkDone(cross(cur), id)
	testing.SkipHeights(13) // deadline passes while awaiting the payer

	// Done escrows are never timeout-refundable; payer must release or dispute.
	testing.SetRealm(testing.NewUserRealm(payerAddr))
	assertAborts(t, "only an open escrow", func() { RefundTimeout(cross(cur), id) })
	Release(cross(cur), id)
	assertEq(t, payeeBefore+900, balance(payeeAddr))
}

func TestAuth(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(payerAddr))
	id := createLocked(cur, payeeAddr, arbiterAddr, "Auth checks", 3600, 100)

	assertAborts(t, "only the payee", func() { MarkDone(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(strangerAddr))
	assertAborts(t, "only the payee", func() { MarkDone(cross(cur), id) })
	assertAborts(t, "only the payer or payee", func() { Dispute(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(payeeAddr))
	assertAborts(t, "only the payer can release", func() { Release(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(arbiterAddr))
	assertAborts(t, "only the payer can release", func() { Release(cross(cur), id) })
	assertAborts(t, "only the payer or payee", func() { Dispute(cross(cur), id) })

	assertAborts(t, "unknown escrow id", func() { MarkDone(cross(cur), 99) })
	assertAborts(t, "unknown escrow id", func() { EscrowInfo(0) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	defer resetState()
	testing.SetRealm(testing.NewUserRealm(payerAddr))

	// No -send at all.
	testing.SetOriginSend(chain.Coins{})
	assertAborts(t, "exactly one positive ugnot", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", 3600)
	})
	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 100}})
	assertAborts(t, "exactly one positive ugnot", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", 3600)
	})
	// Two coins.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}, {Denom: "uatom", Amount: 5}})
	assertAborts(t, "exactly one positive ugnot", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", 3600)
	})

	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	assertAborts(t, "payee must differ", func() {
		CreateEscrow(cross(cur), payerAddr, arbiterAddr, "x", 3600)
	})
	assertAborts(t, "arbiter must be neutral", func() {
		CreateEscrow(cross(cur), payeeAddr, payerAddr, "x", 3600)
	})
	assertAborts(t, "arbiter must be neutral", func() {
		CreateEscrow(cross(cur), payeeAddr, payeeAddr, "x", 3600)
	})
	assertAborts(t, "invalid payee", func() {
		CreateEscrow(cross(cur), address("not-an-address"), arbiterAddr, "x", 3600)
	})
	assertAborts(t, "title must not be empty", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "", 3600)
	})
	assertAborts(t, "title too long", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, strings.Repeat("a", 141), 3600)
	})
	assertAborts(t, "deadline must be in the future", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", 0)
	})
	assertAborts(t, "deadline must be in the future", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", -5)
	})
	assertAborts(t, "deadline too far", func() {
		CreateEscrow(cross(cur), payeeAddr, arbiterAddr, "x", maxDeadlineSeconds+1)
	})
	testing.SetOriginSend(chain.Coins{})
	assertEq(t, 0, Count())
}

func TestRender(cur realm, t *testing.T) {
	defer resetState()
	home := Render("")
	assertTrue(t, strings.Contains(home, "Tavern Escrow"), "home should carry the title")
	assertTrue(t, strings.Contains(home, "No escrows yet"), "empty home should say so")

	testing.SetRealm(testing.NewUserRealm(payerAddr))
	createLocked(cur, payeeAddr, arbiterAddr, "evil](http://x) | #boom", 3600, 1234)
	createLocked(cur, payeeAddr, arbiterAddr, "Second job", 7200, 10)

	home = Render("")
	assertTrue(t, strings.Contains(home, "Second job"), "home should list titles")
	assertTrue(t, strings.Contains(home, "open"), "home should list status")
	assertTrue(t, !strings.Contains(home, "evil]("), "title must not inject a markdown link")
	assertTrue(t, !strings.Contains(home, "#boom"), "title must not inject a heading")

	detail := Render("1")
	assertTrue(t, strings.Contains(detail, "Escrow #1"), "detail should name the escrow")
	assertTrue(t, strings.Contains(detail, "1234ugnot"), "detail should show the amount")
	assertTrue(t, strings.Contains(detail, payerAddr.String()), "detail should show the payer")
	assertTrue(t, strings.Contains(detail, payeeAddr.String()), "detail should show the payee")
	assertTrue(t, strings.Contains(detail, arbiterAddr.String()), "detail should show the arbiter")

	assertTrue(t, strings.Contains(Render("99"), "not found"), "unknown id should 404")
	assertTrue(t, strings.Contains(Render("abc"), "not found"), "non-numeric path should 404")
}
