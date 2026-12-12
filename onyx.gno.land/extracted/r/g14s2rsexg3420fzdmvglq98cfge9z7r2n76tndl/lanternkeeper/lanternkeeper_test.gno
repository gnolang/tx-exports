package lanternkeeper

import (
	"strings"
	"testing"
)

const (
	alice = address("g1alice000000000000000000000000000000000")
	bob   = address("g1bob00000000000000000000000000000000000")
	carol = address("g1carol000000000000000000000000000000000")
)

// reset clears all realm state so tests are independent.
func reset() {
	players = map[address]*Player{}
	playerIdx = nil
	totalLit = 0
}

// lightAs makes addr light cell at the given block height, via the
// internal logic function (crossing-call panics cannot be recovered
// in tests; the Light wrapper itself is covered by
// TestLightCrossingWrapper).
func lightAs(cur realm, addr address, height int64, cell int) int {
	testing.SetHeight(height)
	return light(addr, height, cell)
}

func TestLightCrossingWrapper(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(3 * EpochBlocks)
	cell := findCell(3, KindRed)
	if cell < 0 {
		t.Skip("no red lantern in epoch 3")
	}
	if pts := Light(cross(cur), cell); pts != 3 {
		t.Fatalf("Light via crossing call scored %d, want 3", pts)
	}
	if _, _, _, _, moves, _, found := PlayerInfo(alice); !found || moves != 1 {
		t.Fatalf("crossing Light did not record alice's move")
	}
}

// mustPanic runs f and fails the test unless f panics.
func mustPanic(t *testing.T, what string, f func()) {
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic: %s", what)
		}
	}()
	f()
}

// findCell returns the first cell of the given kind in an epoch, or -1.
func findCell(epoch int64, kind int) int {
	for cell := 0; cell < Cells; cell++ {
		if cellKind(epoch, cell) == kind {
			return cell
		}
	}
	return -1
}

func TestCellKindDeterministic(t *testing.T) {
	for epoch := int64(0); epoch < 50; epoch++ {
		for cell := 0; cell < Cells; cell++ {
			k1 := cellKind(epoch, cell)
			k2 := cellKind(epoch, cell)
			if k1 != k2 {
				t.Fatalf("cellKind(%d,%d) not deterministic: %d != %d", epoch, cell, k1, k2)
			}
			if k1 < KindDark || k1 > KindGolden {
				t.Fatalf("cellKind(%d,%d) = %d, out of kind range", epoch, cell, k1)
			}
		}
	}
	// Boards must actually vary between epochs.
	same := true
	for cell := 0; cell < Cells; cell++ {
		if cellKind(0, cell) != cellKind(1, cell) {
			same = false
		}
	}
	if same {
		t.Fatalf("epoch 0 and epoch 1 boards are identical")
	}
}

func TestBoardSeedStable(t *testing.T) {
	if BoardSeed(7) != BoardSeed(7) {
		t.Fatalf("BoardSeed not stable")
	}
	if BoardSeed(7) == BoardSeed(8) {
		t.Fatalf("BoardSeed collides across epochs")
	}
	if len(BoardSeed(7)) != 16 {
		t.Fatalf("BoardSeed length = %d, want 16 hex chars", len(BoardSeed(7)))
	}
}

func TestAdjacent(t *testing.T) {
	cases := []struct {
		a, b int
		want bool
	}{
		{0, 1, true}, {0, 5, true}, {12, 11, true}, {12, 17, true},
		{0, 6, false}, {0, 2, false}, {4, 5, false}, {12, 12, false},
		{24, 23, true}, {24, 19, true}, {24, 18, false},
	}
	for _, c := range cases {
		if got := adjacent(c.a, c.b); got != c.want {
			t.Fatalf("adjacent(%d,%d) = %v, want %v", c.a, c.b, got, c.want)
		}
	}
}

func TestLightScoresAndRecords(cur realm, t *testing.T) {
	reset()
	// Epoch 3 starts at height 3*EpochBlocks.
	base := int64(3 * EpochBlocks)
	cell := findCell(3, KindRed)
	if cell < 0 {
		t.Skip("no red lantern in epoch 3")
	}
	pts := lightAs(cur, alice, base, cell)
	if pts != 3 {
		t.Fatalf("first red lantern scored %d, want 3 (combo x1, no streak bonus)", pts)
	}
	total, epochScore, streak, _, moves, lastEpoch, found := PlayerInfo(alice)
	if !found || total != 3 || epochScore != 3 || streak != 1 || moves != 1 || lastEpoch != 3 {
		t.Fatalf("PlayerInfo = total %d epoch %d streak %d moves %d lastEpoch %d found %v",
			total, epochScore, streak, moves, lastEpoch, found)
	}
	keepers, lit := Stats()
	if keepers != 1 || lit != 1 {
		t.Fatalf("Stats = %d keepers, %d lit; want 1, 1", keepers, lit)
	}
}

