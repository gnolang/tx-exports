package halls

import "testing"

// Vectors from the browser's own rules (web/src/games/judges.ts): bots play a
// round there, and the kingdom must reach the same count from the same moves.

func digits(s string) []byte {
	out := make([]byte, len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c <= '9' {
			out[i] = c - '0'
		} else {
			out[i] = c - 'a' + 10
		}
	}
	return out
}

func TestAspMatchesTheBrowser(t *testing.T) {
	cases := []struct {
		seed          uint32
		moves         string
		banked, grade int
	}{
		{7, "011h2s3n4z6f7p8ta2b9cidbejfcgjhlirjjkbkzm4n8ocp8qdrjsntnuauzw1wn", 34, 20},           // 0 bitten
		{99, "011m2s4i5n778a9wakbzcne3eqg5gsi5j6knlominiogpfqbrbs8t7uav8waws", 49, 57},            // 0 bitten
		{123456, "011p2t4m5q6v7w92a3bacbddecfwgwiejckfldmwntovprqvrrslt2tzufvhvwwp", 50, 60},      // 0 bitten
		{3735928559, "011b2u3q57657l8xabaxcbd6ekfnh1htj5jol0lvn7nlovpiqtr7shswtqudvlwfx8", 23, 0}, // 0 bitten
		{5, "01262u4z5n7k88a3", 25, 0},     // 3 bitten
		{31337, "01262u4h557a7y98", 17, 0}, // 3 bitten
	}
	for _, c := range cases {
		if got := judgeAsp(c.seed, digits(c.moves)); got != c.banked {
			t.Fatalf("seed %d: banked %d, the browser banked %d", c.seed, got, c.banked)
		}
		v := Judge(Asp, c.seed, digits(c.moves))
		if v.Won != (c.banked >= AspToWin) || v.Grade != c.grade || v.Score != c.banked {
			t.Fatalf("seed %d: verdict %+v", c.seed, v)
		}
	}
}

func TestAspWithNoMovesBanksNothing(t *testing.T) {
	if v := Judge(Asp, 42, nil); v.Won || v.Score != 0 {
		t.Fatalf("verdict %+v", v)
	}
}

func TestAspHeldFromTheStartIsBittenOut(t *testing.T) {
	// Held down from the first tick and never let go: the hand goes in once and
	// a bite throws it out for good (it must be let go before it counts again).
	s := NewAspSim(9)
	for !s.Over {
		s.Step(true)
	}
	if s.Banked != 0 || s.Bites > 1 {
		t.Fatalf("banked %d, bitten %d", s.Banked, s.Bites)
	}
}

func TestAspRefusesMovesOutOfOrder(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("moves out of order must be refused")
		}
	}()
	Judge(Asp, 1, digits("0a05"))
}

func TestForgeMatchesTheBrowser(t *testing.T) {
	cases := []struct {
		seed           uint32
		moves          string
		quality, swing int
	}{
		{7, "05m0860aq0da0fu0ie0ky0ni0q20sm0v60xq10a12uzzz04n06r08v0az0d30f70hb0jf0lj0nn0pr0rv0tz0w3zzz04a0680860950a40c20d10e00fy0hw0ju0kt0ls0nqzzz", 100, 0},
		{99, "05s08c0aw0dg0g00ik0l40no0q80ss0vc0xw10g130zzz04t06x0910b50d90fd0hh0jl0lp0nt0px0s10u50w9zzz04g06e07d08c0aa0c80d70e60g40i20j10k00ly0nwzzz", 100, 1},
		{4242, "05y08i0b20dm0g60iq0la0nu0qe0sy0vi0y210m136zzz04z0730970bb0df0fj0hn0jr0lv0nz0q30s70ub0wfzzz04m05l06k08i0ag0ce0dd0ec0ga0h90i80k60m40o2zzz", 62, 2},
		{65261, "0890at0dd0fx0l10nl0q50sp0xt10d12xzzz06u08y0b20d60he0ji0lm0nq0ry0u20w6zzz05c06b0890a70d40e30g10h00jx0lv0ntzzz", 78, 2},
	}
	for _, c := range cases {
		if s := ForgeSwing(c.seed); s != c.swing {
			t.Fatalf("seed %d: swing %d, the browser drew %d", c.seed, s, c.swing)
		}
		if got := judgeForge(c.seed, digits(c.moves)); got != c.quality {
			t.Fatalf("seed %d: quality %d, the browser %d", c.seed, got, c.quality)
		}
		v := Judge(Forge, c.seed, digits(c.moves))
		if v.Won != (c.quality >= ForgeToWin) || v.Score != c.quality {
			t.Fatalf("seed %d: verdict %+v", c.seed, v)
		}
	}
}

func TestForgeHammerSpamGetsLittle(t *testing.T) {
	// A strike every 120 ms through every heat takes some beats by luck, never 60%.
	var mv []byte
	for h := 0; h < ForgeHeats; h++ {
		for cs := 0; cs < 1500; cs += 12 {
			mv = append(mv, byte(cs/1296), byte(cs/36%36), byte(cs%36))
		}
		mv = append(mv, 35, 35, 35)
	}
	if len(mv) > MaxMoves {
		mv = mv[:MaxMoves/3*3]
	}
	if v := Judge(Forge, 77, mv); v.Won {
		t.Fatalf("spam won: %+v", v)
	}
}
