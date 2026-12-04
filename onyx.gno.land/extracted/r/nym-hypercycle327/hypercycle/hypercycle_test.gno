package hypercycle

import (
	"chain"
	"chain/banker"
	"encoding/base64"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-continuum418/continuum"
)

func TestStage1ZeroCashNettingReserveSweepPreservesRTGSEdges(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice_s1")
	bob := testutils.TestAddress("bob_s1")
	carol := testutils.TestAddress("carol_s1")
	self := cur.Address()
	ro := banker.NewReadonlyBanker()

	// Post an active RTGS obligation before Stage 1 netting; SettleCycles MUST leave it untouched!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 7}})
	testing.SetRealm(testing.NewUserRealm(carol))
	rtgsID := PostCashObligation(cross(cur), bob, 8_000, "Strict RTGS invoice")

	// Seed 5-party intersecting NET graph (39,500 gross across 6 NET edges).
	testing.SetRealm(testing.NewUserRealm(alice))
	SeedMultilateralGraph(cross(cur))

	activeNet0, activeRTGS0, _, bounty0, _, _ := GetGraphStats()
	if activeNet0 != 6 || activeRTGS0 != 1 || bounty0 != 7 {
		t.Fatalf("expected 6 NET and 1 RTGS (bounty 7), got net=%d rtgs=%d bounty=%d", activeNet0, activeRTGS0, bounty0)
	}

	// Stage 1: SettleCycles clears 36,000 across 2 overlapping NET cycles with $0 cash,
	// leaving 3 residual NET DAG edges (3,500) and the 1 RTGS edge untouched.
	cleared1, paid1 := SettleCycles(cross(cur))
	if cleared1 != 36_000 || paid1 != 0 {
		t.Fatalf("expected (36000, 0) from SettleCycles, got (%d, %d)", cleared1, paid1)
	}

	activeNet1, activeRTGS1, _, bounty1, clearedVol1, _ := GetGraphStats()
	if activeNet1 != 3 || activeRTGS1 != 1 || bounty1 != 7 || clearedVol1 != 36_000 {
		t.Fatalf("RTGS or residual NET corrupted after SettleCycles: net=%d rtgs=%d bounty=%d cleared=%d",
			activeNet1, activeRTGS1, bounty1, clearedVol1)
	}

	// Real ugnot reserve deposit + bilateral NET obligation swept automatically via BankerTypeRealmSend.
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 5_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	if bal := DepositReserve(cross(cur)); bal != 5_000 {
		t.Fatalf("expected alice reserve=5000, got %d", bal)
	}
	PostObligation(cross(cur), bob, 2_000, "Reserve-backed NET invoice")

	bobBefore := ro.GetCoin(bob, "ugnot")
	cleared2, paid2 := SettleCycles(cross(cur))
	if cleared2 != 0 || paid2 != 2_000 {
		t.Fatalf("expected (0, 2000) reserve sweep, got (%d, %d)", cleared2, paid2)
	}
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 2_000 {
		t.Fatalf("expected bob received 2000 real ugnot, got %d", got)
	}
	if got := ReserveOf(alice); got != 3_000 {
		t.Fatalf("expected alice remaining reserve=3000, got %d", got)
	}

	// Withdraw remaining reserve and cancel the untouched RTGS obligation (verifying full 7 ugnot refund).
	WithdrawReserve(cross(cur), 3_000)
	if got := ReserveOf(alice); got != 0 {
		t.Fatalf("expected alice reserve=0 after withdraw, got %d", got)
	}

	carolBefore := ro.GetCoin(carol, "ugnot")
	testing.SetRealm(testing.NewUserRealm(carol))
	CancelObligation(cross(cur), rtgsID)
	if got := ro.GetCoin(carol, "ugnot") - carolBefore; got != 7 {
		t.Fatalf("expected carol refunded 7 ugnot bounty, got %d", got)
	}

	// Clean up the 3 residual seeded NET edges via sponsor cancellation.
	var seededRem []uint64
	for _, o := range obligations {
		seededRem = append(seededRem, o.ID)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range seededRem {
		CancelObligation(cross(cur), id)
	}
}

func TestDebtorQuotaGuardsAndCancelBountyRefund(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice_quota")
	bob := testutils.TestAddress("bob_quota")
	outsider := testutils.TestAddress("outsider_quota")
	self := cur.Address()
	ro := banker.NewReadonlyBanker()

	testing.SetRealm(testing.NewUserRealm(alice))

	// Parameter guards on PostObligation.
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		PostObligation(cross(cur), bob, MinObligationAmount-1, "dust")
	})
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		PostObligation(cross(cur), alice, 500, "self-loop")
	})
	uassert.AbortsWithMessage(t, cur, ErrInvalidObligation.Error(), func() {
		PostObligation(cross(cur), bob, 500, strings.Repeat("x", MaxMemoLen+1))
	})

	// PostCashObligation without attached bounty (< 1 ugnot) must abort with ErrInsufficientFlashFee.
	uassert.AbortsWithMessage(t, cur, ErrInsufficientFlashFee.Error(), func() {
		PostCashObligation(cross(cur), bob, 1_000, "missing bounty")
	})

	// Enforce MaxObligationsPerDebtor = 16 anti-griefing quota per debtor.
	ids := make([]uint64, 0, MaxObligationsPerDebtor)
	for i := 0; i < MaxObligationsPerDebtor; i++ {
		id := PostObligation(cross(cur), bob, 250, "quota leg")
		ids = append(ids, id)
	}

	// 17th obligation from the same debtor must abort with ErrDebtorQuotaExceeded.
	uassert.AbortsWithMessage(t, cur, ErrDebtorQuotaExceeded.Error(), func() {
		PostObligation(cross(cur), bob, 250, "17th net overflow")
	})

	// Distinct debtor (bob) is unaffected by alice's per-debtor quota!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 6}})
	testing.SetRealm(testing.NewUserRealm(bob))
	bobCashID := PostCashObligation(cross(cur), alice, 12_000, "bob rtgs")

	// Outsider cannot cancel bob's obligation.
	testing.SetRealm(testing.NewUserRealm(outsider))
	uassert.AbortsWithMessage(t, cur, ErrUnauthorized.Error(), func() {
		CancelObligation(cross(cur), bobCashID)
	})

	// Bob cancels his RTGS obligation and gets exact 6 ugnot bounty refunded.
	bobBefore := ro.GetCoin(bob, "ugnot")
	testing.SetRealm(testing.NewUserRealm(bob))
	CancelObligation(cross(cur), bobCashID)
	if got := ro.GetCoin(bob, "ugnot") - bobBefore; got != 6 {
		t.Fatalf("expected 6 ugnot refund to bob, got %d", got)
	}

	// Clean up alice's 16 obligations.
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range ids {
		CancelObligation(cross(cur), id)
	}
}