func TestComboGrowsOnAdjacentChain(cur realm, t *testing.T) {
	reset()
	// Find an epoch with three mutually chained scoring cells: a cell,
	// a scoring neighbour, and a scoring neighbour of that neighbour.
	for epoch := int64(0); epoch < 200; epoch++ {
		for a := 0; a < Cells; a++ {
			if kindPoints[cellKind(epoch, a)] == 0 {
				continue
			}
			for b := 0; b < Cells; b++ {
				if b == a || !adjacent(a, b) || kindPoints[cellKind(epoch, b)] == 0 {
					continue
				}
				for c := 0; c < Cells; c++ {
					if c == a || c == b || !adjacent(b, c) || kindPoints[cellKind(epoch, c)] == 0 {
						continue
					}
					base := epoch * EpochBlocks
					p1 := lightAs(cur, alice, base, a)
					p2 := lightAs(cur, alice, base+2, b)
					p3 := lightAs(cur, alice, base+4, c)
					want1 := kindPoints[cellKind(epoch, a)]
					want2 := kindPoints[cellKind(epoch, b)] * 2
					want3 := kindPoints[cellKind(epoch, c)] * 3
					if p1 != want1 || p2 != want2 || p3 != want3 {
						t.Fatalf("epoch %d chain %d,%d,%d scored %d,%d,%d; want %d,%d,%d",
							epoch, a, b, c, p1, p2, p3, want1, want2, want3)
					}
					return
				}
			}
		}
	}
	t.Fatalf("no 3-cell scoring chain found in 200 epochs")
}

func TestDarkLanternBreaksCombo(cur realm, t *testing.T) {
	reset()
	for epoch := int64(0); epoch < 200; epoch++ {
		dark := findCell(epoch, KindDark)
		if dark < 0 {
			continue
		}
		// A scoring cell adjacent to the dark one, then another scoring
		// cell adjacent to the dark one: combo must restart at x1.
		var first, third int = -1, -1
		for cell := 0; cell < Cells; cell++ {
			if cell != dark && adjacent(cell, dark) && kindPoints[cellKind(epoch, cell)] > 0 {
				if first < 0 {
					first = cell
				} else {
					third = cell
				}
			}
		}
		if first < 0 || third < 0 {
			continue
		}
		base := epoch * EpochBlocks
		lightAs(cur, alice, base, first)           // combo x1
		pDark := lightAs(cur, alice, base+2, dark) // 0, combo reset
		pThird := lightAs(cur, alice, base+4, third)
		if pDark != 0 {
			t.Fatalf("dark lantern scored %d, want 0", pDark)
		}
		want := kindPoints[cellKind(epoch, third)]
		if pThird != want {
			t.Fatalf("after dark lantern, adjacent score = %d, want %d (combo x1)", pThird, want)
		}
		return
	}
	t.Fatalf("no suitable dark-lantern layout found in 200 epochs")
}

func TestMoveCapAndCooldownAndRelight(cur realm, t *testing.T) {
	reset()
	base := int64(5 * EpochBlocks)
	lightAs(cur, alice, base, 0)

	// Cooldown: next block is too soon.
	mustPanic(t, "move inside cooldown", func() {
		lightAs(cur, alice, base+1, 1)
	})
	// Re-lighting the same cell is rejected.
	mustPanic(t, "relight same cell", func() {
		lightAs(cur, alice, base+2, 0)
	})
	// Out-of-range cells are rejected.
	mustPanic(t, "cell 25", func() { lightAs(cur, alice, base+2, 25) })
	mustPanic(t, "cell -1", func() { lightAs(cur, alice, base+2, -1) })

	// Fill the remaining moves, then the cap bites.
	for i := 1; i < MovesPerEpoch; i++ {
		lightAs(cur, alice, base+int64(2*i), i)
	}
	mustPanic(t, "move cap", func() {
		lightAs(cur, alice, base+2*MovesPerEpoch, MovesPerEpoch)
	})

	// Another player is unaffected by alice's cap.
	lightAs(cur, bob, base, 0)
}

func TestStreakAndBonus(cur realm, t *testing.T) {
	reset()
	// Play epochs 10, 11, 12 consecutively: streak 1, 2, 3 and the
	// first move of epoch 12 carries a +2 streak bonus.
	for i, epoch := range []int64{10, 11, 12} {
		cell := 0
		pts := lightAs(cur, alice, epoch*EpochBlocks, cell)
		want := kindPoints[cellKind(epoch, cell)] + i // bonus = streak-1 = i
		if pts != want {
			t.Fatalf("epoch %d first move scored %d, want %d", epoch, pts, want)
		}
	}
	_, _, streak, best, _, _, _ := PlayerInfo(alice)
	if streak != 3 || best != 3 {
		t.Fatalf("streak = %d best = %d, want 3, 3", streak, best)
	}

	// Skip epoch 13, play epoch 14: streak resets to 1, no bonus.
	pts := lightAs(cur, alice, 14*EpochBlocks, 0)
	if want := kindPoints[cellKind(14, 0)]; pts != want {
		t.Fatalf("after skipped epoch, first move scored %d, want %d (no bonus)", pts, want)
	}
	_, _, streak, best, _, _, _ = PlayerInfo(alice)
	if streak != 1 || best != 3 {
		t.Fatalf("after skip streak = %d best = %d, want 1, 3", streak, best)
	}
}

