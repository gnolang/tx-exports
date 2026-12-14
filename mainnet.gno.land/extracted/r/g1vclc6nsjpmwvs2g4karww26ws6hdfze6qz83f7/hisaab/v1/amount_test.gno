package hisaab

import "testing"

func TestParseAmount(t *testing.T) {
	good := map[string]int64{
		"500":         50000,
		"1,200":       120000,
		"99.5":        9950,
		"99.50":       9950,
		"0.01":        1,
		"₹250":        25000,
		"Rs. 40":      4000,
		" 12 ":        1200,
		"10000000000": 1000000000000,
		"1,00,000.75": 10000075,
	}
	for in, want := range good {
		got, err := parseAmount(in)
		if err != nil || got != want {
			t.Errorf("parseAmount(%q) = %d, %v; want %d", in, got, err, want)
		}
	}
	bad := []string{"", "0", "0.00", "-5", "abc", "1.234", "1..2", ".5", "1e5", "10000000000.01", "99999999999999", "5 rupees"}
	for _, in := range bad {
		if _, err := parseAmount(in); err == nil {
			t.Errorf("parseAmount(%q) should fail", in)
		}
	}
}

func TestFormatAmount(t *testing.T) {
	cases := map[int64]string{
		0:             "₹0",
		5:             "₹0.05",
		9950:          "₹99.50",
		120000:        "₹1,200",
		10000075:      "₹1,00,000.75",
		123456789:     "₹12,34,567.89",
		-50000:        "-₹500",
		1000000000000: "₹10,00,00,00,000",
	}
	for in, want := range cases {
		if got := formatAmount(in); got != want {
			t.Errorf("formatAmount(%d) = %q, want %q", in, got, want)
		}
	}
}
