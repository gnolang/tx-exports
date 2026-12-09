package doorcode

import (
	"testing"
	"time"
)

var (
	seed  = []byte("0123456789abcdef")
	opens = time.Date(2026, 12, 16, 18, 0, 0, 0, time.UTC)
)

func at(slot int, sec int64) time.Time {
	return opens.Add(time.Duration(int64(slot)*60+sec) * time.Second)
}

func newDoor(t *testing.T) *Door {
	d, err := New(Anchor(seed, 120), opens, 60, 120)
	if err != nil {
		t.Fatal(err)
	}
	return d
}

func TestKnownVector(t *testing.T) {
	// Same chain as web/door.html, checked with
	// python3 -c 'import hashlib;b=b"0123456789abcdef"
	// for _ in range(3): b=hashlib.sha256(b).digest()[:16]
	// print(b.hex())'
	if got := Anchor(seed, 3); got != "06088a2dc806997e174ac69775c08c22" {
		t.Errorf("anchor(3) = %s", got)
	}
	if CodeAt(seed, 3, 2) != "30313233343536373839616263646566" {
		t.Errorf("last slot must show the seed itself")
	}
}

func TestCodesInOrder(t *testing.T) {
	d := newDoor(t)
	for _, s := range []int{0, 1, 2, 5, 40, 119} {
		slot, err := d.Check(CodeAt(seed, 120, s), at(s, 30))
		if err != nil || slot != s {
			t.Fatalf("slot %d: got %d, %v", s, slot, err)
		}
	}
}

func TestSameSlotManyGuests(t *testing.T) {
	d := newDoor(t)
	code := CodeAt(seed, 120, 7)
	for i := 0; i < 5; i++ {
		if _, err := d.Check(code, at(7, int64(i*10))); err != nil {
			t.Fatalf("guest %d: %v", i, err)
		}
	}
}

func TestGraceSlot(t *testing.T) {
	d := newDoor(t)
	// a code from slot 3 still works early in slot 4 (block time lags)
	if _, err := d.Check(CodeAt(seed, 120, 3), at(4, 5)); err != nil {
		t.Fatalf("grace before checkpoint moved: %v", err)
	}
	// someone checks in with slot 4's code...
	if _, err := d.Check(CodeAt(seed, 120, 4), at(4, 6)); err != nil {
		t.Fatal(err)
	}
	// ...and slot 3's code is still accepted during slot 4
	if slot, err := d.Check(CodeAt(seed, 120, 3), at(4, 20)); err != nil || slot != 3 {
		t.Fatalf("grace after checkpoint moved: %d %v", slot, err)
	}
}

func TestExpiredAndFutureCodes(t *testing.T) {
	d := newDoor(t)
	if _, err := d.Check(CodeAt(seed, 120, 2), at(4, 0)); err != ErrBadCode {
		t.Errorf("a code two slots old must fail, got %v", err)
	}
	if _, err := d.Check(CodeAt(seed, 120, 6), at(4, 0)); err != ErrBadCode {
		t.Errorf("a code two slots ahead must fail, got %v", err)
	}
	if slot, err := d.Check(CodeAt(seed, 120, 5), at(4, 50)); err != nil || slot != 5 {
		t.Errorf("a screen one slot ahead must work, got %d %v", slot, err)
	}
	if _, err := d.Check("not hex", at(4, 0)); err != ErrBadCode {
		t.Errorf("garbage must fail, got %v", err)
	}
	if _, err := d.Check(CodeAt(seed, 120, 0), opens.Add(-time.Second)); err != ErrNotOpen {
		t.Errorf("before opening: %v", err)
	}
	if _, err := d.Check(CodeAt(seed, 120, 119), at(120, 0)); err != ErrClosed {
		t.Errorf("after closing: %v", err)
	}
	// a wrong seed never works
	if _, err := d.Check(CodeAt([]byte("fedcba9876543210"), 120, 4), at(4, 0)); err != ErrBadCode {
		t.Errorf("wrong seed accepted")
	}
}

func TestBadParameters(t *testing.T) {
	a := Anchor(seed, 10)
	if _, err := New("abcd", opens, 60, 10); err != ErrBadAnchor {
		t.Error("short anchor accepted")
	}
	if _, err := New(a, opens, 5, 10); err != ErrBadSlot {
		t.Error("5-second slot accepted")
	}
	if _, err := New(a, opens, 3601, 10); err != ErrBadSlot {
		t.Error("slot over an hour accepted")
	}
	if _, err := New(a, opens, 60, 0); err != ErrBadSlots {
		t.Error("zero slots accepted")
	}
	if _, err := New(a, opens, 3600, 121*24); err != ErrBadSlots {
		t.Error("121-day door accepted")
	}
	if _, err := New(a, opens, 15, 40001); err != ErrBadSlots {
		t.Error("too many slots accepted")
	}
	// a standing demo door: 90 days at 5-minute slots
	if _, err := New(Anchor(seed, 25920), opens, 300, 25920); err != nil {
		t.Errorf("90-day door refused: %v", err)
	}
}

func TestLongIdleDoor(t *testing.T) {
	// the first check-in two days into a 5-minute door hashes 577 times
	d, err := New(Anchor(seed, 2000), opens, 300, 2000)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := d.Check(CodeAt(seed, 2000, 576), opens.Add(48*time.Hour)); err != nil {
		t.Fatal(err)
	}
}

func TestWindow(t *testing.T) {
	d := newDoor(t)
	if d.SlotAt(at(0, 0)) != 0 || d.SlotAt(at(3, 59)) != 3 || d.SlotAt(at(120, 0)) != -1 {
		t.Error("slot arithmetic")
	}
	if !d.Closes().Equal(opens.Add(2 * time.Hour)) {
		t.Error("closes")
	}
	d.Check(CodeAt(seed, 120, 3), at(3, 0))
	if d.AnchorHex() != Anchor(seed, 120) {
		t.Error("the anchor must not move with the checkpoint")
	}
}
