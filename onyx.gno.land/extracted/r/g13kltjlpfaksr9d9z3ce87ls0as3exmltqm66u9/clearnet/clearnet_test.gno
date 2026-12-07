package clearnet

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("%s: expected abort/panic, but succeeded", label)
	}
}

func TestDualConsentLifecycle(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// Alice proposes IOU to Bob (Alice owes Bob 1 GNOT)
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := ProposeIOU(cross(cur), DefaultCircleID, bob, 1_000_000, "Audit sprint invoice")

	o := GetObligation(id1)
	if o == nil || o.Status != StatusPendingCreditor || o.RemainingAmount != 1_000_000 {
		t.Fatalf("unexpected proposed IOU: %+v", o)
	}

	// Self-confirm by debtor must panic
	mustPanic(t, "debtor self-confirm", func() {
		ConfirmIOU(cross(cur), id1)
	})

	// Unrelated third party confirm must panic
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, "carol confirm", func() {
		ConfirmIOU(cross(cur), id1)
	})

	// Creditor confirms -> ACTIVE
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), id1)
	if got := GetObligation(id1).Status; got != StatusActive {
		t.Fatalf("expected ACTIVE, got %s", got)
	}

	// Bob requests IOU from Carol (Carol owes Bob 500k ugnot)
	id2 := RequestIOU(cross(cur), DefaultCircleID, carol, 500_000, "Design review")
	if got := GetObligation(id2).Status; got != StatusPendingDebtor {
		t.Fatalf("expected PENDING_DEBTOR, got %s", got)
	}

	// Creditor cannot self-confirm requested IOU
	mustPanic(t, "creditor self-confirm request", func() {
		ConfirmIOU(cross(cur), id2)
	})

	// Carol (debtor) cancels pending IOU
	testing.SetRealm(testing.NewUserRealm(carol))
	CancelIOU(cross(cur), id2)
	if got := GetObligation(id2).Status; got != StatusCancelled {
		t.Fatalf("expected CANCELLED, got %s", got)
	}

	// Active IOU cannot be cancelled
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "cancel active IOU", func() {
		CancelIOU(cross(cur), id1)
	})
}

func TestMultilateralThreePartyClearingAndConservation(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	keeper := testutils.TestAddress("keeper")

	// Alice -> Bob: 2.0 GNOT
	testing.SetRealm(testing.NewUserRealm(alice))
	idAB := ProposeIOU(cross(cur), DefaultCircleID, bob, 2_000_000, "Frontend build")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), idAB)

	// Bob -> Carol: 2.5 GNOT
	idBC := ProposeIOU(cross(cur), DefaultCircleID, carol, 2_500_000, "Security review")
	testing.SetRealm(testing.NewUserRealm(carol))
	ConfirmIOU(cross(cur), idBC)

	// Carol -> Alice: 1.5 GNOT
	idCA := ProposeIOU(cross(cur), DefaultCircleID, alice, 1_500_000, "Infra hosting")
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmIOU(cross(cur), idCA)

	// Preview cycle
	cyc, ok := PreviewBestCycle(DefaultCircleID)
	if !ok {
		t.Fatalf("expected clearable cycle")
	}
	if len(cyc.Nodes) != 3 || cyc.Bottleneck != 1_500_000 || cyc.LiquiditySaved != 4_500_000 {
		t.Fatalf("unexpected cycle preview: %+v", cyc)
	}

	// Snapshot net positions before clearing
	netAliceBefore := GetAccountSummary(alice).NetPosition
	netBobBefore := GetAccountSummary(bob).NetPosition
	netCarolBefore := GetAccountSummary(carol).NetPosition

	// Unrelated keeper triggers clearing permissionlessly
	testing.SetRealm(testing.NewUserRealm(keeper))
	saved := ClearCircle(cross(cur), DefaultCircleID, 10)
	if saved != 4_500_000 {
		t.Fatalf("expected 4,500,000 ugnot saved, got %d", saved)
	}

	// Verify residual obligations
	oAB := GetObligation(idAB)
	oBC := GetObligation(idBC)
	oCA := GetObligation(idCA)
	if oAB.RemainingAmount != 500_000 || oAB.Status != StatusActive {
		t.Fatalf("unexpected AB after clear: %+v", oAB)
	}
	if oBC.RemainingAmount != 1_000_000 || oBC.Status != StatusActive {
		t.Fatalf("unexpected BC after clear: %+v", oBC)
	}
	if oCA.RemainingAmount != 0 || oCA.Status != StatusCleared {
		t.Fatalf("unexpected CA after clear: %+v", oCA)
	}

	// Conservation invariant: every participant's net position MUST be unchanged
	sumAlice := GetAccountSummary(alice)
	sumBob := GetAccountSummary(bob)
	sumCarol := GetAccountSummary(carol)
	if sumAlice.NetPosition != netAliceBefore || sumBob.NetPosition != netBobBefore || sumCarol.NetPosition != netCarolBefore {
		t.Fatalf("net position changed! before=(%d,%d,%d) after=(%d,%d,%d)",
			netAliceBefore, netBobBefore, netCarolBefore,
			sumAlice.NetPosition, sumBob.NetPosition, sumCarol.NetPosition)
	}
	if sumAlice.LiquiditySaved != 1_500_000 || sumBob.LiquiditySaved != 1_500_000 || sumCarol.LiquiditySaved != 1_500_000 {
		t.Fatalf("unexpected per-account liquidity saved: %d %d %d",
			sumAlice.LiquiditySaved, sumBob.LiquiditySaved, sumCarol.LiquiditySaved)
	}

	// Idempotent re-clear returns 0
	if again := ClearCircle(cross(cur), DefaultCircleID, 10); again != 0 {
		t.Fatalf("expected 0 on second clear, got %d", again)
	}
}

