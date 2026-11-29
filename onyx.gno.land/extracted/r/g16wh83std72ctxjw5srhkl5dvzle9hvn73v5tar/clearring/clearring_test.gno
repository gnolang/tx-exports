package clearring

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	addrAlice    = testutils.TestAddress("alice")
	addrBob      = testutils.TestAddress("bob")
	addrCarol    = testutils.TestAddress("carol")
	addrDave     = testutils.TestAddress("dave")
	addrEve      = testutils.TestAddress("eve")
	addrFrank    = testutils.TestAddress("frank")
	addrKeeper   = testutils.TestAddress("keeper")
	addrAttacker = testutils.TestAddress("attacker")
)

func clearringRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring")
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("expected abort/panic for %s, but succeeded", label)
	}
}

func TestDebtorOnlyAuthAndInvoiceApproval(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Auth & Invoice Ring")

	// Creditor (Bob) proposes an invoice saying Alice owes Bob 2 GNOT.
	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	invID := ProposeInvoice(cross(cur), ringID, addrAlice, 2_000_000, "Audit invoice #1")

	snap := GetObligation(invID)
	if snap.Status != StatusPendingDebtor {
		t.Fatalf("expected pending_debtor, got %s", snap.Status)
	}
	// Pending invoice must NOT inflate ring gross issued!
	if GetRing(ringID).TotalGrossIssued != 0 {
		t.Fatalf("pending invoice must not count toward active gross issued")
	}

	// SECURITY: Creditor Bob CANNOT unilaterally accept his own proposed invoice!
	assertAborts(t, "creditor self-accept", func() {
		AcceptInvoice(cross(cur), invID)
	})

	// SECURITY: Third-party Attacker CANNOT accept Alice's invoice!
	testing.SetOriginCaller(addrAttacker)
	testing.SetRealm(testing.NewUserRealm(addrAttacker))
	assertAborts(t, "attacker accept", func() {
		AcceptInvoice(cross(cur), invID)
	})

	// SECURITY: Third-party Attacker CANNOT cancel pending invoice!
	assertAborts(t, "attacker cancel pending", func() {
		CancelPendingInvoice(cross(cur), invID)
	})

	// Debtor (Alice) explicitly accepts -> becomes active!
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	AcceptInvoice(cross(cur), invID)
	if GetObligation(invID).Status != StatusActive {
		t.Fatalf("expected active after debtor acceptance, got %s", GetObligation(invID).Status)
	}
	if GetRing(ringID).TotalGrossIssued != 2_000_000 {
		t.Fatalf("expected 2000000 gross issued after acceptance, got %d", GetRing(ringID).TotalGrossIssued)
	}

	// Active obligation can no longer be cancelled via CancelPendingInvoice.
	assertAborts(t, "cancel active obligation", func() {
		CancelPendingInvoice(cross(cur), invID)
	})

	// Pending invoice cancellation works for debtor (rejection) and creditor (withdrawal).
	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	badInv := ProposeInvoice(cross(cur), ringID, addrAlice, 9_999_999, "Bogus invoice")

	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	CancelPendingInvoice(cross(cur), badInv)
	if GetObligation(badInv).Status != StatusCancelled || GetObligation(badInv).RemainingAmount != 0 {
		t.Fatalf("expected cancelled with 0 remaining, got %+v", GetObligation(badInv))
	}
}