func TestUnifiedRTGSFlashBridgeCycleSeedAndPartialUnequalRing(cur realm, t *testing.T) {
	lp := testutils.TestAddress("continuum_lp")
	sponsor := testutils.TestAddress("rtgs_sponsor")
	deskA := testutils.TestAddress("rtgs_desk_a")
	deskB := testutils.TestAddress("rtgs_desk_b")
	deskC := testutils.TestAddress("rtgs_desk_c")
	self := cur.Address()
	ro := banker.NewReadonlyBanker()

	// 1. Bootstrap a real Continuum market + isolated sub-realm liquidity vault funded with 50,000 ugnot.
	tok, _ := grc20.NewToken("Test Asset", "TST", 6, 0, cur)
	testing.SetRealm(testing.NewUserRealm(lp))
	mktID := continuum.CreateMarket(cross(cur), "TST_GNOT", tok, 10, 100, 10_000, 1_000)
	vaultID := continuum.CreateBandVault(cross(cur), mktID, 500, 2_000, 1_000)

	_, vaultSubAddr0, _, _, _, _ := continuum.GetVaultSnapshot(vaultID)
	testing.IssueCoins(vaultSubAddr0, chain.Coins{{Denom: "ugnot", Amount: 50_000}})
	continuum.SyncVault(cross(cur), vaultID)

	_, vaultSubAddr, _, _, quoteBefore, active := continuum.GetVaultSnapshot(vaultID)
	if !active || quoteBefore != 50_000 {
		t.Fatalf("expected active continuum vault with 50000 quote, got active=%v quote=%d", active, quoteBefore)
	}

	// No active RTGS cycle yet -> FlashBridgeCycle must abort with ErrNoRTGSCycleFound.
	testing.SetRealm(testing.NewUserRealm(sponsor))
	uassert.AbortsWithMessage(t, cur, ErrNoRTGSCycleFound.Error(), func() {
		FlashBridgeCycle(cross(cur), vaultID)
	})

	// 2. Test SeedRTGSDeadlock fee guard (< 5 ugnot aborts), sponsor cancel refund, then live FlashBridgeCycle!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 3}})
	uassert.AbortsWithMessage(t, cur, ErrInsufficientFlashFee.Error(), func() {
		SeedRTGSDeadlock(cross(cur))
	})

	// Add 2 more ugnot -> total unassigned = 5 ugnot (exact 5 bps minFee for 10,000 bottleneck).
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 2}})
	s1, s2, s3 := SeedRTGSDeadlock(cross(cur))

	// Verify sponsor can cancel all 3 seeded legs and recover the 5 ugnot bounty.
	sponsorBefore := ro.GetCoin(sponsor, "ugnot")
	CancelObligation(cross(cur), s1)
	CancelObligation(cross(cur), s2)
	CancelObligation(cross(cur), s3)
	if got := ro.GetCoin(sponsor, "ugnot") - sponsorBefore; got != 5 {
		t.Fatalf("expected sponsor refunded 5 ugnot on seeded deadlock cancel, got %d", got)
	}

	// Re-seed RTGS deadlock with 5 ugnot and bridge atomically through Continuum Vault #1!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 5}})
	SeedRTGSDeadlock(cross(cur))

	clearedSeed, prinSeed, feeSeed := FlashBridgeCycle(cross(cur), vaultID)
	if clearedSeed != 30_000 || prinSeed != 10_000 || feeSeed != 5 {
		t.Fatalf("expected (30000, 10000, 5) from seeded FlashBridgeCycle, got (%d, %d, %d)",
			clearedSeed, prinSeed, feeSeed)
	}
	if got := ro.GetCoin(vaultSubAddr, "ugnot"); got != 50_005 {
		t.Fatalf("expected Continuum vault sub-realm balance 50005 (+5 LP fee), got %d", got)
	}

	// 3. Test 3-party unequal PostCashObligation cycle:
	//    deskA -> deskB: 15,000 ugnot (bounty 9)
	//    deskB -> deskC: 10,000 ugnot (bounty 2)  <-- bottleneck b = 10,000
	//    deskC -> deskA: 12,000 ugnot (bounty 1)
	//    Expected: b = 10,000 clears 30,000 gross; deskB->deskC deleted (contributes full 2 bounty);
	//    deskA->deskB reduced to 5,000 (contributes 9*10000/15000 = 6 bounty, retains 3 bounty);
	//    deskC->deskA reduced to 2,000 (contributes 0 bounty, retains 1 bounty);
	//    total feePaid = 8 ugnot sent to Continuum LP vault!
	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 9}})
	testing.SetRealm(testing.NewUserRealm(deskA))
	idAB := PostCashObligation(cross(cur), deskB, 15_000, "RTGS leg A->B")

	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 2}})
	testing.SetRealm(testing.NewUserRealm(deskB))
	_ = PostCashObligation(cross(cur), deskC, 10_000, "RTGS leg B->C")

	testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 1}})
	testing.SetRealm(testing.NewUserRealm(deskC))
	idCA := PostCashObligation(cross(cur), deskA, 12_000, "RTGS leg C->A")

	testing.SetRealm(testing.NewUserRealm(sponsor))
	clearedPartial, prinPartial, feePartial := FlashBridgeCycle(cross(cur), vaultID)
	if clearedPartial != 30_000 || prinPartial != 10_000 || feePartial != 8 {
		t.Fatalf("expected (30000, 10000, 8) on unequal RTGS cycle, got (%d, %d, %d)",
			clearedPartial, prinPartial, feePartial)
	}
	if got := ro.GetCoin(vaultSubAddr, "ugnot"); got != 50_013 {
		t.Fatalf("expected Continuum vault sub-realm balance 50013 (+8 LP fee), got %d", got)
	}

	_, activeRTGSAfter, resAfter, bountyAfter, _, flashVolAfter := GetGraphStats()
	if activeRTGSAfter != 2 || bountyAfter != 4 || flashVolAfter != 20_000 {
		t.Fatalf("expected 2 residual RTGS edges with 4 ugnot escrowed bounty and 20000 flashVol, got rtgs=%d bounty=%d flash=%d",
			activeRTGSAfter, bountyAfter, flashVolAfter)
	}
	if got := ro.GetCoin(self, "ugnot"); got != resAfter+bountyAfter {
		t.Fatalf("exact bank accounting invariant violated: bank=%d != reserves(%d)+bounty(%d)",
			got, resAfter, bountyAfter)
	}

	// Residual RTGS graph is now acyclic (deskA->deskB and deskC->deskA); next FlashBridgeCycle must abort.
	uassert.AbortsWithMessage(t, cur, ErrNoRTGSCycleFound.Error(), func() {
		FlashBridgeCycle(cross(cur), vaultID)
	})

	// Cancel remaining partial RTGS obligations and verify exact leftover bounty refunds (3 and 1 ugnot).
	deskABefore := ro.GetCoin(deskA, "ugnot")
	testing.SetRealm(testing.NewUserRealm(deskA))
	CancelObligation(cross(cur), idAB)
	if got := ro.GetCoin(deskA, "ugnot") - deskABefore; got != 3 {
		t.Fatalf("expected deskA refunded remaining 3 ugnot bounty, got %d", got)
	}

	deskCBefore := ro.GetCoin(deskC, "ugnot")
	testing.SetRealm(testing.NewUserRealm(deskC))
	CancelObligation(cross(cur), idCA)
	if got := ro.GetCoin(deskC, "ugnot") - deskCBefore; got != 1 {
		t.Fatalf("expected deskC refunded remaining 1 ugnot bounty, got %d", got)
	}

	_, finalRTGS, finalRes, finalBounty, _, _ := GetGraphStats()
	if finalRTGS != 0 || finalBounty != 0 || ro.GetCoin(self, "ugnot") != finalRes {
		t.Fatalf("expected clean zero RTGS & bounty state, got rtgs=%d bounty=%d bank=%d",
			finalRTGS, finalBounty, ro.GetCoin(self, "ugnot"))
	}
}

