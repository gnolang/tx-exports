package minesmath

import "testing"

func TestCalcMultiplierBps(t *testing.T) {
	// 5x5 board, 3 mines, 1 safe reveal -> (25/22) * 0.98 = 1.1136x -> ~11136 bps
	m1 := CalcMultiplierBps(1, 3, DefaultEdgeBps)
	if m1 < 11100 || m1 > 11150 {
		t.Fatalf("unexpected 1-reveal 3-mine mult: %d", m1)
	}
	// 5 mines, 5 safe reveals -> strictly increasing
	m5 := CalcMultiplierBps(5, 5, DefaultEdgeBps)
	m4 := CalcMultiplierBps(4, 5, DefaultEdgeBps)
	if m5 <= m4 {
		t.Fatalf("expected strictly increasing multiplier: m4=%d m5=%d", m4, m5)
	}
	// Invalid inputs return 0
	if CalcMultiplierBps(23, 3, DefaultEdgeBps) != 0 {
		t.Fatalf("expected 0 for impossible reveal count")
	}
}

func TestDeriveMineMaskDeterminismAndCount(t *testing.T) {
	m1 := DeriveMineMask("gno-round-1:client42:1842600", 5)
	m2 := DeriveMineMask("gno-round-1:client42:1842600", 5)
	if m1 != m2 {
		t.Fatalf("expected deterministic mine mask")
	}
	count := 0
	for i := 0; i < GridSize; i++ {
		if IsMine(m1, i) {
			count++
		}
	}
	if count != 5 {
		t.Fatalf("expected exactly 5 mines, got %d", count)
	}
}

func TestGoldenSHA256CrossPlatformParity(t *testing.T) {
	// Golden vector verified against Python hashlib & browser Web Crypto SHA-256:
	// seed="gnomine:1:g1alice:lucky:1842900", mineCount=5 -> exact tiles [0, 6, 8, 9, 12]
	mask := DeriveMineMask("gnomine:1:g1alice:lucky:1842900", 5)
	want := []int{0, 6, 8, 9, 12}
	var got []int
	for i := 0; i < GridSize; i++ {
		if IsMine(mask, i) {
			got = append(got, i)
		}
	}
	if len(got) != len(want) {
		t.Fatalf("expected %v, got %v", want, got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("cross-platform parity mismatch: want %v, got %v", want, got)
		}
	}
}

func TestVRFHashChainAndEvalStep(t *testing.T) {
	// Build a 25-step SHA-256 hash chain from a deterministic root seed
	seed := SHA256Hex("gnomine-vrf-test-root")
	chain := make([]string, GridSize+1)
	chain[GridSize] = seed
	for i := GridSize; i > 0; i-- {
		chain[i-1] = SHA256Hex(chain[i])
	}
	root := chain[0]

	// Step 1 verification must pass for chain[1] -> chain[0] and reject wrong preimage
	if !VerifyHashStep(chain[1], root) {
		t.Fatalf("expected valid hash step 1 -> 0")
	}
	if VerifyHashStep(chain[2], root) {
		t.Fatalf("expected invalid skip step 2 -> 0")
	}
	if !VerifyHashChainN(seed, GridSize, root) {
		t.Fatalf("expected full 25-step hash chain verification to succeed")
	}

	// EvalStepIsMine determinism & edge cases
	r1 := EvalStepIsMine(chain[1], "player-seed", 1, 7, 25, 3)
	r2 := EvalStepIsMine(chain[1], "player-seed", 1, 7, 25, 3)
	if r1 != r2 {
		t.Fatalf("expected deterministic EvalStepIsMine")
	}
	if !EvalStepIsMine(chain[1], "player-seed", 1, 7, 3, 3) {
		t.Fatalf("expected guaranteed mine when mineCount == remainingTiles")
	}
	if EvalStepIsMine(chain[1], "player-seed", 1, 7, 25, 0) {
		t.Fatalf("expected guaranteed safe when mineCount == 0")
	}
}
