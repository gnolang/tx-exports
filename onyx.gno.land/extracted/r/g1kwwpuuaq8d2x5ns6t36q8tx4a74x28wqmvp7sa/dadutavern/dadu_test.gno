package dadutavern

import "testing"

func TestCreateDuel(t *testing.T) {
	id := CreateDuel("g1player1", "g1player2")
	if id != 0 {
		t.Fatalf("expected first duel id 0, got %d", id)
	}
	if duels[id].p2 != "g1player2" {
		t.Fatalf("opponent not stored")
	}
}

func TestCommit(t *testing.T) {
	id := CreateDuel("g1a", "g1b")
	Commit(id, "g1a", "hash-abc")
	if duels[id].commit1 != "hash-abc" {
		t.Fatalf("commitment not stored")
	}
}

func TestRevealSettlesWinner(t *testing.T) {
	id := CreateDuel("g1alice", "g1bob")
	Commit(id, "g1alice", HashCommit(6, "s1"))
	Commit(id, "g1bob", HashCommit(3, "s2"))
	Reveal(id, "g1alice", 6, "s1")
	if Winner(id) != "" {
		t.Fatalf("duel settled before both reveals")
	}
	Reveal(id, "g1bob", 3, "s2")
	if Winner(id) != "g1alice" {
		t.Fatalf("expected g1alice to win, got %q", Winner(id))
	}
	if Wins("g1alice") != 1 {
		t.Fatalf("leaderboard not updated")
	}
}

func TestRevealDraw(t *testing.T) {
	id := CreateDuel("g1carol", "g1dave")
	Commit(id, "g1carol", HashCommit(4, "x"))
	Commit(id, "g1dave", HashCommit(4, "y"))
	Reveal(id, "g1carol", 4, "x")
	Reveal(id, "g1dave", 4, "y")
	if Winner(id) != "draw" {
		t.Fatalf("expected draw, got %q", Winner(id))
	}
}

func TestRevealMismatchPanics(t *testing.T) {
	id := CreateDuel("g1erin", "g1frank")
	Commit(id, "g1erin", HashCommit(2, "real"))
	Commit(id, "g1frank", HashCommit(5, "ok"))
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic on mismatched reveal")
		}
	}()
	Reveal(id, "g1erin", 6, "real") // tried to change dice after commit
}

func TestRender(t *testing.T) {
	if Render("") == "" {
		t.Fatalf("Render returned empty string")
	}
}
