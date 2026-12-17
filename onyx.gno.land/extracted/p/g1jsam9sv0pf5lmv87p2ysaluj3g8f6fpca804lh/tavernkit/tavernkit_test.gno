package tavernkit

import "testing"

func TestIdKey(t *testing.T) {
	k := IdKey(7)
	if len(k) != 20 {
		t.Fatalf("expected 20-char key, got %d (%q)", len(k), k)
	}
	if k[len(k)-1] != '7' {
		t.Fatalf("unexpected key %q", k)
	}
}

func TestFormatUgnot(t *testing.T) {
	got := FormatUgnot(1_500_000)
	if got != "1.500000 GNOT" {
		t.Fatalf("got %q", got)
	}
}

func TestValidStatus(t *testing.T) {
	if !ValidStatus(StatusOpen) {
		t.Fatal("open should be valid")
	}
	if ValidStatus("bogus") {
		t.Fatal("bogus should be invalid")
	}
}
