package almanactypes

import (
	"strings"
	"testing"
)

func TestPad19(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0000000000000000000"},
		{1, "0000000000000000001"},
		{42, "0000000000000000042"},
		{1796576400, "0179657640000000000"}, // 10 digits -> 9 leading zeros... see below
	}
	// 1796576400 has 10 digits, so padding to 19 needs 9 leading zeros.
	cases[3].want = "0000000001796576400"
	for _, c := range cases {
		got := Pad19(c.in)
		if got != c.want {
			t.Errorf("Pad19(%d) = %q, want %q", c.in, got, c.want)
		}
		if len(got) != 19 {
			t.Errorf("Pad19(%d) length = %d, want 19", c.in, len(got))
		}
	}
	// Lexical order must match numeric order.
	a, b := Pad19(999), Pad19(1000)
	if !(a < b) {
		t.Errorf("lexical order broken: %q !< %q", a, b)
	}
}

func TestPad19NegativePanics(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("Pad19(-1) did not panic")
		}
	}()
	Pad19(-1)
}

func TestKeyBuilders(t *testing.T) {
	if got := KeySeries("kaub-w-hourly"); got != "M/kaub-w-hourly" {
		t.Errorf("KeySeries = %q", got)
	}
	if got := KeyReading(7); got != "J/0000000000000000007" {
		t.Errorf("KeyReading = %q", got)
	}
	if got := KeyOriginal("s", 1796576400); got != "O/s/0000000001796576400" {
		t.Errorf("KeyOriginal = %q", got)
	}
	if got := KeyCorrection("s", 1796576400, 9); got != "C/s/0000000001796576400/0000000000000000009" {
		t.Errorf("KeyCorrection = %q", got)
	}
	if got := KeyOrdinal("s", 3); got != "S/s/0000000000000000003" {
		t.Errorf("KeyOrdinal = %q", got)
	}
	if got := KeyCorrectionPrefix("s", 5); got != "C/s/0000000000000000005/" {
		t.Errorf("KeyCorrectionPrefix = %q", got)
	}
}

func TestRanges(t *testing.T) {
	start, end := OrdinalRange("kaub")
	if start != "S/kaub/" || end != "S/kaub/\xff" {
		t.Errorf("OrdinalRange = (%q, %q)", start, end)
	}
	// Every S key of the series must fall inside [start, end]; other
	// series and other namespaces must not.
	in := []string{"S/kaub/0000000000000000001", "S/kaub/9999999999999999999"}
	out := []string{"S/kaub2/0000000000000000001", "S/kaub-", "J/0000000000000000001", "O/kaub/0000000000000000001", "S/ka"}
	for _, k := range in {
		if !(start <= k && k <= end) {
			t.Errorf("key %q outside ordinal range (%q, %q)", k, start, end)
		}
	}
	for _, k := range out {
		if start <= k && k <= end {
			t.Errorf("key %q wrongly inside ordinal range (%q, %q)", k, start, end)
		}
	}

	cs, ce := CorrectionScanRange("s", 5)
	if cs != "C/s/0000000000000000005/" || ce != "C/s/0000000000000000005/\xff" {
		t.Errorf("CorrectionScanRange = (%q, %q)", cs, ce)
	}

	// Cursor range: start is the padded cursor key, end the prefix bound.
	xs, xe := CorrectionCursorRange("s", 5, 42)
	if xs != "C/s/0000000000000000005/0000000000000000042" || xe != "C/s/0000000000000000005/\xff" {
		t.Errorf("CorrectionCursorRange = (%q, %q)", xs, xe)
	}
	// A correction key above the cursor is inside; the cursor itself is
	// inside (the realm skips it); a lower key sorts strictly below the
	// start bound.
	above := "C/s/0000000000000000005/0000000000000000043"
	cursor := "C/s/0000000000000000005/0000000000000000042"
	lower := "C/s/0000000000000000005/0000000000000000041"
	if !(xs <= above && above <= xe) {
		t.Errorf("above-cursor key outside range")
	}
	if !(xs <= cursor && cursor <= xe) {
		t.Errorf("cursor key outside range")
	}
	if lower >= xs {
		t.Errorf("lower key %q not below start %q", lower, xs)
	}
}

