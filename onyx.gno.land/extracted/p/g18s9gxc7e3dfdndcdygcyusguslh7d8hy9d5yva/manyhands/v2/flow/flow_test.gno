package flow

import "testing"

func TestCanTransition(t *testing.T) {
	cases := []struct {
		from, to string
		ok       bool
	}{
		{StatusAwaitingVerification, StatusApproved, true},
		{StatusAwaitingVerification, StatusRejected, true},
		{StatusApproved, StatusCompleted, true},
		{StatusAwaitingVerification, StatusCompleted, false},
		{StatusRejected, StatusApproved, false},
		{StatusRejected, StatusCompleted, false},
		{StatusCompleted, StatusCompleted, false},
		{StatusApproved, StatusRejected, false},
		{"", StatusApproved, false},
	}
	for _, c := range cases {
		if got := CanTransition(c.from, c.to); got != c.ok {
			t.Errorf("CanTransition(%q, %q) = %v, want %v", c.from, c.to, got, c.ok)
		}
	}
}

func TestValidateTitle(t *testing.T) {
	if msg := ValidateTitle("Ship the release"); msg != "" {
		t.Errorf("valid title rejected: %s", msg)
	}
	for _, bad := range []string{"", "  ", "ab", "line\nbreak", string(make([]byte, MaxTitleLen+1))} {
		if ValidateTitle(bad) == "" {
			t.Errorf("invalid title %q accepted", bad)
		}
	}
}

func TestValidateText(t *testing.T) {
	if ValidateText("note", "", MaxNoteLen) != "" {
		t.Error("empty optional text should be valid")
	}
	if ValidateText("note", "tab\there", MaxNoteLen) == "" {
		t.Error("control character accepted")
	}
}

func TestFormatID(t *testing.T) {
	if got := FormatID(7); got != "MS-0007" {
		t.Errorf("FormatID(7) = %s", got)
	}
	if got := FormatID(12345); got != "MS-12345" {
		t.Errorf("FormatID(12345) = %s", got)
	}
}

func TestJSONString(t *testing.T) {
	if got := JSONString(`a"b\c`); got != `"a\"b\\c"` {
		t.Errorf("got %s", got)
	}
	if got := JSONString("é"); got != `"é"` {
		t.Errorf("got %s", got)
	}
}
