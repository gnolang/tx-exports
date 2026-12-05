package tavernfmt

import (
	"strings"
	"testing"
)

func TestValidateNote(t *testing.T) {
	if err := ValidateNote("gm tavern"); err != nil {
		t.Fatalf("valid note rejected: %v", err)
	}
	if err := ValidateNote("   "); err != ErrEmptyNote {
		t.Fatalf("blank note: got %v, want ErrEmptyNote", err)
	}
	if err := ValidateNote(""); err != ErrEmptyNote {
		t.Fatalf("empty note: got %v, want ErrEmptyNote", err)
	}
	exact := strings.Repeat("a", MaxNoteRunes)
	if err := ValidateNote(exact); err != nil {
		t.Fatalf("280-char note rejected: %v", err)
	}
	tooLong := strings.Repeat("a", MaxNoteRunes+1)
	if err := ValidateNote(tooLong); err != ErrNoteTooLong {
		t.Fatalf("281-char note: got %v, want ErrNoteTooLong", err)
	}
	// Multibyte characters count as one rune each.
	multi := strings.Repeat("🍺", MaxNoteRunes)
	if err := ValidateNote(multi); err != nil {
		t.Fatalf("280-rune multibyte note rejected: %v", err)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{-5, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{100000, "0.1 GNOT"},
		{1000000, "1 GNOT"},
		{1500000, "1.5 GNOT"},
		{1234567, "1.234567 GNOT"},
		{2000000, "2 GNOT"},
		{1000010, "1.00001 GNOT"},
	}
	for _, c := range cases {
		if got := FormatGNOT(c.in); got != c.want {
			t.Fatalf("FormatGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestShorten(t *testing.T) {
	if got := Shorten("hello", 10); got != "hello" {
		t.Fatalf("short string changed: %q", got)
	}
	if got := Shorten("hello world", 5); got != "hello…" {
		t.Fatalf("Shorten = %q, want %q", got, "hello…")
	}
	if got := Shorten("🍺🍺🍺🍺", 2); got != "🍺🍺…" {
		t.Fatalf("Shorten multibyte = %q, want %q", got, "🍺🍺…")
	}
	if got := Shorten("abc", 0); got != "" {
		t.Fatalf("Shorten max=0 = %q, want empty", got)
	}
}

func TestShortAddress(t *testing.T) {
	addr := "g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0"
	if got := ShortAddress(addr); got != "g1dmt3sa5…03xc0" {
		t.Fatalf("ShortAddress = %q", got)
	}
	if got := ShortAddress("g1short"); got != "g1short" {
		t.Fatalf("short address changed: %q", got)
	}
}
