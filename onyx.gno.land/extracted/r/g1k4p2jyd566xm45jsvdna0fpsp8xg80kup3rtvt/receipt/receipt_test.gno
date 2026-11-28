package receipt

import (
	"crypto/bech32"
	"strings"
	"testing"
)

// testAddress derives a deterministic test address from a short name:
// the name padded to 20 bytes, bech32-encoded with HRP "g". Same
// construction as the canonical test helper.
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// assertAborts fails the test unless fn aborts with exactly msg.
// Panics that cross a realm boundary become aborts, which recover()
// cannot catch — only Gno's revive() can. (Same mechanism as the
// canonical uassert.AbortsWithMessage.)
func assertAborts(cur realm, t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort %q, function did not abort", msg)
	}
	got, ok := r.(string)
	if !ok {
		if err, ok := r.(error); ok {
			got = err.Error()
		} else {
			t.Fatalf("expected abort %q, got non-string abort value", msg)
		}
	}
	if got != msg {
		t.Fatalf("expected abort %q, got %q", msg, got)
	}
}

// resetTestState clears the log. NOTE on vaultPkgPath: unit tests call
// Record directly, so Previous() is this test realm (the receipt
// realm itself). The binding is spoofed to the receipt's own path
// here so the log logic can be exercised; the real vault binding is
// covered by the vault package integration tests, and
// TestRecordNonVault proves the check rejects anyone else.
func resetTestState() {
	entries = nil
	nextID = 1
	vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/receipt"
}

func destAddr() address {
	return testAddress("dest")
}

func TestRecordAndGet(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	Record(cross(cur), "execute", 100, destAddr(), "first")
	Record(cross(cur), "propose", 800, destAddr(), "second")
	if Count() != 2 {
		t.Fatalf("expected count 2, got %d", Count())
	}

	r, ok := Get(1)
	if !ok {
		t.Fatalf("expected receipt 1")
	}
	if r.Action != "execute" || r.Amount != 100 || r.Reason != "first" {
		t.Fatalf("unexpected receipt 1: %+v", r)
	}
	if r.Time <= 0 {
		t.Fatalf("expected a timestamp, got %d", r.Time)
	}
	if r.Height < 0 {
		t.Fatalf("expected a height, got %d", r.Height)
	}

	if _, ok := Get(99); ok {
		t.Fatalf("expected unknown id to miss")
	}
}

func TestRecordNonVault(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	// Restore the real vault binding: a direct test call must fail.
	vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/vault"

	assertAborts(cur, t, "only the vault may record receipts", func() {
		Record(cross(cur), "execute", 100, destAddr(), "spoof")
	})
	if Count() != 0 {
		t.Fatalf("expected count 0, got %d", Count())
	}
}

func TestRecentOrder(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	Record(cross(cur), "execute", 10, destAddr(), "one")
	Record(cross(cur), "execute", 20, destAddr(), "two")
	Record(cross(cur), "execute", 30, destAddr(), "three")

	recent := Recent(2)
	if len(recent) != 2 {
		t.Fatalf("expected 2 recent, got %d", len(recent))
	}
	if recent[0].ID != 3 || recent[1].ID != 2 {
		t.Fatalf("expected newest-first [3 2], got [%d %d]", recent[0].ID, recent[1].ID)
	}
	if recent[0].Amount != 30 {
		t.Fatalf("expected newest amount 30, got %d", recent[0].Amount)
	}
}

func TestCapDropsOldest(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	for i := 0; i < maxEntries+5; i++ {
		Record(cross(cur), "execute", int64(i), destAddr(), "fill")
	}
	if Count() != maxEntries {
		t.Fatalf("expected count %d, got %d", maxEntries, Count())
	}
	if _, ok := Get(1); ok {
		t.Fatalf("expected oldest entries to be dropped")
	}
	if _, ok := Get(6); !ok {
		t.Fatalf("expected entry 6 to survive the cap")
	}
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	Record(cross(cur), "execute", 100, destAddr(), "pay | x")
	out := Render("")
	if !strings.Contains(out, "Receipts") {
		t.Fatalf("render missing title: %q", out)
	}
	if !strings.Contains(out, "pay \\| x") {
		t.Fatalf("render missing escaped reason: %q", out)
	}
	if strings.Contains(out, "pay | x") {
		t.Fatalf("render leaked unescaped reason: %q", out)
	}
}
