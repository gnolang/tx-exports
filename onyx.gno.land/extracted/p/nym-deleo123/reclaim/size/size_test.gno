package size

import "testing"

func TestFormatGNOT(t *testing.T) {
	cases := map[int64]string{
		0:          "0 GNOT",
		1_000_000:  "1 GNOT",
		320_000:    "0.32 GNOT",
		4_200_001:  "4.200001 GNOT",
		-1_500_000: "-1.5 GNOT",
	}
	for in, want := range cases {
		if got := FormatGNOT(in); got != want {
			t.Errorf("FormatGNOT(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestDeposit(t *testing.T) {
	if Deposit(10_000, DefaultPriceUgnotPerByte) != 1_000_000 {
		t.Fatal("10 KB at default price must be 1 GNOT")
	}
	if Deposit(-5, 100) != 0 {
		t.Fatal("negative bytes deposit nothing")
	}
}

func TestOfMonotonic(t *testing.T) {
	if Of("hello world") <= Of("hi") {
		t.Fatal("longer strings must estimate larger")
	}
	if AvlEntry("k", 100) <= 100 {
		t.Fatal("avl entry must include overhead")
	}
}

func TestFormatBytes(t *testing.T) {
	if FormatBytes(999) != "999 B" || FormatBytes(1234) != "1.2 KB" || FormatBytes(2_500_000) != "2.5 MB" {
		t.Fatal("FormatBytes broken")
	}
}