func TestEpochRolloverResetsBoard(cur realm, t *testing.T) {
	reset()
	lightAs(cur, alice, 20*EpochBlocks, 7)
	// Same cell next epoch is a fresh board: allowed again.
	lightAs(cur, alice, 21*EpochBlocks, 7)
	_, epochScore, _, _, moves, lastEpoch, _ := PlayerInfo(alice)
	if lastEpoch != 21 || moves != 1 {
		t.Fatalf("after rollover lastEpoch = %d moves = %d, want 21, 1", lastEpoch, moves)
	}
	if epochScore != kindPoints[cellKind(21, 7)]+1 { // +1 streak bonus
		t.Fatalf("epoch score after rollover = %d, want %d", epochScore, kindPoints[cellKind(21, 7)]+1)
	}
}

func TestLeaderboardOrder(cur realm, t *testing.T) {
	reset()
	base := int64(30 * EpochBlocks)
	// Give bob a golden lantern if epoch 30 has one; otherwise play
	// more moves than alice. Either way bob must outrank alice, and
	// carol (no moves... one plain) must rank last or by score.
	golden := findCell(30, KindGolden)
	if golden >= 0 {
		lightAs(cur, bob, base, golden)
	} else {
		for i := 0; i < 4; i++ {
			lightAs(cur, bob, base+int64(2*i), i)
		}
	}
	plain := findCell(30, KindPlain)
	if plain < 0 {
		t.Skip("no plain lantern in epoch 30")
	}
	lightAs(cur, alice, base, plain)

	top := topPlayers(10)
	if len(top) != 2 {
		t.Fatalf("topPlayers returned %d, want 2", len(top))
	}
	if top[0].Addr != bob || top[1].Addr != alice {
		t.Fatalf("leaderboard = %s, %s; want bob, alice", top[0].Addr, top[1].Addr)
	}
	if got := topPlayers(1); len(got) != 1 || got[0].Addr != bob {
		t.Fatalf("topPlayers(1) wrong")
	}
	_ = carol
}

func TestRenderHomeAndPlayer(cur realm, t *testing.T) {
	reset()
	testing.SetHeight(40 * EpochBlocks)
	home := Render("")
	for _, want := range []string{"Lantern Keeper", "守灯人", "Epoch 40", "Leaderboard", "⬛", "How to play"} {
		if !strings.Contains(home, want) {
			t.Fatalf("Render(\"\") missing %q", want)
		}
	}
	if !strings.Contains(home, "No keepers yet") {
		t.Fatalf("empty leaderboard message missing")
	}

	lightAs(cur, alice, 40*EpochBlocks, 12)
	testing.SetHeight(40*EpochBlocks + 2)
	home = Render("")
	if !strings.Contains(home, string(alice)) {
		t.Fatalf("leaderboard missing alice after she played")
	}

	page := Render("player/" + string(alice))
	for _, want := range []string{"Keeper", "Total score", "Streak"} {
		if !strings.Contains(page, want) {
			t.Fatalf("player page missing %q", want)
		}
	}
	// The lit centre cell must show its lantern emoji, not ⬛.
	emoji := kindEmoji[cellKind(40, 12)]
	if !strings.Contains(page, emoji) {
		t.Fatalf("player board missing lit lantern %q", emoji)
	}

	ghost := Render("player/" + string(carol))
	if !strings.Contains(ghost, "has not lit any lanterns yet") {
		t.Fatalf("unknown player page wrong: %q", ghost)
	}
}

func TestCurrentEpochMath(t *testing.T) {
	testing.SetHeight(0)
	if CurrentEpoch() != 0 || BlocksLeftInEpoch() != EpochBlocks {
		t.Fatalf("height 0: epoch %d left %d", CurrentEpoch(), BlocksLeftInEpoch())
	}
	testing.SetHeight(EpochBlocks - 1)
	if CurrentEpoch() != 0 || BlocksLeftInEpoch() != 1 {
		t.Fatalf("last block of epoch 0: epoch %d left %d", CurrentEpoch(), BlocksLeftInEpoch())
	}
	testing.SetHeight(EpochBlocks)
	if CurrentEpoch() != 1 {
		t.Fatalf("height %d: epoch %d, want 1", EpochBlocks, CurrentEpoch())
	}
}
