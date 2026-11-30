package liberties

import "testing"

const (
	alice = "g1alice000000000000000000000000000000000"
	bob   = "g1bob00000000000000000000000000000000000"
	carol = "g1carol0000000000000000000000000000000000"
)

func TestOpenGameAcceptFlow(t *testing.T) {
	g := NewOpenGame(alice, 9, 7)
	if g.Status != StatusOpen {
		t.Fatalf("expected open, got %v", g.Status)
	}
	if err := g.Accept(alice); err != ErrSelfChallenge {
		t.Fatalf("expected ErrSelfChallenge, got %v", err)
	}
	if err := g.Accept(bob); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if g.Status != StatusActive || g.White != bob {
		t.Fatalf("expected active game with white=bob, got status=%v white=%s", g.Status, g.White)
	}
	// Can't accept twice.
	if err := g.Accept(carol); err != ErrNotOpen {
		t.Fatalf("expected ErrNotOpen on double-accept, got %v", err)
	}
}

func TestTurnEnforcement(t *testing.T) {
	g := NewDirectGame(alice, bob, 9, 7)

	// Bob (white) tries to move first; black goes first.
	if err := g.Move(bob, 0, 0); err != ErrNotYourTurn {
		t.Fatalf("expected ErrNotYourTurn, got %v", err)
	}
	// Random outsider can't move either.
	if err := g.Move(carol, 0, 0); err != ErrNotAPlayer {
		t.Fatalf("expected ErrNotAPlayer, got %v", err)
	}
	if err := g.Move(alice, 0, 0); err != nil {
		t.Fatalf("unexpected error for black's legal first move: %v", err)
	}
	if g.ToMove != White {
		t.Fatalf("expected turn to pass to white")
	}
}

func TestMoveAppliesToGameBoard(t *testing.T) {
	g := NewDirectGame(alice, bob, 9, 7)
	must(t, g.Move(alice, 4, 4))
	if g.Board.At(4, 4) != Black {
		t.Fatalf("expected black stone recorded on game board")
	}
	if g.MoveCount != 1 {
		t.Fatalf("expected move count 1, got %d", g.MoveCount)
	}
}

// Classic ko fight: black captures a single white stone, white is
// forbidden from immediately recapturing (which would repeat the prior
// position), but may do so after an intervening move on each side.
//
// Shape built, with x=column/y=row:
//
//	y=0:  .  W  B  .
//	y=1:  W  B  W  B      <- (2,1) is White's lone stone, about to be captured
//	y=2:  .  W  B  .
//
// Black stones at (2,0),(3,1),(2,2) plus the final capturing move at
// (1,1) surround White's stone at (2,1). White stones at (1,0),(0,1),
// (1,2) leave Black's (1,1) with exactly one liberty, at (2,1), once the
// capture clears it: the textbook ko.
func TestKoRuleBlocksImmediateRecapture(t *testing.T) {
	g := NewDirectGame(alice, bob, 9, 7)
	type mv struct {
		who  string
		x, y int
	}
	seq := []mv{
		{alice, 2, 0}, // B
		{bob, 1, 0},   // W
		{alice, 3, 1}, // B
		{bob, 0, 1},   // W
		{alice, 2, 2}, // B
		{bob, 1, 2},   // W
		{alice, 7, 7}, // B filler, elsewhere
		{bob, 2, 1},   // W plays the stone that will be captured (1 liberty: (1,1))
		{alice, 1, 1}, // B captures White's (2,1); Black's group now has 1 liberty, at (2,1)
	}
	for _, m := range seq {
		if err := g.Move(m.who, m.x, m.y); err != nil {
			t.Fatalf("setup move (%d,%d) by %s failed: %v", m.x, m.y, m.who, err)
		}
	}
	if g.Board.At(2, 1) != Empty {
		t.Fatalf("expected white stone at (2,1) to have been captured")
	}
	_, blackLibs := g.Board.group(1, 1)
	if blackLibs != 1 {
		t.Fatalf("expected the capturing black stone to have exactly 1 liberty, got %d", blackLibs)
	}

	// White to move: recapturing immediately at (2,1) would recreate the
	// board position from just before Black's last move. Forbidden.
	if err := g.Move(bob, 2, 1); err != ErrKoViolation {
		t.Fatalf("expected ErrKoViolation on immediate recapture, got %v", err)
	}
	// It's still White's turn since the illegal attempt didn't consume it.
	if g.ToMove != White {
		t.Fatalf("a rejected move must not advance the turn")
	}

	// White plays elsewhere, Black plays elsewhere: the ko restriction
	// (which only ever blocks the single very-next move) is gone, so
	// White retaking at (2,1) is now a normal, legal capture.
	must(t, g.Move(bob, 6, 6))
	must(t, g.Move(alice, 0, 8))
	if err := g.Move(bob, 2, 1); err != nil {
		t.Fatalf("expected recapture to be legal after an intervening move, got %v", err)
	}
	if g.Board.At(1, 1) != Empty {
		t.Fatalf("expected Black's ko stone at (1,1) to have been recaptured")
	}
}

func TestTwoPassesEndGameAndScore(t *testing.T) {
	g := NewDirectGame(alice, bob, 9, 7)
	must(t, g.Move(alice, 0, 0))
	must(t, g.Pass(bob))
	if g.Status != StatusActive {
		t.Fatalf("one pass should not end the game")
	}
	must(t, g.Pass(alice))
	if g.Status != StatusFinished {
		t.Fatalf("two consecutive passes should end the game")
	}
	if g.Result != ResultScore {
		t.Fatalf("expected ResultScore, got %v", g.Result)
	}
	// Black's single stone is the only stone on the board, so under area
	// scoring the entire rest of the empty 9x9 board counts as Black's
	// territory too (every empty region borders Black and nothing else):
	// 1 stone + 80 territory = 81. White has 0 stones + komi 7.
	if g.BlackScore != 81 {
		t.Fatalf("expected black score 81, got %d", g.BlackScore)
	}
	if g.WhiteScore != 7 {
		t.Fatalf("expected white score 7 (komi), got %d", g.WhiteScore)
	}
	if g.Winner != alice {
		t.Fatalf("expected black (alice) to win, got winner=%q", g.Winner)
	}
}

func TestResignation(t *testing.T) {
	g := NewDirectGame(alice, bob, 9, 7)
	must(t, g.Move(alice, 0, 0))
	must(t, g.Resign(alice))
	if g.Status != StatusFinished || g.Result != ResultResignation {
		t.Fatalf("expected finished/resignation, got %v/%v", g.Status, g.Result)
	}
	if g.Winner != bob {
		t.Fatalf("expected bob to win by resignation, got %q", g.Winner)
	}
	// Can't act on a finished game.
	if err := g.Move(bob, 1, 1); err != ErrNotActive {
		t.Fatalf("expected ErrNotActive on finished game, got %v", err)
	}
}

func TestCannotMoveBeforeAccept(t *testing.T) {
	g := NewOpenGame(alice, 9, 7)
	if err := g.Move(alice, 0, 0); err != ErrNotActive {
		t.Fatalf("expected ErrNotActive before a second player joins, got %v", err)
	}
}
