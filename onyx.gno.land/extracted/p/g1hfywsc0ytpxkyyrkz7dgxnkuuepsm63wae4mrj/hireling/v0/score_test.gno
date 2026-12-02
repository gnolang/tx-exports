package hireling

import (
	"math"
	"strings"
	"testing"
)

const gnot = int64(1_000_000)

func TestTrustScoreExamples(t *testing.T) {
	cases := []struct {
		name    string
		gnot    int64
		n       int
		strikes int
		want    int64
	}{
		{"owner only", 100, 0, 0, 100},
		{"owner + 1 voucher", 400, 1, 0, 220},
		{"owner + bob + carol", 400, 2, 0, 240},
		{"30 vouchers, N capped", 400, 30, 0, 300},
		{"N = DiversityCap", 400, DiversityCap, 0, 300},
		{"300 fake wallets", 400, 0, 0, 200},
		{"no stake", 0, 0, 0, 0},
		{"tavernboard threshold", 25, 0, 0, 50},
		{"one GNOT below threshold", 24, 0, 0, 48},
		{"non-square stake", 10, 0, 0, 31},
		{"non-square with diversity", 10, 1, 0, 34},
		{"testnet demo", 40, 2, 0, 75},
		{"one strike", 100, 0, 1, 75},
		{"two strikes", 100, 0, 2, 50},
		{"diversity and one strike", 400, 2, 1, 180},
		{"diversity and two strikes", 100, 5, 2, 75},
	}
	for _, c := range cases {
		if got := TrustScore(c.gnot*gnot, c.n, c.strikes); got != c.want {
			t.Errorf("%s: TrustScore = %d, want %d", c.name, got, c.want)
		}
	}
}

func TestTrustScoreWholeGnotTruncation(t *testing.T) {
	cases := []struct {
		stake int64
		n     int
		want  int64
	}{
		{24_999_999, 0, 48},
		{999_999, 0, 0},
		{1_000_000, 0, 10},
		{10_999_999, 1, 34},
	}
	for _, c := range cases {
		if got := TrustScore(c.stake, c.n, 0); got != c.want {
			t.Errorf("TrustScore(%d, %d, 0) = %d, want %d", c.stake, c.n, got, c.want)
		}
	}
}

func TestTrustScoreBanned(t *testing.T) {
	if got := TrustScore(400*gnot, 5, StrikeLimit); got != 0 {
		t.Errorf("at StrikeLimit = %d, want 0", got)
	}
	if got := TrustScore(400*gnot, 5, StrikeLimit+1); got != 0 {
		t.Errorf("above StrikeLimit = %d, want 0", got)
	}
	if got := TrustScore(400*gnot, 5, StrikeLimit-1); got != 150 {
		t.Errorf("below StrikeLimit = %d, want 150", got)
	}
}

func TestTrustScoreNegativePanics(t *testing.T) {
	for _, m := range []string{
		abortMsg(func() { TrustScore(gnot, -1, 0) }),
		abortMsg(func() { TrustScore(gnot, 0, -1) }),
	} {
		if !strings.HasPrefix(m, "hireling: ") || strings.Contains(m, "not implemented") {
			t.Errorf("panic = %q", m)
		}
	}
}

func TestTrustScoreLargeStake(t *testing.T) {
	// G = 9_223_372_036_854; G * 225 = 2_075_258_708_292_150.
	if got := TrustScore(math.MaxInt64, 5, 0); got != 45_555_007 {
		t.Errorf("TrustScore(MaxInt64) = %d, want 45555007", got)
	}
}

func TestTrustScoreMonotonic(t *testing.T) {
	for n := 0; n <= 6; n++ {
		for s := 0; s < StrikeLimit; s++ {
			prev := int64(0)
			for g := int64(0); g <= 2000; g += 7 {
				got := TrustScore(g*gnot, n, s)
				if got < prev {
					t.Fatalf("score fell at G=%d N=%d s=%d: %d < %d", g, n, s, got, prev)
				}
				prev = got
			}
		}
	}
}

func TestTrustScoreDiversityCap(t *testing.T) {
	if TrustScore(400*gnot, 6, 0) != TrustScore(400*gnot, 5, 0) {
		t.Fatal("N = 6 must equal N = 5")
	}
}

func TestTrustScoreStrikesLowerScore(t *testing.T) {
	s0 := TrustScore(100*gnot, 2, 0)
	s1 := TrustScore(100*gnot, 2, 1)
	s2 := TrustScore(100*gnot, 2, 2)
	if !(s0 > s1 && s1 > s2) {
		t.Fatalf("scores %d %d %d not strictly falling", s0, s1, s2)
	}
}

func TestRequiredSelfStake(t *testing.T) {
	for b := 0; b <= 2; b++ {
		if got, want := RequiredSelfStake(b), MinSelfStake*int64(1+b); got != want {
			t.Errorf("RequiredSelfStake(%d) = %d, want %d", b, got, want)
		}
	}
}
