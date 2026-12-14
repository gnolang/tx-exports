package kimchi

import "testing"

func TestFormatFixed(t *testing.T) {
	cases := []struct {
		v, scale int64
		dec      int
		want     string
	}{
		{14_123_456, FXScale, 2, "1,412.35"},
		{14_123_449, FXScale, 2, "1,412.34"},
		{15_012_300_000, KRWScale, 0, "150,123,000"},
		{35_308, KRWScale, 2, "353.08"},
		{99_999_999, USDScale, 2, "100.00"}, // rounding carries into the whole part
		{-12_345, 10_000, 2, "-1.23"},
		{-49, 10_000, 2, "0.00"}, // rounds to zero, no minus sign
		{0, KRWScale, 0, "0"},
		{123, 1, 0, "123"},
		{-9223372036854775807 - 1, 1, 0, "-9,223,372,036,854,775,808"},
	}
	for _, c := range cases {
		got := FormatFixed(c.v, c.scale, c.dec)
		if got != c.want {
			t.Errorf("FormatFixed(%d,%d,%d) = %q want %q", c.v, c.scale, c.dec, got, c.want)
		}
	}
}

func TestFormatPPM(t *testing.T) {
	cases := []struct {
		ppm  int64
		want string
	}{
		{12_345, "+1.23%"},
		{-5_000, "-0.50%"},
		{0, "0.00%"},
		{49, "0.00%"},
		{50, "+0.01%"},
		{2 * PPM, "+200.00%"},
	}
	for _, c := range cases {
		if got := FormatPPM(c.ppm); got != c.want {
			t.Errorf("FormatPPM(%d) = %q want %q", c.ppm, got, c.want)
		}
	}
}

func TestSparkline(t *testing.T) {
	if got := Sparkline([]int64{0, 7, 14}); got != "▁▄█" {
		t.Errorf("got %q", got)
	}
	if got := Sparkline([]int64{5, 5}); got != "▄▄" {
		t.Errorf("flat series got %q", got)
	}
	if got := Sparkline(nil); got != "" {
		t.Errorf("empty got %q", got)
	}
	if got := Sparkline([]int64{-20_000, 20_000}); got != "▁█" {
		t.Errorf("signed got %q", got)
	}
}