func TestFIFOMultipleObligationsOnSameEdge(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// Two parallel obligations Alice -> Bob: 400k + 600k = 1,000k
	testing.SetRealm(testing.NewUserRealm(alice))
	idAB1 := ProposeIOU(cross(cur), DefaultCircleID, bob, 400_000, "Batch 1")
	idAB2 := ProposeIOU(cross(cur), DefaultCircleID, bob, 600_000, "Batch 2")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), idAB1)
	ConfirmIOU(cross(cur), idAB2)

	// Bob -> Carol: 700k; Carol -> Alice: 700k
	idBC := ProposeIOU(cross(cur), DefaultCircleID, carol, 700_000, "Ops")
	testing.SetRealm(testing.NewUserRealm(carol))
	ConfirmIOU(cross(cur), idBC)
	idCA := ProposeIOU(cross(cur), DefaultCircleID, alice, 700_000, "Design")
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmIOU(cross(cur), idCA)

	saved := ClearCircle(cross(cur), DefaultCircleID, 5)
	if saved != 2_100_000 {
		t.Fatalf("expected 2,100,000 saved, got %d", saved)
	}

	// FIFO check: idAB1 (400k) fully cleared; idAB2 (600k) reduced to 300k
	if o1 := GetObligation(idAB1); o1.Status != StatusCleared || o1.RemainingAmount != 0 {
		t.Fatalf("expected idAB1 CLEARED, got %+v", o1)
	}
	if o2 := GetObligation(idAB2); o2.Status != StatusActive || o2.RemainingAmount != 300_000 {
		t.Fatalf("expected idAB2 ACTIVE with 300k, got %+v", o2)
	}
}

