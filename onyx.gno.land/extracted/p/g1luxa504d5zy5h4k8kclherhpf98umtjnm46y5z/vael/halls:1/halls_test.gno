package halls

import (
	"encoding/hex"
	"testing"
)

// Vectors shared with Crown's Solidity and Rust judges (Halls.t.sol, halls.rs).

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func TestCupsCountUntilTheFirstMiss(t *testing.T) {
	seeds := []uint32{7, 99, 123_456, 0xffffffff}
	plays := []string{"0001010200", "0201010100", "0000010102", "0100020102"}
	for i, seed := range seeds {
		right := mustHex(plays[i])
		if got := judgeCups(seed, right); got != 5 {
			t.Fatalf("seed %d: cleared %d, want 5", seed, got)
		}
		if v := Judge(Cups, seed, right); !v.Won || v.Grade != 100 || v.Score != 5 {
			t.Fatalf("seed %d: verdict %+v", seed, v)
		}
		miss := append([]byte{}, right...)
		miss[3] = (miss[3] + 1) % 3
		if got := judgeCups(seed, miss); got != 3 {
			t.Fatalf("seed %d: with a miss in round 4, cleared %d, want 3", seed, got)
		}
		if v := Judge(Cups, seed, miss); !v.Won || v.Grade != 33 {
			t.Fatalf("seed %d: verdict %+v, want a grade-33 win", seed, v)
		}
		miss[1] = (miss[1] + 1) % 3
		if got := judgeCups(seed, miss); got != 1 {
			t.Fatalf("seed %d: nothing after a miss counts; cleared %d", seed, got)
		}
		if Judge(Cups, seed, miss).Won {
			t.Fatalf("seed %d: one round cleared must lose", seed)
		}
		if judgeCups(seed, nil) != 0 {
			t.Fatalf("seed %d: no moves must clear nothing", seed)
		}
	}
}

func TestSignalsCountShipsAndWrecks(t *testing.T) {
	seeds := []uint32{3, 4242, 0xdeadbeef}
	all := []string{
		"020001000301010001020000020103030102010202030200030103030102000102000001030202030202",
		"020103020201010101020203020301030300020000000000000001010201030100030002020103000300",
		"030103010103000100000301020202030301010200020302030100000101030200020200020100020001",
	}
	six := []string{
		"0200010901000102000002090102020302000301030301020001020000",
		"0201030901010102020302090200000000000000010102010301000300",
		"0301030900010000030102090102000203020301000001010302000202",
	}
	sunk := []string{"02000109090902010303010201", "02010309090902030103030002", "03010309090902020203030101"}
	for i, seed := range seeds {
		if s, w := judgeSignals(seed, mustHex(all[i])); s != 8 || w != 0 {
			t.Fatalf("seed %d: all right gave %d saved %d wrecks", seed, s, w)
		}
		if v := Judge(Signals, seed, mustHex(all[i])); !v.Won || v.Grade != 100 {
			t.Fatalf("seed %d: verdict %+v", seed, v)
		}
		if s, w := judgeSignals(seed, mustHex(six[i])); s != 6 || w != 2 {
			t.Fatalf("seed %d: six gave %d saved %d wrecks", seed, s, w)
		}
		if v := Judge(Signals, seed, mustHex(six[i])); !v.Won || v.Grade != 33 {
			t.Fatalf("seed %d: verdict %+v", seed, v)
		}
		if s, w := judgeSignals(seed, mustHex(sunk[i])); s != 1 || w != 3 {
			t.Fatalf("seed %d: sunk gave %d saved %d wrecks", seed, s, w)
		}
		if s, _ := judgeSignals(seed^1, mustHex(all[i])); s >= 6 {
			t.Fatalf("seed %d: a forged stream from another seed won", seed)
		}
	}
}

func TestWalkingOutMidShip(t *testing.T) {
	all := mustHex("020001000301010001020000020103030102010202030200030103030102000102000001030202030202")
	if s, w := judgeSignals(3, all[:4]); s != 1 || w != 0 {
		t.Fatalf("got %d saved %d wrecks, want 1 and 0", s, w)
	}
}

func TestTooManyMoves(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatal("expected a panic")
		}
	}()
	Judge(Cups, 1, make([]byte, MaxMoves+1))
}

func TestSolveMatchesTheVectors(t *testing.T) {
	if hex.EncodeToString(Solve(Cups, 7)) != "0001010200" {
		t.Fatalf("cups seed 7: %x", Solve(Cups, 7))
	}
	if hex.EncodeToString(Solve(Signals, 3)) != "020001000301010001020000020103030102010202030200030103030102000102000001030202030202" {
		t.Fatalf("signals seed 3: %x", Solve(Signals, 3))
	}
	for seed := uint32(1); seed < 40; seed++ {
		if v := Judge(Cups, seed*2654435761, Solve(Cups, seed*2654435761)); v.Grade != 100 {
			t.Fatalf("cups seed %d: %+v", seed, v)
		}
		if v := Judge(Signals, seed*40503, Solve(Signals, seed*40503)); v.Grade != 100 {
			t.Fatalf("signals seed %d: %+v", seed, v)
		}
	}
}
