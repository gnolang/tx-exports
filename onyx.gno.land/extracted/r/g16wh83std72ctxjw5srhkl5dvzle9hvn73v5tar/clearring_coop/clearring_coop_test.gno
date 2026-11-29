package clearring_coop

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring"
)

var (
	cSteward    = testutils.TestAddress("coop_steward")
	cNewSteward = testutils.TestAddress("coop_new_steward")
	cAlice      = testutils.TestAddress("coop_alice")
	cBob        = testutils.TestAddress("coop_bob")
	cKeeper     = testutils.TestAddress("coop_keeper")
	cAttacker   = testutils.TestAddress("coop_attacker")
)

func coopRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring_coop")
}

func assertAborts(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Errorf("expected abort/panic for %s, but succeeded", label)
	}
}

func TestEndToEndCrossRealmCoopClearing(cur realm, t *testing.T) {
	// 1. Steward initializes Cooperative Clearing Ring on ClearRing via cross(cur).
	testing.SetOriginCaller(cSteward)
	testing.SetRealm(testing.NewUserRealm(cSteward))
	ringID := SetupCoopRing(cross(cur), "Builder Guild Cooperative")
	if CoopRingID() != ringID || CoopSteward() != cSteward {
		t.Fatalf("unexpected coop setup: ringID=%d steward=%s", CoopRingID(), CoopSteward())
	}
	if lbl := clearring.GetMemberLabel(ringID, coopRealmAddr()); lbl != "Guild Coop" {
		t.Fatalf("expected Guild Coop label on ClearRing, got %q", lbl)
	}

	// Duplicate init must abort.
	assertAborts(t, "duplicate SetupCoopRing", func() {
		SetupCoopRing(cross(cur), "Duplicate")
	})

	// Unauthorized non-steward cannot bind cooperative treasury payables!
	testing.SetOriginCaller(cAttacker)
	testing.SetRealm(testing.NewUserRealm(cAttacker))
	assertAborts(t, "non-steward RecordGuildPayable", func() {
		RecordGuildPayable(cross(cur), cAttacker, 1_000_000, "unauthorized drain")
	})

	// 2. Steward records Cooperative Treasury -> Alice (3.0 GNOT) via RegisterCrossRealmDebt!
	testing.SetOriginCaller(cSteward)
	testing.SetRealm(testing.NewUserRealm(cSteward))
	obCoopAlice := RecordGuildPayable(cross(cur), cAlice, 3_000_000, "Q4 security review sprint")

	// 3. Alice acknowledges debt to Bob (4.0 GNOT) on ClearRing.
	testing.SetOriginCaller(cAlice)
	testing.SetRealm(testing.NewUserRealm(cAlice))
	clearring.RegisterMemberLabel(cross(cur), ringID, "Alice")
	obAliceBob := clearring.AcknowledgeDebt(cross(cur), ringID, cBob, 4_000_000, "Indexer cluster")

	// 4. Bob acknowledges membership dues owed back to Cooperative Realm (3.5 GNOT), closing the 3-node loop!
	testing.SetOriginCaller(cBob)
	testing.SetRealm(testing.NewUserRealm(cBob))
	clearring.RegisterMemberLabel(cross(cur), ringID, "Bob")
	obBobCoop := clearring.AcknowledgeDebt(cross(cur), ringID, coopRealmAddr(), 3_500_000, "Guild co-op dues")

	// Capture exact net positions before clearing.
	beforeBals := clearring.GetRingMemberBalances(ringID)
	beforeNet := make(map[string]int64)
	for _, b := range beforeBals {
		beforeNet[b.Address.String()] = b.NetPosition
	}

	// 5. Permissionless keeper triggers cross-realm RunCoopClearing -> 3.0 GNOT x 3 = 9.0 GNOT cleared with 0 cash!
	testing.SetOriginCaller(cKeeper)
	testing.SetRealm(testing.NewUserRealm(cKeeper))
	cycles, gross := RunCoopClearing(cross(cur))
	if cycles != 1 || gross != 9_000_000 {
		t.Fatalf("expected 1 cycle / 9,000,000 ugnot cleared, got cycles=%d gross=%d", cycles, gross)
	}

	// Verify obligations: Coop->Alice fully cleared, Alice->Bob 1.0 GNOT, Bob->Coop 0.5 GNOT!
	if ob := clearring.GetObligation(obCoopAlice); ob.Status != clearring.StatusCleared || ob.RemainingAmount != 0 {
		t.Fatalf("expected Coop->Alice fully cleared, got %+v", ob)
	}
	if ob := clearring.GetObligation(obAliceBob); ob.RemainingAmount != 1_000_000 {
		t.Fatalf("expected Alice->Bob remaining 1,000,000, got %+v", ob)
	}
	if ob := clearring.GetObligation(obBobCoop); ob.RemainingAmount != 500_000 {
		t.Fatalf("expected Bob->Coop remaining 500,000, got %+v", ob)
	}

	// Verify exact net-position conservation across every participant including the Cooperative Realm!
	for _, b := range clearring.GetRingMemberBalances(ringID) {
		if b.NetPosition != beforeNet[b.Address.String()] {
			t.Fatalf("cross-realm conservation drift on %s: before=%d after=%d", b.Address, beforeNet[b.Address.String()], b.NetPosition)
		}
	}

	// 6. Steward rotation works cleanly.
	testing.SetOriginCaller(cSteward)
	testing.SetRealm(testing.NewUserRealm(cSteward))
	TransferSteward(cross(cur), cNewSteward)
	if CoopSteward() != cNewSteward {
		t.Fatalf("steward transfer failed")
	}

	// 7. Render smoke check verifies live ring link and cleared stats.
	md := Render("")
	ridStr := strconv.FormatUint(ringID, 10)
	if !strings.Contains(md, ":ring/"+ridStr) || !strings.Contains(md, "9.00 GNOT") || !strings.Contains(md, "RegisterCrossRealmDebt") {
		t.Fatalf("clearring_coop Render() missing live ring link or cleared volume")
	}

	// 8. CoopStats matches cumulative clearing state.
	gotRing, gotRounds, gotCycles, gotGross := CoopStats()
	if gotRing != ringID || gotRounds != 1 || gotCycles != 1 || gotGross != 9_000_000 {
		t.Fatalf("unexpected CoopStats: ring=%d rounds=%d cycles=%d gross=%d", gotRing, gotRounds, gotCycles, gotGross)
	}
}

func TestNewStewardCanBindPayableAfterRotation(cur realm, t *testing.T) {
	// After TestEndToEndCrossRealmCoopClearing rotated steward to cNewSteward,
	// old steward must be rejected and new steward must be able to bind payables.
	testing.SetOriginCaller(cSteward)
	testing.SetRealm(testing.NewUserRealm(cSteward))
	assertAborts(t, "old steward after rotation", func() {
		RecordGuildPayable(cross(cur), cBob, 250_000, "stale authority")
	})

	testing.SetOriginCaller(cNewSteward)
	testing.SetRealm(testing.NewUserRealm(cNewSteward))
	obID := RecordGuildPayable(cross(cur), cBob, 250_000, "Post-rotation infra stipend")
	ob := clearring.GetObligation(obID)
	if ob.Debtor != coopRealmAddr() || ob.Creditor != cBob || ob.OriginalAmount != 250_000 {
		t.Fatalf("unexpected post-rotation obligation: %+v", ob)
	}
}
