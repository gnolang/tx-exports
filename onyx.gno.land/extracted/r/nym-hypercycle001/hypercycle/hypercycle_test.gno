package hypercycle

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestSeedSettleAndRealUgnotReserveSettlement(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	self := cur.Address()

	// 1. Seed 5-party intersecting ring and verify $0-cash cycle netting.
	testing.SetRealm(testing.NewUserRealm(alice))
	n := SeedMultilateralGraph(cross(cur))
	if n != 6 {
		t.Fatalf("expected 6 seeded obligations, got %d", n)
	}
	res := SettleCycles(cross(cur))
	if res.TotalCleared != 36_000 || res.CompressionBps != 9113 {
		t.Fatalf("expected 36000 cleared (9113 bps), got %+v", res)
	}

	// 2. Real ugnot reserve deposit + bilateral obligation settled automatically from reserve!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 5000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	if bal := DepositReserve(cross(cur)); bal != 5000 {
		t.Fatalf("expected alice reserve=5000, got %d", bal)
	}
	PostObligation(cross(cur), bob, 2000, "Real ugnot invoice")
	SettleCycles(cross(cur))

	ro := banker.NewReadonlyBanker()
	if got := ro.GetCoin(bob, "ugnot"); got != 2000 {
		t.Fatalf("expected bob received 2000 real ugnot, got %d", got)
	}
	if got := ReserveOf(alice); got != 3000 {
		t.Fatalf("expected alice remaining reserve=3000, got %d", got)
	}

	// Verify withdraw of remaining reserve.
	WithdrawReserve(cross(cur), 3000)
	if got := ReserveOf(alice); got != 0 {
		t.Fatalf("expected alice reserve=0 after withdraw, got %d", got)
	}

	// Render check (Base64 SVG, shortened headers, and :agent link).
	out := Render("")
	if !strings.Contains(out, "data:image/svg+xml;base64,") ||
		!strings.Contains(out, "| Epoch | Height | Gross | Cleared | Paid | Residual | Compr | Rings |") ||
		!strings.Contains(out, "/r/nym-hypercycle001/hypercycle:agent") {
		t.Fatalf("expected Base64 SVG, shortened Epoch header, and :agent link in Render")
	}
}

func TestObligationGuardsAndCancelObligation(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice_ob")
	bob := testutils.TestAddress("bob_ob")

	testing.SetRealm(testing.NewUserRealm(alice))

	// Dust obligation (< 100) must abort with ErrInvalidObligation.
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		PostObligation(cross(cur), bob, 99, "dust")
	})

	// Oversized memo (> 120 bytes) must abort with ErrInvalidObligation.
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		PostObligation(cross(cur), bob, 500, strings.Repeat("m", 121))
	})

	id := PostObligation(cross(cur), bob, 500, "Voidable invoice")
	beforeCount := len(obligations)

	// Non-debtor (bob) cannot cancel alice's obligation.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		CancelObligation(cross(cur), id)
	})

	// Original debtor (alice) cancels unsettled obligation cleanly.
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelObligation(cross(cur), id)
	if len(obligations) != beforeCount-1 {
		t.Fatalf("expected obligations count %d after cancel, got %d", beforeCount-1, len(obligations))
	}

	// Cancelling again must abort with ErrObligationNotFound.
	uassert.AbortsWithMessage(t, cur, ErrObligationNotFound.Error(), func() {
		CancelObligation(cross(cur), id)
	})
}

func TestCashGatedRingFeeGuardAndCancelRefund(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice_dl")
	bob := testutils.TestAddress("bob_dl")
	self := cur.Address()
	ro := banker.NewReadonlyBanker()

	// Insufficient flash fee (gap=100,000 requires minFee=50 ugnot; attach only 10 ugnot).
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 10}})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrInsufficientFlashFee.Error(), func() {
		CreateCashGatedRing(cross(cur), 100_000)
	})

	// Gap exceeding MaxGapAmount must abort with ErrInvalidObligation.
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		CreateCashGatedRing(cross(cur), MaxGapAmount+1)
	})

	// Add 40 more ugnot (total unassigned = 50 ugnot == minFee for 100,000 gap).
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 40}})
	dlID := CreateCashGatedRing(cross(cur), 100_000)

	outWithDL := Render("")
	if !strings.Contains(outWithDL, "| ID | Gap | Ring Cleared | Fee | Vault | Status | Height |") {
		t.Fatalf("expected shortened Flash Bridges header in Render")
	}

	// Non-creator cannot cancel deadlock.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		CancelCashGatedRing(cross(cur), dlID)
	})

	// Creator cancels unsettled deadlock and gets full 50 ugnot refund.
	aliceBefore := ro.GetCoin(alice, "ugnot")
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelCashGatedRing(cross(cur), dlID)
	aliceAfter := ro.GetCoin(alice, "ugnot")
	if aliceAfter-aliceBefore != 50 {
		t.Fatalf("expected 50 ugnot refunded to alice, got %d", aliceAfter-aliceBefore)
	}
}

func TestTwelveNodeChordSVGAndAgentFeedUnder1800Bytes(cur realm, t *testing.T) {
	// Post obligations across 9 distinct parties (>6 nodes) to exercise 12-node chord coordinates
	// and verify :agent feed stays strictly < 1800 bytes without Base64 SVG.
	var created []struct {
		id     uint64
		debtor address
	}
	for i := 0; i < 8; i++ {
		d := testutils.TestAddress("party_" + strconv.Itoa(i))
		c := testutils.TestAddress("party_" + strconv.Itoa(i+1))
		testing.SetRealm(testing.NewUserRealm(d))
		oid := PostObligation(cross(cur), c, 250, "multilateral leg")
		created = append(created, struct {
			id     uint64
			debtor address
		}{oid, d})
	}

	fullRender := Render("")
	if !strings.Contains(fullRender, "data:image/svg+xml;base64,") {
		t.Fatalf("expected Base64 SVG in main Render")
	}

	agentOut := Render("agent")
	if len(agentOut) == 0 || len(agentOut) >= 1800 {
		t.Fatalf("expected :agent output < 1800 bytes, got %d bytes:\n%s", len(agentOut), agentOut)
	}
	if strings.Contains(agentOut, "data:image/svg+xml;base64,") {
		t.Fatalf(":agent output must NOT contain Base64 SVG")
	}
	if !strings.Contains(agentOut, "gno_eval") || !strings.Contains(agentOut, "gno_call") || !strings.Contains(agentOut, "SettleCycles") {
		t.Fatalf("expected gnomcp invocations in :agent output, got:\n%s", agentOut)
	}

	// Clean up posted obligations via CancelObligation.
	for _, item := range created {
		testing.SetRealm(testing.NewUserRealm(item.debtor))
		CancelObligation(cross(cur), item.id)
	}
}
