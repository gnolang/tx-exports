package realmlens

import (
	"strings"
	"testing"
)

func TestPublishAndCount(cur realm, t *testing.T) {
	before := Count()

	idx := Publish(cross(cur), "gno.land/r/demo/counter", "Increment", 42000, 128, "", "happy path")
	if idx != before {
		t.Fatalf("expected index %d, got %d", before, idx)
	}
	if Count() != before+1 {
		t.Fatalf("expected %d reports, got %d", before+1, Count())
	}

	r, ok := GetReport(idx)
	if !ok {
		t.Fatal("report should exist")
	}
	if r.RealmPath != "gno.land/r/demo/counter" {
		t.Fatalf("unexpected realm path %q", r.RealmPath)
	}
	if r.Function != "Increment" {
		t.Fatalf("unexpected function %q", r.Function)
	}
	if r.GasUsed != 42000 {
		t.Fatalf("unexpected gas %d", r.GasUsed)
	}
	// The reporter comes from the realm context, so it must be a real address
	// and it must be the same address for every publish in this test.
	if !strings.HasPrefix(r.Reporter, "g1") || len(r.Reporter) != 40 {
		t.Fatalf("reporter should be a bech32 address, got %q", r.Reporter)
	}
	second := Publish(cross(cur), "gno.land/r/demo/counter", "Increment", 42000, 128, "", "again")
	r2, _ := GetReport(second)
	if r2.Reporter != r.Reporter {
		t.Fatalf("reporter must be stable, got %q then %q", r.Reporter, r2.Reporter)
	}
	if r.Height <= 0 {
		t.Fatalf("height should be set, got %d", r.Height)
	}
}

func TestValidate(t *testing.T) {
	cases := []struct {
		name    string
		path    string
		fn      string
		sig     string
		note    string
		gas     int64
		bytes   int64
		wantErr bool
	}{
		{"valid realm", "gno.land/r/demo/counter", "Increment", "", "ok", 1, 1, false},
		{"valid package", "gno.land/p/demo/avl", "", "", "", 0, 0, false},
		{"bad prefix", "r/demo/counter", "Increment", "", "", 1, 1, true},
		{"long note", "gno.land/r/demo/counter", "Increment", "", strings.Repeat("a", MaxNoteLen+1), 1, 1, true},
		{"negative gas", "gno.land/r/demo/counter", "Increment", "", "", -1, 1, true},
		{"gas over cap", "gno.land/r/demo/counter", "Increment", "", "", MaxGasCap + 1, 1, true},
		{"negative bytes", "gno.land/r/demo/counter", "Increment", "", "", 1, -1, true},
		{"long path", "gno.land/r/" + strings.Repeat("a", MaxPathLen), "Increment", "", "", 1, 1, true},
	}

	for _, tc := range cases {
		got := validate(tc.path, tc.fn, tc.sig, tc.note, tc.gas, tc.bytes)
		if tc.wantErr && got == "" {
			t.Fatalf("%s: expected an error", tc.name)
		}
		if !tc.wantErr && got != "" {
			t.Fatalf("%s: unexpected error %q", tc.name, got)
		}
	}
}

func TestLatestAndHasSignature(cur realm, t *testing.T) {
	Publish(cross(cur), "gno.land/r/demo/board", "Post", 100, 10, "abort: unauthorized", "first")
	Publish(cross(cur), "gno.land/r/demo/board", "Post", 120, 10, "abort: unauthorized", "second")

	latest, ok := Latest("gno.land/r/demo/board")
	if !ok {
		t.Fatal("expected a report for the board realm")
	}
	if latest.GasUsed != 120 {
		t.Fatalf("Latest should return the newest report, got gas %d", latest.GasUsed)
	}

	if !HasSignature("gno.land/r/demo/board", "abort: unauthorized") {
		t.Fatal("signature should be found")
	}
	if HasSignature("gno.land/r/demo/board", "OutOfGasError") {
		t.Fatal("unknown signature must not match")
	}
	if _, found := Latest("gno.land/r/does/not/exist"); found {
		t.Fatal("missing realm should not match")
	}
}

func TestRender(cur realm, t *testing.T) {
	Publish(cross(cur), "gno.land/r/demo/tokens", "Transfer", 90000, 256, "abort: insufficient balance", "reproduced once")

	out := Render("")
	if out == "" {
		t.Fatal("Render must return markdown")
	}
	if !strings.Contains(out, "# RealmLens registry") {
		t.Fatal("Render should have a heading")
	}
	if !strings.Contains(out, "gno.land/r/demo/tokens") {
		t.Fatal("Render should list the report")
	}
	if !strings.Contains(out, "abort: insufficient balance") {
		t.Fatal("Render should show the error signature")
	}
}

func TestGetReportOutOfRange(t *testing.T) {
	if _, ok := GetReport(-1); ok {
		t.Fatal("negative index must not resolve")
	}
	if _, ok := GetReport(10_000); ok {
		t.Fatal("large index must not resolve")
	}
}

func TestAllReturnsCopy(cur realm, t *testing.T) {
	Publish(cross(cur), "gno.land/r/demo/copy", "Set", 5, 5, "", "")

	all := All()
	if len(all) != Count() {
		t.Fatalf("All length %d, Count %d", len(all), Count())
	}
	all[0].Function = "mutated"
	again := All()
	if again[0].Function == "mutated" {
		t.Fatal("All must return a copy, not the stored slice")
	}
}
