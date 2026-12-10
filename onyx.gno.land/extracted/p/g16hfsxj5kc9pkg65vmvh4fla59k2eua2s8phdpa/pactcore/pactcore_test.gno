package pactcore

import (
	"strings"
	"testing"

	"gno.land/p/g16hfsxj5kc9pkg65vmvh4fla59k2eua2s8phdpa/bpsplit"
)

func TestStoreFlowAndRender(t *testing.T) {
	st := NewStore()

	if !strings.Contains(st.Render("/"), "No pacts created yet.") {
		t.Fatal("expected empty index message")
	}

	splits := []bpsplit.Split{
		{Address: "g1alice", Bps: 7000},
		{Address: "g1bob", Bps: 3000},
	}

	pid, err := st.CreatePact("g1creator", "Hackathon Crew", splits)
	if err != nil {
		t.Fatalf("unexpected CreatePact error: %v", err)
	}
	if pid != 1 {
		t.Fatalf("expected pact id 1, got %d", pid)
	}

	payouts, rem, err := st.PreviewPayouts(pid, 1000)
	if err != nil {
		t.Fatalf("unexpected PreviewPayouts error: %v", err)
	}
	if rem != 0 || len(payouts) != 2 || payouts[0].Amount != 700 || payouts[1].Amount != 300 {
		t.Fatalf("unexpected preview result: rem=%d payouts=%v", rem, payouts)
	}

	sid, err := st.RecordSettlement(pid, "g1creator", 1000)
	if err != nil {
		t.Fatalf("unexpected RecordSettlement error: %v", err)
	}
	if sid != 1 {
		t.Fatalf("expected settlement id 1, got %d", sid)
	}

	if !strings.Contains(st.Render("/pact/1"), "Hackathon Crew") {
		t.Fatal("expected pact detail render")
	}
	if !strings.Contains(st.Render("/settlement/1"), "Settlement #1") {
		t.Fatal("expected settlement detail render")
	}
	if !strings.Contains(st.Render("/pact/99"), "Pact not found.") {
		t.Fatal("expected missing pact message")
	}

	if err := st.SetPactActive(pid, false); err != nil {
		t.Fatalf("unexpected SetPactActive error: %v", err)
	}
	if _, err := st.RecordSettlement(pid, "g1creator", 500); err == nil {
		t.Fatal("expected error when settling inactive pact")
	}
}

func TestStoreEdgeCasesAndRoutes(t *testing.T) {
	st := NewStore()

	if _, err := st.CreatePact("", "Title", []bpsplit.Split{{Address: "g1a", Bps: 10000}}); err == nil {
		t.Fatal("expected error for empty creator")
	}
	if _, err := st.CreatePact("g1a", "   ", []bpsplit.Split{{Address: "g1a", Bps: 10000}}); err == nil {
		t.Fatal("expected error for blank title")
	}

	pid, err := st.CreatePact("g1a", "Uneven Split", []bpsplit.Split{
		{Address: "g1x", Bps: 3333},
		{Address: "g1y", Bps: 3333},
		{Address: "g1z", Bps: 3334},
	})
	if err != nil {
		t.Fatalf("unexpected CreatePact error: %v", err)
	}

	if _, _, err := st.PreviewPayouts(pid, 0); err == nil {
		t.Fatal("expected error for zero preview amount")
	}
	if _, err := st.RecordSettlement(pid, "g1a", -10); err == nil {
		t.Fatal("expected error for negative settlement amount")
	}
	if _, err := st.RecordSettlement(pid, "", 100); err == nil {
		t.Fatal("expected error for empty recorder")
	}

	payouts, rem, err := st.PreviewPayouts(pid, 100)
	if err != nil {
		t.Fatalf("unexpected PreviewPayouts error: %v", err)
	}
	if rem != 1 || payouts[0].Amount != 33 || payouts[1].Amount != 33 || payouts[2].Amount != 33 {
		t.Fatalf("unexpected uneven split result: rem=%d payouts=%v", rem, payouts)
	}

	if !strings.Contains(st.Render("/pact/abc"), "Invalid pact id.") {
		t.Fatal("expected invalid pact id message")
	}
	if !strings.Contains(st.Render("/settlement/99"), "Settlement not found.") {
		t.Fatal("expected missing settlement message")
	}
	if !strings.Contains(st.Render("/unknown/route"), "Not found:") {
		t.Fatal("expected not found message for unknown route")
	}
}
