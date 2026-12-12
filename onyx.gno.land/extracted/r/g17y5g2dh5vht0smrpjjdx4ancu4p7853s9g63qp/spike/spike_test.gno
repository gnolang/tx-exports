package spike

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

func resetState(op address) {
	operator = op
	entries = avl.Tree{}
	payloads = avl.Tree{}
	nextID = 0
}

func TestSpikeHappyPathAnd10KB(cur realm, t *testing.T) {
	op := testutils.TestAddress("operator")
	resetState(op)

	testing.SetRealm(testing.NewUserRealm(op))
	tenKB := strings.Repeat("a", 10240)
	id := StorePayload(cross(cur), "ten-kb-test", tenKB)
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}

	wantHash := ComputeSHA256Hex(tenKB)
	if len(wantHash) != 64 {
		t.Fatalf("expected 64-char sha256 hex, got %d", len(wantHash))
	}

	sum := GetSummary()
	if sum.Count != 1 || sum.LastHash != wantHash {
		t.Fatalf("unexpected summary: %+v", sum)
	}

	rendered := Render("")
	if !strings.Contains(rendered, `ten\-kb\-test`) || !strings.Contains(rendered, "10240") {
		t.Fatalf("render missing expected row: %s", rendered)
	}

	ClearPayload(cross(cur), 1)
	if payloads.Has(padID(1)) {
		t.Fatalf("expected payload to be cleared")
	}
}

func TestSpikeRejectsNonOperator(cur realm, t *testing.T) {
	op := testutils.TestAddress("operator")
	other := testutils.TestAddress("attacker")
	resetState(op)

	testing.SetRealm(testing.NewUserRealm(other))
	ex := revive(func() {
		StorePayload(cross(cur), "bad", "hello")
	})
	if ex == nil || !strings.Contains(ex.(string), "operator only") {
		t.Fatalf("expected 'operator only' abort, got %v", ex)
	}
}

func TestSpikeRejectsCodeRealm(cur realm, t *testing.T) {
	op := testutils.TestAddress("operator")
	resetState(op)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/evil"))
	ex := revive(func() {
		StorePayload(cross(cur), "bad", "hello")
	})
	if ex == nil || !strings.Contains(ex.(string), "direct user call only") {
		t.Fatalf("expected 'direct user call only' abort, got %v", ex)
	}
}

func TestSpikeMultiByteRunes(cur realm, t *testing.T) {
	op := testutils.TestAddress("operator")
	resetState(op)

	testing.SetRealm(testing.NewUserRealm(op))
	// 5 Bengali characters (15 UTF-8 bytes, 5 runes)
	txt := "\u09ac\u09be\u0982\u09b2\u09be"
	id := StorePayload(cross(cur), "utf8|pipe", txt)
	raw := entries.Get(padID(id))
	if raw == nil {
		t.Fatalf("entry missing")
	}
	e := raw.(*Entry)
	if e.RuneLen != 5 || e.ByteLen != 15 {
		t.Fatalf("expected 5 runes / 15 bytes, got %d / %d", e.RuneLen, e.ByteLen)
	}
	// Verify pipe in label is sanitized in table cell
	rendered := Render("")
	if !strings.Contains(rendered, `utf8\|pipe`) {
		t.Fatalf("expected sanitized pipe in table cell, got: %s", rendered)
	}
}