func TestNativeUgnotSettlementAndOverpaymentRefund(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	realmAddr := cur.Address()

	testing.SetRealm(testing.NewUserRealm(alice))
	id := ProposeIOU(cross(cur), DefaultCircleID, bob, 500_000, "Settlement test")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), id)

	// EOA settles with overpayment (800k sent for 500k debt -> 500k to Bob, 300k refunded to Alice)
	roBanker := banker.NewReadonlyBanker()
	bobBefore := roBanker.GetCoin(bob, "ugnot")
	aliceBefore := roBanker.GetCoin(alice, "ugnot")
	realmBefore := roBanker.GetCoin(realmAddr, "ugnot")

	// Simulate chain crediting the 800k send-envelope to the realm on MsgCall
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 800_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 800_000)))
	testing.SetRealm(testing.NewUserRealm(alice))
	SettleIOU(cross(cur), id)

	o := GetObligation(id)
	if o.Status != StatusSettled || o.RemainingAmount != 0 {
		t.Fatalf("expected SETTLED with 0 remaining, got %+v", o)
	}
	if got := roBanker.GetCoin(bob, "ugnot") - bobBefore; got != 500_000 {
		t.Fatalf("expected Bob to receive 500k ugnot, got %d", got)
	}
	if got := roBanker.GetCoin(alice, "ugnot") - aliceBefore; got != 300_000 {
		t.Fatalf("expected Alice overpayment refund 300k ugnot, got %d", got)
	}
	if got := roBanker.GetCoin(realmAddr, "ugnot") - realmBefore; got != 0 {
		t.Fatalf("expected zero trapped coins in realm, got %d", got)
	}
}

func TestSettleRejectsNonEOASpoof(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := ProposeIOU(cross(cur), DefaultCircleID, bob, 500_000, "Spoof guard test")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), id)

	// Non-EOA (code realm) call to SettleIOU MUST abort
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/spoof"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	mustPanic(t, "non-EOA settle rejected", func() {
		SettleIOU(cross(cur), id)
	})
}

func TestForgiveAndCircleIsolation(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	CreateCircle(cross(cur), "dao-ops", "DAO Ops", "Contributor invoices")

	id1 := ProposeIOU(cross(cur), "dao-ops", bob, 1_000_000, "Op invoice")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), id1)

	// Debtor cannot forgive own debt
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "debtor forgive", func() {
		ForgiveIOU(cross(cur), id1, 100_000)
	})

	// Creditor forgives 400k, then full remaining
	testing.SetRealm(testing.NewUserRealm(bob))
	ForgiveIOU(cross(cur), id1, 400_000)
	if got := GetObligation(id1).RemainingAmount; got != 600_000 {
		t.Fatalf("expected 600k remaining, got %d", got)
	}
	ForgiveIOU(cross(cur), id1, 0)
	if got := GetObligation(id1).Status; got != StatusForgiven {
		t.Fatalf("expected FORGIVEN, got %s", got)
	}

	// Verify tavern circle unaffected by dao-ops
	if st := GetCircleStats(DefaultCircleID); st.TotalForgiven != 0 {
		t.Fatalf("expected tavern untouched, got %+v", st)
	}
	if st := GetCircleStats("dao-ops"); st.TotalForgiven != 1_000_000 {
		t.Fatalf("expected dao-ops forgiven 1M, got %+v", st)
	}
}

func TestRenderRoutesAndTxLinks(cur realm, t *testing.T) {
	initState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := ProposeIOU(cross(cur), DefaultCircleID, bob, 1_000_000, "Work A")
	testing.SetRealm(testing.NewUserRealm(bob))
	ConfirmIOU(cross(cur), id1)
	id2 := ProposeIOU(cross(cur), DefaultCircleID, carol, 1_000_000, "Work B")
	testing.SetRealm(testing.NewUserRealm(carol))
	ConfirmIOU(cross(cur), id2)
	id3 := ProposeIOU(cross(cur), DefaultCircleID, alice, 1_000_000, "Work C")
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmIOU(cross(cur), id3)

	home := Render("")
	if !strings.Contains(home, "Cycle Ready in") || !strings.Contains(home, "ClearCircle") {
		t.Fatalf("home render missing clearable cycle CTA:\n%s", home)
	}

	ClearCircle(cross(cur), DefaultCircleID, 5)

	routes := []string{
		"",
		"circles",
		"circle/tavern",
		"account/" + alice.String(),
		"iou/1",
		"receipts",
		"how",
	}
	for _, r := range routes {
		out := Render(r)
		if !strings.Contains(out, "ClearNet") {
			t.Fatalf("route %q missing ClearNet header", r)
		}
	}
	if rcpts := Render("receipts"); !strings.Contains(rcpts, "3 GNOT") {
		t.Fatalf("receipts page missing cleared volume:\n%s", rcpts)
	}
}