func TestSeriesDirEnd(t *testing.T) {
	// "M0" must sort above every "M/<slug>" and below no other namespace
	// key that matters here (J/O/S/C are all below "M").
	keys := []string{"M/aaa", "M/kaub-w-hourly", "M/zzz-9"}
	for _, k := range keys {
		if !(PrefixSeries <= k && k < SeriesDirEnd) {
			t.Errorf("key %q not within [%q, %q)", k, PrefixSeries, SeriesDirEnd)
		}
	}
	// Foreign namespaces must fall outside [PrefixSeries, SeriesDirEnd):
	// C/ and J/ sort below the start bound, O/ and S/ at or above the end
	// bound, so the M directory scan can never pick them up.
	for _, k := range []string{"J/1", "O/x", "S/x", "C/x", "N/1"} {
		if k >= PrefixSeries && k < SeriesDirEnd {
			t.Errorf("foreign key %q wrongly inside [%q, %q)", k, PrefixSeries, SeriesDirEnd)
		}
	}
}

func TestParseID19(t *testing.T) {
	n, ok := ParseID19("0000000001796576400")
	if !ok || n != 1796576400 {
		t.Errorf("ParseID19 valid = (%d, %v)", n, ok)
	}
	bad := []string{"", "123", "000000000000000000a", "00000000000000000000", " 000000000000000001"}
	for _, s := range bad {
		if _, ok := ParseID19(s); ok {
			t.Errorf("ParseID19(%q) accepted", s)
		}
	}
}

func TestParsePositiveInt(t *testing.T) {
	n, ok := ParsePositiveInt("1796576400")
	if !ok || n != 1796576400 {
		t.Errorf("ParsePositiveInt valid = (%d, %v)", n, ok)
	}
	bad := []string{"", "0", "-5", "12a", "1.5", "00000000000000000000"}
	for _, s := range bad {
		if _, ok := ParsePositiveInt(s); ok {
			t.Errorf("ParsePositiveInt(%q) accepted", s)
		}
	}
}

func TestValidSlug(t *testing.T) {
	good := []string{"abc", "kaub-w-hourly", "epwa-temp", "a1-b2-c3", "abcdefghijklmnopqrstuvwxyz0123456789"} // 40 chars
	for _, s := range good {
		if !ValidSlug(s) {
			t.Errorf("ValidSlug(%q) = false", s)
		}
	}
	bad := []string{"", "ab", "a", "-abc", "abc-", "Abc", "a_b", "a.b", "a/b", "ab ", "a b", repeat("a", 41)} // last: 41 chars
	for _, s := range bad {
		if ValidSlug(s) {
			t.Errorf("ValidSlug(%q) = true", s)
		}
	}
	// exactly 40 chars is valid
	if !ValidSlug(repeat("a", 40)) {
		t.Error("40-char slug rejected")
	}
}

func TestValidSourceSHA(t *testing.T) {
	hex64 := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	if len(hex64) != 64 || !ValidSourceSHA(hex64) {
		t.Fatal("valid 64-hex rejected")
	}
	bad := []string{"", hex64[:63], hex64 + "0", "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF", "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeg"}
	for _, s := range bad {
		if ValidSourceSHA(s) {
			t.Errorf("ValidSourceSHA accepted %q", s)
		}
	}
}

func TestValidSourceURL(t *testing.T) {
	if !ValidSourceURL("https://www.pegelonline.wsv.de/gast/stammdaten?pegelnr=1796576400") {
		t.Error("valid https URL rejected")
	}
	if ValidSourceURL("http://example.com") {
		t.Error("http accepted")
	}
	if ValidSourceURL("https://") {
		t.Error("bare https accepted")
	}
	if ValidSourceURL("ftp://example.com/x") {
		t.Error("ftp accepted")
	}
	if ValidSourceURL("example.com") {
		t.Error("scheme-less URL accepted")
	}
	long := "https://" + repeat("a", 200)
	if ValidSourceURL(long) {
		t.Error("over-length URL accepted")
	}
}

func repeat(s string, n int) string {
	out := ""
	for i := 0; i < n; i++ {
		out += s
	}
	return out
}

