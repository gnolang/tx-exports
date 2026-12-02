package tavernkit

import "testing"

func TestValidatePostValid(t *testing.T) {
	if err := ValidatePost("Hello, tavern!"); err != nil {
		t.Errorf("expected nil error, got %v", err)
	}
}

func TestValidatePostEmpty(t *testing.T) {
	if err := ValidatePost(""); err == nil {
		t.Error("expected error for empty post, got nil")
	}
}

func TestValidatePostMaxLen(t *testing.T) {
	s := ""
	for i := 0; i < 280; i++ {
		s += "a"
	}
	if err := ValidatePost(s); err != nil {
		t.Errorf("expected nil for 280-rune post, got %v", err)
	}
	s += "a"
	if err := ValidatePost(s); err == nil {
		t.Error("expected error for 281-rune post, got nil")
	}
}

func TestValidatePostControlChars(t *testing.T) {
	if err := ValidatePost("bad\x01text"); err == nil {
		t.Error("expected error for control character, got nil")
	}
	if err := ValidatePost("line1\nline2"); err == nil {
		t.Error("expected error for newline, got nil")
	}
}

func TestValidatePostUnicodeCountsRunes(t *testing.T) {
	s := ""
	for i := 0; i < 280; i++ {
		s += "🍺"
	}
	if err := ValidatePost(s); err != nil {
		t.Errorf("expected nil for 280 emoji (runes), got %v", err)
	}
	s += "🍺"
	if err := ValidatePost(s); err == nil {
		t.Error("expected error for 281 emoji (runes), got nil")
	}
}

func TestTruncate(t *testing.T) {
	if got := Truncate("abcdef", 10); got != "abcdef" {
		t.Errorf("Truncate short: got %q, want %q", got, "abcdef")
	}
	if got := Truncate("abcdefghij", 6); got != "abc..." {
		t.Errorf("Truncate long: got %q, want %q", got, "abc...")
	}
	if got := Truncate("abcdefghij", 3); got != "abc" {
		t.Errorf("Truncate max<=3: got %q, want %q", got, "abc")
	}
	if got := Truncate("abc", 0); got != "" {
		t.Errorf("Truncate max 0: got %q, want empty", got)
	}
}

func TestMinTip(t *testing.T) {
	if got := MinTip(); got != 1000000 {
		t.Errorf("MinTip: got %d, want 1000000", got)
	}
}

func TestEscapeMD(t *testing.T) {
	if got := EscapeMD("[link](https://example.com)"); got != "\\[link\\]\\(https://example.com\\)" {
		t.Errorf("EscapeMD link: got %q", got)
	}
	if got := EscapeMD("plain text *bold*"); got != "plain text \\*bold\\*" {
		t.Errorf("EscapeMD bold: got %q", got)
	}
	if got := EscapeMD("normal text"); got != "normal text" {
		t.Errorf("EscapeMD plain: got %q, want unchanged", got)
	}
}