func TestFourNodeCycleClearingZeroCash(cur realm, t *testing.T) {
	// Flagship example:
	// A->B 4 GNOT, B->C 3 GNOT, C->D 3.5 GNOT, D->A 5 GNOT (15.5 GNOT gross)
	// Clearing cancels 3.0 GNOT x 4 = 12.0 GNOT with 0 ugnot cash!
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Flagship 4-Node Guild Ring")
	RegisterMemberLabel(cross(cur), ringID, "Auditor")
	obAB := AcknowledgeDebt(cross(cur), ringID, addrBob, 4_000_000, "Indexer API hosting")

	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	RegisterMemberLabel(cross(cur), ringID, "Indexer")
	obBC := AcknowledgeDebt(cross(cur), ringID, addrCarol, 3_000_000, "Brand & UI design")

	testing.SetOriginCaller(addrCarol)
	testing.SetRealm(testing.NewUserRealm(addrCarol))
	RegisterMemberLabel(cross(cur), ringID, "Designer")
	obCD := AcknowledgeDebt(cross(cur), ringID, addrDave, 3_500_000, "RPC node ops")

	testing.SetOriginCaller(addrDave)
	testing.SetRealm(testing.NewUserRealm(addrDave))
	RegisterMemberLabel(cross(cur), ringID, "Infra")
	obDA := AcknowledgeDebt(cross(cur), ringID, addrAlice, 5_000_000, "Realm security audit")

	// Capture exact net positions before clearing.
	beforeBals := GetRingMemberBalances(ringID)
	beforeNet := make(map[string]int64)
	for _, b := range beforeBals {
		beforeNet[b.Address.String()] = b.NetPosition
	}
	if beforeNet[addrAlice.String()] != 1_000_000 ||
		beforeNet[addrBob.String()] != 1_000_000 ||
		beforeNet[addrCarol.String()] != -500_000 ||
		beforeNet[addrDave.String()] != -1_500_000 {
		t.Fatalf("unexpected pre-clearing net positions: %v", beforeNet)
	}

	// Execute atomic cycle clearing.
	cycles, grossCleared := ClearCycles(cross(cur), ringID)
	if cycles != 1 || grossCleared != 12_000_000 {
		t.Fatalf("expected 1 cycle & 12,000,000 ugnot cleared, got cycles=%d gross=%d", cycles, grossCleared)
	}

	// Verify exact post-clearing edge balances and statuses.
	if GetObligation(obAB).RemainingAmount != 1_000_000 || GetObligation(obAB).CycleReducedAmount != 3_000_000 {
		t.Fatalf("unexpected obAB: %+v", GetObligation(obAB))
	}
	if GetObligation(obBC).RemainingAmount != 0 || GetObligation(obBC).Status != StatusCleared {
		t.Fatalf("obBC must be fully cleared: %+v", GetObligation(obBC))
	}
	if GetObligation(obCD).RemainingAmount != 500_000 {
		t.Fatalf("unexpected obCD: %+v", GetObligation(obCD))
	}
	if GetObligation(obDA).RemainingAmount != 2_000_000 {
		t.Fatalf("unexpected obDA: %+v", GetObligation(obDA))
	}

	// Verify EXACT net-position conservation for every single member!
	afterBals := GetRingMemberBalances(ringID)
	for _, b := range afterBals {
		if b.NetPosition != beforeNet[b.Address.String()] {
			t.Fatalf("CONSERVATION VIOLATION for %s: before=%d after=%d", b.Address, beforeNet[b.Address.String()], b.NetPosition)
		}
	}

	rs := GetRing(ringID)
	if rs.TotalGrossIssued != 15_500_000 || rs.TotalCycleCleared != 12_000_000 || rs.OpenResidual != 3_500_000 || rs.LiquiditySavedBps != 7741 {
		t.Fatalf("unexpected ring stats: %+v", rs)
	}
	ev := GetClearingEvent(rs.LastRoundID)
	if !ev.Conserved || ev.NetDrift != 0 || ev.EdgesCleared != 1 || ev.EdgesReduced != 3 {
		t.Fatalf("unexpected forensic clearing event: %+v", ev)
	}
}

func TestFigureEightOverlappingCyclesNetting(cur realm, t *testing.T) {
	// Overlapping 3-cycle (Alice->Bob->Carol->Alice) and 4-cycle (Carol->Dave->Eve->Frank->Carol)
	// sharing hub vertex Carol!
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Figure-8 Hub Ring")
	AcknowledgeDebt(cross(cur), ringID, addrBob, 1_500_000, "loop1-a")

	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	AcknowledgeDebt(cross(cur), ringID, addrCarol, 1_000_000, "loop1-b")

	testing.SetOriginCaller(addrCarol)
	testing.SetRealm(testing.NewUserRealm(addrCarol))
	AcknowledgeDebt(cross(cur), ringID, addrAlice, 1_200_000, "loop1-c")
	AcknowledgeDebt(cross(cur), ringID, addrDave, 2_500_000, "loop2-a")

	testing.SetOriginCaller(addrDave)
	testing.SetRealm(testing.NewUserRealm(addrDave))
	AcknowledgeDebt(cross(cur), ringID, addrEve, 2_000_000, "loop2-b")

	testing.SetOriginCaller(addrEve)
	testing.SetRealm(testing.NewUserRealm(addrEve))
	AcknowledgeDebt(cross(cur), ringID, addrFrank, 2_200_000, "loop2-c")

	testing.SetOriginCaller(addrFrank)
	testing.SetRealm(testing.NewUserRealm(addrFrank))
	AcknowledgeDebt(cross(cur), ringID, addrCarol, 1_800_000, "loop2-d")

	beforeBals := GetRingMemberBalances(ringID)
	beforeNet := make(map[string]int64)
	for _, b := range beforeBals {
		beforeNet[b.Address.String()] = b.NetPosition
	}

	cycles, grossCleared := ClearCycles(cross(cur), ringID)
	// Loop 1: 1.0 GNOT x 3 = 3.0 GNOT; Loop 2: 1.8 GNOT x 4 = 7.2 GNOT => Total = 10.2 GNOT!
	if cycles != 2 || grossCleared != 10_200_000 {
		t.Fatalf("expected 2 cycles and 10,200,000 ugnot cleared, got cycles=%d gross=%d", cycles, grossCleared)
	}

	afterBals := GetRingMemberBalances(ringID)
	for _, b := range afterBals {
		if b.NetPosition != beforeNet[b.Address.String()] {
			t.Fatalf("figure-8 conservation drift on %s: before=%d after=%d", b.Address, beforeNet[b.Address.String()], b.NetPosition)
		}
	}

	// Second call is an idempotent no-op (0 cycles remain).
	cycles2, gross2 := ClearCycles(cross(cur), ringID)
	if cycles2 != 0 || gross2 != 0 {
		t.Fatalf("expected 0 cycles on second pass, got %d / %d", cycles2, gross2)
	}
}

