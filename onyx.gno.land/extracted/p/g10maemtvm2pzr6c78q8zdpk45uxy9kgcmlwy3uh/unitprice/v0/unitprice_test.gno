package unitprice

import "testing"

func TestJudge(t *testing.T) {
	cases := []struct {
		name    string
		a, b    Pack
		kind    string
		extra   int64
		wantErr error
	}{
		// NOICE eggs on Instamart: 30 dearer per egg than 12, even at MRP.
		{"structural", Pack{12, Piece, 18000, 18000}, Pack{30, Piece, 46500, 46500}, Structural, 333, nil},
		{"order does not matter", Pack{30, Piece, 46500, 46500}, Pack{12, Piece, 18000, 18000}, Structural, 333, nil},
		// Relish boneless breast on Zepto: a trap on the printed MRP, but
		// discounts make the big pack cheaper at what you actually pay.
		{"MRP trap, fair at the till", Pack{500, Gram, 22400, 26900}, Pack{900, Gram, 39400, 53800}, Fair, 0, nil},
		// Relish curry cut combo: fair at MRP, a trap at the selling price.
		{"promo", Pack{1000, Gram, 26000, 37000}, Pack{1500, Gram, 42600, 55500}, Promo, 923, nil},
		{"unknown MRP", Pack{12, Piece, 18000, 0}, Pack{30, Piece, 46500, 0}, Trap, 333, nil},
		{"fair: big is cheaper", Pack{10, Piece, 10800, 10800}, Pack{30, Piece, 31000, 31000}, Fair, 0, nil},
		{"fair: exactly equal per unit", Pack{500, Gram, 10000, 0}, Pack{1000, Gram, 20000, 0}, Fair, 0, nil},
		{"mixed units", Pack{500, Gram, 100, 0}, Pack{1, Piece, 100, 0}, "", 0, ErrUnit},
		{"unknown unit", Pack{500, "oz", 100, 0}, Pack{900, "oz", 100, 0}, "", 0, ErrUnit},
		{"same size", Pack{500, Gram, 100, 0}, Pack{500, Gram, 200, 0}, "", 0, ErrSize},
		{"zero size", Pack{0, Gram, 100, 0}, Pack{500, Gram, 200, 0}, "", 0, ErrSize},
		{"zero price", Pack{500, Gram, 0, 0}, Pack{900, Gram, 200, 0}, "", 0, ErrPrice},
		{"too large", Pack{500, Gram, MaxPrice + 1, 0}, Pack{900, Gram, 200, 0}, "", 0, ErrLimit},
	}
	for _, c := range cases {
		v, err := Judge(c.a, c.b)
		if err != c.wantErr {
			t.Fatalf("%s: err = %v, want %v", c.name, err, c.wantErr)
		}
		if err != nil {
			continue
		}
		if v.Kind != c.kind {
			t.Fatalf("%s: kind = %s, want %s", c.name, v.Kind, c.kind)
		}
		if c.extra != 0 && v.ExtraBps != c.extra {
			t.Fatalf("%s: extra = %d bps, want %d", c.name, v.ExtraBps, c.extra)
		}
		if v.Small.Size >= v.Big.Size {
			t.Fatalf("%s: small/big not ordered", c.name)
		}
		if v.IsTrap() != (c.kind != Fair) {
			t.Fatalf("%s: IsTrap mismatch", c.name)
		}
	}
}

func TestExtremesDoNotOverflow(t *testing.T) {
	v, err := Judge(Pack{1, Gram, 1, 0}, Pack{MaxSize, Gram, MaxPrice, 0})
	if err != nil || v.Kind != Trap || v.ExtraBps <= 0 {
		t.Fatalf("got %+v, %v", v, err)
	}
}

func TestParseMoney(t *testing.T) {
	ok := map[string]int64{"45": 4500, "45.5": 4550, "45.50": 4550, " 1,299.00 ": 129900, "0.99": 99, "269.": 26900}
	for in, want := range ok {
		if got, err := ParseMoney(in); err != nil || got != want {
			t.Fatalf("ParseMoney(%q) = %d, %v; want %d", in, got, err, want)
		}
	}
	for _, in := range []string{"", "-5", "4.555", "abc", ".50", "1e5", "99999999999"} {
		if _, err := ParseMoney(in); err == nil {
			t.Fatalf("ParseMoney(%q) should fail", in)
		}
	}
}

func TestFormatting(t *testing.T) {
	checks := map[string]string{
		FormatMoney(26900, "Rs "): "Rs 269",
		FormatMoney(4550, "Rs "):  "Rs 45.50",
		FormatMoney(5, "$"):       "$0.05",
		PerUnitText(Pack{500, Gram, 26900, 0}, "Rs "):  "Rs 538/kg",
		PerUnitText(Pack{900, Gram, 53800, 0}, "Rs "):  "Rs 597.78/kg",
		PerUnitText(Pack{12, Piece, 18000, 0}, "Rs "):  "Rs 15/pc",
		PerUnitText(Pack{750, Millilitre, 300, 0}, "€"): "€4/L",
		PercentText(1117): "11.17%",
		PercentText(5):    "0.05%",
	}
	for got, want := range checks {
		if got != want {
			t.Fatalf("got %q, want %q", got, want)
		}
	}
}