func TestTwelveNodeChordSVGColorsAndAgentFeedUnder1800Bytes(cur realm, t *testing.T) {
	self := cur.Address()
	var cleanup []struct {
		id     uint64
		debtor address
	}

	// Post 8 NET obligations + 2 RTGS obligations across 10 distinct parties to exercise
	// the 12-node circular chord SVG (verifying both cyan NET and amber/gold RTGS strokes)
	// and verify :agent feed stays strictly < 1800 bytes without Base64 SVG.
	for i := 0; i < 8; i++ {
		d := testutils.TestAddress("svg_party_" + strconv.Itoa(i))
		c := testutils.TestAddress("svg_party_" + strconv.Itoa(i+1))
		testing.SetRealm(testing.NewUserRealm(d))
		oid := PostObligation(cross(cur), c, 300, "multilateral net leg")
		cleanup = append(cleanup, struct {
			id     uint64
			debtor address
		}{oid, d})
	}
	for i := 8; i < 10; i++ {
		d := testutils.TestAddress("svg_party_" + strconv.Itoa(i))
		c := testutils.TestAddress("svg_party_" + strconv.Itoa((i+1)%10))
		testing.IssueCoins(self, chain.Coins{{Denom: "ugnot", Amount: 2}})
		testing.SetRealm(testing.NewUserRealm(d))
		oid := PostCashObligation(cross(cur), c, 1_500, "multilateral rtgs leg")
		cleanup = append(cleanup, struct {
			id     uint64
			debtor address
		}{oid, d})
	}

	fullRender := Render("")
	const prefix = "data:image/svg+xml;base64,"
	pos := strings.Index(fullRender, prefix)
	if pos < 0 {
		t.Fatalf("expected Base64 SVG in Render(\"\")")
	}
	if !strings.Contains(fullRender, "/r/nym-hypercycle327/hypercycle:agent") {
		t.Fatalf("expected @nym-hypercycle327 :agent link in Render(\"\")")
	}

	// Decode Base64 SVG payload and assert both cyan NET (#22d3ee) and gold RTGS (#f59e0b) chord strokes appear.
	b64Start := pos + len(prefix)
	b64End := strings.IndexByte(fullRender[b64Start:], ')')
	if b64End <= 0 {
		t.Fatalf("malformed Base64 SVG markdown image in Render(\"\")")
	}
	rawSVG, err := base64.StdEncoding.DecodeString(fullRender[b64Start : b64Start+b64End])
	if err != nil {
		t.Fatalf("failed to decode SVG base64: %v", err)
	}
	svgStr := string(rawSVG)
	if !strings.Contains(svgStr, "#22d3ee") || !strings.Contains(svgStr, "#f59e0b") {
		t.Fatalf("expected both NET (#22d3ee) and RTGS (#f59e0b) chord colors in SVG:\n%s", svgStr)
	}

	agentOut := Render("agent")
	if len(agentOut) == 0 || len(agentOut) >= 1800 {
		t.Fatalf("expected :agent output < 1800 bytes, got %d bytes:\n%s", len(agentOut), agentOut)
	}
	if strings.Contains(agentOut, prefix) {
		t.Fatalf(":agent output must NOT contain Base64 SVG")
	}
	if !strings.Contains(agentOut, "gno.land/r/nym-hypercycle327/hypercycle") ||
		!strings.Contains(agentOut, "FlashBridgeCycle") ||
		!strings.Contains(agentOut, "PostCashObligation") ||
		!strings.Contains(agentOut, "GetGraphStats()") {
		t.Fatalf("expected updated @nym-hypercycle327 gnomcp invocations in :agent output:\n%s", agentOut)
	}

	for _, item := range cleanup {
		testing.SetRealm(testing.NewUserRealm(item.debtor))
		CancelObligation(cross(cur), item.id)
	}
}
