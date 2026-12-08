package leash

import "testing"

func TestFmtGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{999999, "0.999999 GNOT"},
		{1000000, "1 GNOT"},
		{4500000, "4.5 GNOT"},
		{123456789, "123.456789 GNOT"},
		{-5000000, "-5 GNOT"},
		{-1, "-0.000001 GNOT"},
		{-9223372036854775808, "-9223372036854.775808 GNOT"}, // MinInt64 must not overflow
	}
	for _, c := range cases {
		if got := fmtGNOT(c.in); got != c.want {
			t.Errorf("fmtGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestBar(t *testing.T) {
	cases := []struct {
		name       string
		used, cap  int64
		cells      int
		want       string
	}{
		{"zero", 0, 15, 20, "[░░░░░░░░░░░░░░░░░░░░]"},
		{"half", 5, 10, 20, "[██████████░░░░░░░░░░]"},
		{"six_of_fifteen", 6, 15, 20, "[████████░░░░░░░░░░░░]"},
		{"full", 15, 15, 20, "[████████████████████]"},
		{"over_clamps", 99, 15, 20, "[████████████████████]"},
		{"cap_zero", 5, 0, 20, "[░░░░░░░░░░░░░░░░░░░░]"},
		{"negative_used", -5, 15, 20, "[░░░░░░░░░░░░░░░░░░░░]"},
		{"huge_no_overflow", 999_999_999_999_999, 1_000_000_000_000_000, 20, "[███████████████████░]"},
	}
	for _, c := range cases {
		if got := bar(c.used, c.cap, c.cells); got != c.want {
			t.Errorf("%s: bar(%d, %d, %d) = %q, want %q", c.name, c.used, c.cap, c.cells, got, c.want)
		}
	}
}

func TestParsePath(t *testing.T) {
	cases := []struct {
		in    string
		route string
		mid   uint64
		ok    bool
	}{
		{"", "home", 0, true},
		{"m/1", "mandate", 1, true},
		{"m/42/log", "log", 42, true},
		{"m/18446744073709551615", "mandate", 18446744073709551615, true},
		{"m/abc", "", 0, false},
		{"m/", "", 0, false},
		{"m/1/x", "", 0, false},
		{"m", "", 0, false},
		{"x/1", "", 0, false},
		{"m/-1", "", 0, false},
		{"m/1/log/extra", "", 0, false},
		{"m/18446744073709551616", "", 0, false}, // uint64 overflow
	}
	for _, c := range cases {
		route, mid, ok := parsePath(c.in)
		if route != c.route || mid != c.mid || ok != c.ok {
			t.Errorf("parsePath(%q) = (%q, %d, %v), want (%q, %d, %v)", c.in, route, mid, ok, c.route, c.mid, c.ok)
		}
	}
}
