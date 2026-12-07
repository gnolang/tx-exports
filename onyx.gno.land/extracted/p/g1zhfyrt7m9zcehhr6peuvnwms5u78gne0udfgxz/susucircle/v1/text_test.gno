package susucircle

import (
	"testing"
	"time"
)

func TestCleanName(t *testing.T) {
	tests := []struct {
		in, want string
		err      error
	}{
		{"Tesano Market Women", "Tesano Market Women", nil},
		{"  Office   susu  ", "Office susu", nil},
		{"Akwaaba 🇬🇭", "Akwaaba 🇬🇭", nil},
		{"", "", ErrEmptyName},
		{"   ", "", ErrEmptyName},
		{"a\x00b", "", ErrInvalidName},
		{"line\nbreak", "", ErrInvalidName},
		{"bad\xffutf8", "", ErrInvalidName},
		{"0123456789012345678901234567890123456789", "0123456789012345678901234567890123456789", nil},
		{"01234567890123456789012345678901234567890", "", ErrLongName},
	}
	for _, tc := range tests {
		got, err := CleanName(tc.in)
		if got != tc.want || err != tc.err {
			t.Errorf("CleanName(%q) = (%q, %v), want (%q, %v)", tc.in, got, err, tc.want, tc.err)
		}
	}
}

func TestEscapeMarkdown(t *testing.T) {
	tests := []struct{ in, want string }{
		{"plain words", "plain words"},
		{"[click](https://evil.example)", `\[click\]\(https\://evil\.example\)`},
		{"<script>", `\<script\>`},
		{"**bold** _it_", `\*\*bold\*\* \_it\_`},
		{"# heading", `\# heading`},
		{"a|b", `a\|b`},
		{"![img](x)", `\!\[img\]\(x\)`},
		{"two\nlines", "two lines"},
	}
	for _, tc := range tests {
		if got := EscapeMarkdown(tc.in); got != tc.want {
			t.Errorf("EscapeMarkdown(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestFormatUgnot(t *testing.T) {
	tests := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{2_500, "0.0025 GNOT"},
		{1_000_000, "1 GNOT"},
		{1_500_000, "1.5 GNOT"},
		{12_000_000_000, "12000 GNOT"},
		{-250_000, "-0.25 GNOT"},
	}
	for _, tc := range tests {
		if got := FormatUgnot(tc.in); got != tc.want {
			t.Errorf("FormatUgnot(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestProgressBar(t *testing.T) {
	tests := []struct {
		filled, total int
		want          string
	}{
		{0, 3, "▱▱▱"},
		{2, 4, "▰▰▱▱"},
		{5, 5, "▰▰▰▰▰"},
		{9, 3, "▰▰▰"},
		{-1, 2, "▱▱"},
		{1, 0, ""},
	}
	for _, tc := range tests {
		if got := ProgressBar(tc.filled, tc.total); got != tc.want {
			t.Errorf("ProgressBar(%d, %d) = %q, want %q", tc.filled, tc.total, got, tc.want)
		}
	}
}

func TestFormatDuration(t *testing.T) {
	tests := []struct {
		in   time.Duration
		want string
	}{
		{0, "0s"},
		{40 * time.Second, "40s"},
		{9*time.Minute + 59*time.Second, "9m"},
		{2*time.Hour + 15*time.Minute, "2h 15m"},
		{3*24*time.Hour + 4*time.Hour + 30*time.Minute, "3d 4h"},
		{-90 * time.Second, "1m"},
	}
	for _, tc := range tests {
		if got := FormatDuration(tc.in); got != tc.want {
			t.Errorf("FormatDuration(%s) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