func TestResidualCashSettlementWithOverpaymentRefund(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrDave)
	testing.SetRealm(testing.NewUserRealm(addrDave))
	ringID := CreateRing(cross(cur), "Cash Settlement Ring")
	obID := AcknowledgeDebt(cross(cur), ringID, addrAlice, 2_000_000, "Residual audit fee")

	// Non-debtor cannot settle!
	testing.SetOriginCaller(addrAttacker)
	testing.SetRealm(testing.NewUserRealm(addrAttacker))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	assertAborts(t, "non-debtor settle", func() {
		SettleObligation(cross(cur), obID)
	})
	testing.SetOriginSend(chain.Coins{})

	// Code realm cannot bypass EOA IsUserCall() guard!
	testing.SetOriginCaller(addrDave)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/proxy"))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	assertAborts(t, "non-EOA payment guard", func() {
		SettleObligation(cross(cur), obID)
	})
	testing.SetOriginSend(chain.Coins{})

	// 1. Partial cash settlement: Dave sends 500,000 ugnot -> 1,500,000 remaining.
	testing.SetOriginCaller(addrDave)
	testing.SetRealm(testing.NewUserRealm(addrDave))
	testing.IssueCoins(clearringRealmAddr(), chain.Coins{chain.NewCoin("ugnot", 2_500_000)})
	ro := banker.NewReadonlyBanker()
	aliceBefore := ro.GetCoins(addrAlice).AmountOf("ugnot")
	daveBefore := ro.GetCoins(addrDave).AmountOf("ugnot")

	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 500_000)})
	paid, refunded := SettleObligation(cross(cur), obID)
	testing.SetOriginSend(chain.Coins{})
	if paid != 500_000 || refunded != 0 {
		t.Fatalf("unexpected partial settle result: paid=%d refunded=%d", paid, refunded)
	}
	if GetObligation(obID).RemainingAmount != 1_500_000 || GetObligation(obID).Status != StatusActive {
		t.Fatalf("unexpected post-partial state: %+v", GetObligation(obID))
	}

	// 2. Full settlement WITH overpayment: Dave sends 2,000,000 ugnot for 1,500,000 remaining!
	//    Alice gets exact 1,500,000 and Dave is refunded exact 500,000!
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 2_000_000)})
	paid2, refunded2 := SettleObligation(cross(cur), obID)
	testing.SetOriginSend(chain.Coins{})
	if paid2 != 1_500_000 || refunded2 != 500_000 {
		t.Fatalf("unexpected full settle+refund result: paid=%d refunded=%d", paid2, refunded2)
	}

	aliceAfter := ro.GetCoins(addrAlice).AmountOf("ugnot")
	daveAfter := ro.GetCoins(addrDave).AmountOf("ugnot")
	if aliceAfter-aliceBefore != 2_000_000 {
		t.Fatalf("creditor should receive exact 2,000,000 ugnot, got delta=%d", aliceAfter-aliceBefore)
	}
	if daveAfter-daveBefore != 500_000 {
		t.Fatalf("debtor should receive exact 500,000 ugnot overpayment refund, got delta=%d", daveAfter-daveBefore)
	}
	if GetObligation(obID).Status != StatusSettled || GetObligation(obID).RemainingAmount != 0 || GetObligation(obID).CashSettledAmount != 2_000_000 {
		t.Fatalf("unexpected settled obligation: %+v", GetObligation(obID))
	}
	if GetRing(ringID).TotalCashSettled != 2_000_000 || GetRing(ringID).OpenResidual != 0 {
		t.Fatalf("unexpected ring cash stats: %+v", GetRing(ringID))
	}
}

