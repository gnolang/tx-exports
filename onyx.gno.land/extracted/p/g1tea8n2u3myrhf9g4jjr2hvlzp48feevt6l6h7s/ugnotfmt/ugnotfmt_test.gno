package ugnotfmt

import "testing"

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		ugnot int64
		want  string
	}{
		{0, "0 GNOT"},
		{1, "0.000001 GNOT"},
		{1000000, "1 GNOT"},
		{-2500000, "-2.5 GNOT"},
		{1500000, "1.5 GNOT"},
		{12_000_000, "12 GNOT"},
		{1234567, "1.234567 GNOT"},
		{-1, "-0.000001 GNOT"},
		{500000, "0.5 GNOT"},
		{100, "0.0001 GNOT"},
	}
	for _, c := range cases {
		if got := FormatGNOT(c.ugnot); got != c.want {
			t.Errorf("FormatGNOT(%d) = %q, want %q", c.ugnot, got, c.want)
		}
	}
}
