// Unit tests for the pure (chain-free) parts of Tavern Dice Duel.
// Payment / settlement flows are covered by filetests, which can
// simulate user realms and block heights (see filetests/).
package tavern_dice

import (
	"strconv"
	"testing"
)

// diceFromSeed must always return a die face (1-6), be deterministic
// for the same seed, and actually vary across seeds.
func TestDiceFromSeedRange(t *testing.T) {
	for i := 0; i < 200; i++ {
		seed := "test-seed-" + strconv.Itoa(i)
		v := diceFromSeed(seed)
		if v < 1 || v > 6 {
			t.Fatalf("diceFromSeed(%q) = %d, want 1..6", seed, v)
		}
		if diceFromSeed(seed) != v {
			t.Fatalf("diceFromSeed(%q) is not deterministic", seed)
		}
	}
}

func TestDiceFromSeedVaries(t *testing.T) {
	seen := map[int]bool{}
	for i := 0; i < 200; i++ {
		seen[diceFromSeed("vary-" + strconv.Itoa(i))] = true
	}
	// A die that only ever shows one face is broken. Expect >= 4 faces
	// across 200 distinct seeds (overwhelmingly likely for a real hash).
	if len(seen) < 4 {
		t.Fatalf("diceFromSeed only produced %d distinct faces in 200 seeds", len(seen))
	}
}

// The stake bounds must reject dust and absurd stakes.
func TestStakeBounds(t *testing.T) {
	if minStake != 10_000 {
		t.Fatalf("minStake = %d, want 10000 (0.01 GNOT)", minStake)
	}
	if maxStake != 1_000_000_000 {
		t.Fatalf("maxStake = %d, want 1000000000 (1000 GNOT)", maxStake)
	}
	if expiryBlocks != 14_400 {
		t.Fatalf("expiryBlocks = %d, want 14400", expiryBlocks)
	}
}