func TestPermissionlessClearingByThirdParty(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Keeper Clearing Ring")
	AcknowledgeDebt(cross(cur), ringID, addrBob, 750_000, "m1")

	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	AcknowledgeDebt(cross(cur), ringID, addrCarol, 750_000, "m2")

	testing.SetOriginCaller(addrCarol)
	testing.SetRealm(testing.NewUserRealm(addrCarol))
	AcknowledgeDebt(cross(cur), ringID, addrAlice, 750_000, "m3")

	// Unrelated 3rd-party keeper clears the cycle permissionlessly!
	testing.SetOriginCaller(addrKeeper)
	testing.SetRealm(testing.NewUserRealm(addrKeeper))
	cycles, gross := ClearCycles(cross(cur), ringID)
	if cycles != 1 || gross != 2_250_000 {
		t.Fatalf("expected keeper clearing 1 cycle / 2,250,000 ugnot, got %d / %d", cycles, gross)
	}
	ev := GetClearingEvent(GetRing(ringID).LastRoundID)
	if ev.TriggeredBy != addrKeeper {
		t.Fatalf("expected TriggeredBy=%s, got %s", addrKeeper, ev.TriggeredBy)
	}
}

func TestCrossRealmDebtBindingAndAuth(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Cross-Realm Ring")

	// EOA cannot call RegisterCrossRealmDebt directly.
	assertAborts(t, "EOA calling RegisterCrossRealmDebt", func() {
		RegisterCrossRealmDebt(cross(cur), ringID, addrBob, 500_000, "invalid EOA")
	})

	// External code realm binds its OWN realm address cleanly!
	const daoPkg = "gno.land/r/demo/guild_dao"
	daoAddr := chain.PackageAddress(daoPkg)
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewCodeRealm(daoPkg))
	obID := RegisterCrossRealmDebt(cross(cur), ringID, addrBob, 1_000_000, "DAO contributor grant")

	snap := GetObligation(obID)
	if snap.Debtor != daoAddr || snap.Creditor != addrBob || snap.Status != StatusActive {
		t.Fatalf("unexpected cross-realm obligation: %+v", snap)
	}
	if lbl := GetMemberLabel(ringID, daoAddr); lbl != "guild_dao" {
		t.Fatalf("expected auto-assigned short package label 'guild_dao', got %q", lbl)
	}
}

func TestInvalidInputsRejected(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Validation Ring")

	assertAborts(t, "empty ring name", func() {
		CreateRing(cross(cur), "   ")
	})
	assertAborts(t, "self-debt", func() {
		AcknowledgeDebt(cross(cur), ringID, addrAlice, 100, "self")
	})
	assertAborts(t, "zero amount", func() {
		AcknowledgeDebt(cross(cur), ringID, addrBob, 0, "zero")
	})
	assertAborts(t, "negative amount", func() {
		AcknowledgeDebt(cross(cur), ringID, addrBob, -50, "neg")
	})
	assertAborts(t, "unknown ring", func() {
		AcknowledgeDebt(cross(cur), 99999, addrBob, 100, "missing")
	})
	assertAborts(t, "empty member label", func() {
		RegisterMemberLabel(cross(cur), ringID, "  ")
	})
}

