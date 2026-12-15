package sente

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Every line of every built-in puzzle: Black's moves get exactly the stored
// replies, and the last move solves it.
func TestEveryPuzzleLineSolves(cur realm, t *testing.T) {
	uassert.Equal(t, 5, puzzles.Size())
	solver := testutils.TestAddress("solver")
	testing.SetRealm(testing.NewUserRealm(solver))
	for id := 1; id <= puzzles.Size(); id++ {
		pz := mustPuzzle(id)
		for _, line := range pz.lines {
			SolvePuzzle(cross(cur), id, "restart")
			for i := 0; i < len(line); i += 2 {
				msg := SolvePuzzle(cross(cur), id, line[i])
				if i == len(line)-1 {
					if !strings.HasPrefix(msg, "Solved! ") {
						t.Fatalf("puzzle %d line %v: last move gave %q", id, line, msg)
					}
				} else if !strings.HasPrefix(msg, "White answers "+line[i+1]+".") {
					t.Fatalf("puzzle %d line %v move %s: %q", id, line, line[i], msg)
				}
			}
		}
		uassert.Equal(t, 1, pz.solvers) // several solves by one player count once
	}
	uassert.Equal(t, 5, len(getPlayer(solver).solved))
}

func TestWrongMovesFail(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("guesser")))
	wrong := map[int]string{1: "E3", 2: "C3", 3: "G5", 4: "A1", 5: "D5"} // 3: atari from the wrong side; 5: chasing from behind
	for id, mv := range wrong {
		msg := SolvePuzzle(cross(cur), id, mv)
		if !strings.HasPrefix(msg, "Not this time") {
			t.Fatalf("puzzle %d: %s should fail, got %q", id, mv, msg)
		}
		// The next move starts a fresh attempt.
		pz := mustPuzzle(id)
		msg = SolvePuzzle(cross(cur), id, pz.lines[0][0])
		if strings.HasPrefix(msg, "Not this time") {
			t.Fatalf("puzzle %d: fresh attempt failed: %q", id, msg)
		}
	}
	uassert.AbortsWithMessage(t, cur, "goban: point is occupied", func() { SolvePuzzle(cross(cur), 1, "D5") })
	uassert.AbortsWithMessage(t, cur, "play a point such as E4 (or restart)", func() { SolvePuzzle(cross(cur), 1, "pass") })
	uassert.AbortsWithMessage(t, cur, "no puzzle 99", func() { SolvePuzzle(cross(cur), 99, "E4") })
}

func TestAddPuzzleIsCuratedAndValidated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the curator can add puzzles", func() { AddPuzzle(cross(cur), "x|y|D5 F5 E6|E5|E5|E4") })
	testing.SetRealm(testing.NewUserRealm(admin))
	uassert.AbortsWithMessage(t, cur, "line must capture exactly at its last move: E3", func() { AddPuzzle(cross(cur), "x|y|D5 F5 E6|E5|E5|E3") })
	uassert.AbortsWithMessage(t, cur, "every target must be a white stone", func() { AddPuzzle(cross(cur), "x|y|D5 F5 E6|E5|D5|E4") })
	uassert.AbortsWithMessage(t, cur, "puzzle spec needs 6 fields: title|goal|black|white|targets|lines", func() { AddPuzzle(cross(cur), "x|y") })
	// White's reply is found by Black's moves alone, so two lines with the same
	// Black moves must give the same reply (here B1 and B2 after A1).
	uassert.AbortsWithMessage(t, cur, "lines with the same Black moves need the same White reply: A1 B1 J9 C1 E4 / A1 B2 H9 B1 E4",
		func() { AddPuzzle(cross(cur), "x|y|D5 F5 E6|E5|E5|A1 B1 J9 C1 E4;A1 B2 H9 B1 E4") })
	id := AddPuzzle(cross(cur), "Corner|Capture the corner stone.|B9|A9|A9|A8")
	uassert.Equal(t, 6, id)
}