func TestCheckSeriesSpec(t *testing.T) {
	if r := CheckSeriesSpec("kaub-w-hourly", "Kaub water level", "WSV PEGELONLINE",
		"https://www.pegelonline.wsv.de/gast/stammdaten?pegelnr=1796576400", "cm", 0, 0, 1500, 3600, 86400); r != "" {
		t.Errorf("valid spec rejected: %s", r)
	}
	cases := []struct {
		id, title, src, url, unit string
		dec, rmin, rmax, per, age int64
	}{
		{"ab", "t", "s", "https://x.example", "cm", 0, 0, 1, 0, 1},     // slug too short
		{"ok-id", "", "s", "https://x.example", "cm", 0, 0, 1, 0, 1},   // empty title
		{"ok-id", "t", "s", "http://x.example", "cm", 0, 0, 1, 0, 1},   // http URL
		{"ok-id", "t", "s", "https://x.example", "", 0, 0, 1, 0, 1},    // empty unit
		{"ok-id", "t", "s", "https://x.example", "cm", 7, 0, 1, 0, 1},  // decimal > 6
		{"ok-id", "t", "s", "https://x.example", "cm", -1, 0, 1, 0, 1}, // decimal < 0
		{"ok-id", "t", "s", "https://x.example", "cm", 0, 5, 1, 0, 1},  // inverted range
		{"ok-id", "t", "s", "https://x.example", "cm", 0, 0, 1, 0, 0},  // maxAge 0
		{"ok-id", "t", "s", "https://x.example", "cm", 0, 0, 1, -1, 1}, // period < 0
	}
	for _, c := range cases {
		if r := CheckSeriesSpec(c.id, c.title, c.src, c.url, c.unit, c.dec, c.rmin, c.rmax, c.per, c.age); r == "" {
			t.Errorf("CheckSeriesSpec(%q,...) accepted", c.id)
		}
	}
	// periodSec == 0 is allowed (native observation timestamps).
	if r := CheckSeriesSpec("epwa-temp", "Warsaw temp", "AWC METAR", "https://api.x.example", "°C", 1, -700, 600, 0, 86400); r != "" {
		t.Errorf("period 0 rejected: %s", r)
	}
}

func TestCheckReadingPayload(t *testing.T) {
	sha := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	if r := CheckReadingPayload(500, "wsv/kaub/W/1796576400", sha, 0, 1500); r != "" {
		t.Errorf("valid payload rejected: %s", r)
	}
	if r := CheckReadingPayload(-1, "ref", sha, 0, 1500); r == "" {
		t.Error("below-range value accepted")
	}
	if r := CheckReadingPayload(1501, "ref", sha, 0, 1500); r == "" {
		t.Error("above-range value accepted")
	}
	if r := CheckReadingPayload(500, "", sha, 0, 1500); r == "" {
		t.Error("empty source ref accepted")
	}
	if r := CheckReadingPayload(500, repeat("r", 129), sha, 0, 1500); r == "" {
		t.Error("over-length source ref accepted")
	}
	if r := CheckReadingPayload(500, "ref", sha[:63], 0, 1500); r == "" {
		t.Error("short SHA accepted")
	}
	if r := CheckReadingPayload(500, "ref", strings.ToUpper(sha), 0, 1500); r == "" {
		t.Error("uppercase SHA accepted")
	}
}

func TestCheckPeriod(t *testing.T) {
	if CheckPeriod(3600, 0) {
		t.Error("period 0 must never violate")
	}
	if CheckPeriod(1796576400, 3600) {
		t.Error("on-hour observation violated")
	}
	if !CheckPeriod(1796576401, 3600) {
		t.Error("off-hour observation not violated")
	}
}

func TestRevalidateReading(t *testing.T) {
	if ok, r := RevalidateReading(500, 123, 7, 0, 1500); !ok || r != "" {
		t.Errorf("valid scalars rejected: %s", r)
	}
	if ok, _ := RevalidateReading(500, 0, 7, 0, 1500); ok {
		t.Error("zero anchor accepted")
	}
	if ok, _ := RevalidateReading(500, 1, 0, 0, 1500); ok {
		t.Error("zero record ID accepted")
	}
	if ok, _ := RevalidateReading(5000, 1, 7, 0, 1500); ok {
		t.Error("out-of-range value accepted")
	}
}

func TestFormatScaled(t *testing.T) {
	cases := []struct {
		value, decimal int64
		want           string
	}{
		{1234, 0, "1234"},
		{0, 0, "0"},
		{-5, 0, "-5"},
		{1234, 1, "123.4"},
		{5, 1, "0.5"},
		{-5, 1, "-0.5"},
		{1234, 2, "12.34"},
		{-1234, 2, "-12.34"},
		{7, 3, "0.007"},
		{-7, 3, "-0.007"},
		{123456, 6, "0.123456"},
		{100, 1, "10.0"},
		{100, 2, "1.00"},
	}
	for _, c := range cases {
		got := FormatScaled(c.value, c.decimal)
		if got != c.want {
			t.Errorf("FormatScaled(%d, %d) = %q, want %q", c.value, c.decimal, got, c.want)
		}
	}
	// Defensive clamping: Render must never panic on malformed state.
	if got := FormatScaled(5, -1); got != "5" {
		t.Errorf("negative decimal not clamped: %q", got)
	}
	if got := FormatScaled(5, 9); got != "0.000005" {
		t.Errorf("over decimal not clamped: %q", got)
	}
}