func TestMemberBalanceSheetAndProtocolStats(cur realm, t *testing.T) {
	beforeProto := GetProtocolStats()

	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	ringID := CreateRing(cross(cur), "Balance Sheet Query Ring")
	RegisterMemberLabel(cross(cur), ringID, "TreasuryA")
	AcknowledgeDebt(cross(cur), ringID, addrBob, 900_000, "infra")

	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	RegisterMemberLabel(cross(cur), ringID, "VendorB")
	AcknowledgeDebt(cross(cur), ringID, addrAlice, 400_000, "rebate")

	ClearCycles(cross(cur), ringID)

	bals := GetRingMemberBalances(ringID)
	if len(bals) != 2 {
		t.Fatalf("expected 2 members in balance sheet, got %d", len(bals))
	}
	foundA, foundB := false, false
	for _, b := range bals {
		if b.Address == addrAlice {
			foundA = true
			if b.Label != "TreasuryA" || b.GrossPayable != 500_000 || b.GrossReceivable != 0 || b.NetPosition != -500_000 || b.CycleClearedVol != 800_000 {
				t.Fatalf("unexpected Alice balance sheet: %+v", b)
			}
		}
		if b.Address == addrBob {
			foundB = true
			if b.Label != "VendorB" || b.GrossPayable != 0 || b.GrossReceivable != 500_000 || b.NetPosition != 500_000 || b.CycleClearedVol != 800_000 {
				t.Fatalf("unexpected Bob balance sheet: %+v", b)
			}
		}
	}
	if !foundA || !foundB {
		t.Fatal("missing expected members in balance sheet")
	}

	afterProto := GetProtocolStats()
	if afterProto.RingCount != beforeProto.RingCount+1 ||
		afterProto.TotalGrossIssued != beforeProto.TotalGrossIssued+1_300_000 ||
		afterProto.TotalCycleCleared != beforeProto.TotalCycleCleared+800_000 {
		t.Fatalf("unexpected protocol stats delta: before=%+v after=%+v", beforeProto, afterProto)
	}
}

func TestRenderAllFourRoutesAndXSSSanitization(cur realm, t *testing.T) {
	testing.SetOriginCaller(addrAlice)
	testing.SetRealm(testing.NewUserRealm(addrAlice))
	hostileName := `<script>x</script> | <gno-button href="x" label="y" /> $GNOT`
	ringID := CreateRing(cross(cur), hostileName)
	RegisterMemberLabel(cross(cur), ringID, `<img onerror=1>`)
	obID := AcknowledgeDebt(cross(cur), ringID, addrBob, 1_000_000, `Memo <script>x</script> $USD`)

	testing.SetOriginCaller(addrBob)
	testing.SetRealm(testing.NewUserRealm(addrBob))
	RegisterMemberLabel(cross(cur), ringID, "BobHub")
	AcknowledgeDebt(cross(cur), ringID, addrAlice, 600_000, "Return invoice")

	ClearCycles(cross(cur), ringID)

	// 1. Home route ""
	home := Render("")
	if !strings.Contains(home, "# ClearRing") || !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatal("home render missing header or base64 SVG visualizations")
	}
	if strings.Contains(home, "<script>") || strings.Contains(home, `<gno-button href="x"`) {
		t.Fatal("XSS FAILURE: unsanitized user markup leaked into home Render")
	}
	if !strings.Contains(home, `<gno-form exec="CreateRing">`) {
		t.Fatal("home render missing CreateRing form")
	}

	// 2. Ring route "ring/<id>"
	rPage := Render("ring/" + strconv.FormatUint(ringID, 10))
	if !strings.Contains(rPage, "Live Clearing Network Topology") || !strings.Contains(rPage, "Member Net-Position Balance Sheet") {
		t.Fatal("ring dashboard missing topology graph or balance sheet")
	}
	if !strings.Contains(rPage, "data:image/svg+xml;base64,") {
		t.Fatal("ring dashboard missing inline SVG graph")
	}
	if strings.Contains(rPage, "<script>") || strings.Contains(rPage, `type="hidden"`) {
		t.Fatal("ring dashboard violated XSS or no-hidden-input policy")
	}
	if !strings.Contains(rPage, `readonly="true"`) {
		t.Fatal("ring dashboard form should use transparent readonly ringID")
	}

	// 3. Obligation route "obligation/<id>"
	oPage := Render("obligation/" + strconv.FormatUint(obID, 10))
	if !strings.Contains(oPage, "Forensic Settlement Receipt") || !strings.Contains(oPage, "Cycle-Cleared (0 Cash)") {
		t.Fatal("obligation receipt missing expected fields")
	}
	if strings.Contains(oPage, "<script>") {
		t.Fatal("XSS FAILURE: raw script leaked into obligation receipt")
	}

	// 4. Member route "member/<addr>"
	mPage := Render("member/" + addrAlice.String())
	if !strings.Contains(mPage, "Member Portfolio") || !strings.Contains(mPage, "Participating Clearing Rings") {
		t.Fatal("member portfolio missing expected sections")
	}

	// 5. Unknown route -> clean Not Found
	nf := Render("unknown/route")
	if !strings.Contains(nf, "Not Found") {
		t.Fatal("unknown route should render clean Not Found page")
	}
}
