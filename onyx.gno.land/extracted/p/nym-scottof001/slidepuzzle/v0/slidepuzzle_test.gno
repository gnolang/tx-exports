package slidepuzzle

import (
	"testing"
)

func TestSolved(t *testing.T) {
	b := Solved(3)
	if !b.IsSolved() {
		t.Fatal("solved board not reported as solved")
	}
	if got := b.Encode(); got != "1,2,3,4,5,6,7,8,0" {
		t.Fatalf("Encode() = %q", got)
	}
}

func TestGenerateDeterministic(t *testing.T) {
	a := Generate([]byte("seed-a"), 3, 30)
	b := Generate([]byte("seed-a"), 3, 30)
	c := Generate([]byte("seed-b"), 3, 30)
	if a.Encode() != b.Encode() {
		t.Fatal("same seed produced different boards")
	}
	if a.Encode() == c.Encode() {
		t.Fatal("different seeds produced the same board")
	}
	if a.IsSolved() {
		t.Fatal("generated board is already solved")
	}
}

func TestGenerateNeverSolved(t *testing.T) {
	// 2x2 boards return to the goal often; Generate must keep walking.
	for i := 0; i < 50; i++ {
		b := Generate([]byte{byte(i)}, 2, 4)
		if b.IsSolved() {
			t.Fatalf("seed %d produced a solved board", i)
		}
	}
}

func TestGeneratedBoardsAreSolvable(t *testing.T) {
	for i := 0; i < 5; i++ {
		depth := 8
		b := Generate([]byte{byte(i), 'x'}, 3, depth)
		moves, ok := solveBFS(b, depth)
		if !ok {
			t.Fatalf("seed %d: no solution within %d moves for %s", i, depth, b.Encode())
		}
		if err := Verify(b, moves, depth); err != nil {
			t.Fatalf("seed %d: BFS solution rejected: %v", i, err)
		}
	}
}

func TestMoveDirections(t *testing.T) {
	b := Solved(3) // empty at bottom right
	up, err := b.Move('U')
	if err != nil {
		t.Fatal(err)
	}
	if got := up.Encode(); got != "1,2,3,4,5,0,7,8,6" {
		t.Fatalf("after U: %s", got)
	}
	left, _ := b.Move('L')
	if got := left.Encode(); got != "1,2,3,4,5,6,7,0,8" {
		t.Fatalf("after L: %s", got)
	}
	if b.Encode() != "1,2,3,4,5,6,7,8,0" {
		t.Fatal("Move mutated the receiver")
	}
}

func TestVerifyErrors(t *testing.T) {
	start, _ := Solved(3).Apply("UL") // solution: RD
	if err := Verify(start, "RD", 10); err != nil {
		t.Fatalf("valid solution rejected: %v", err)
	}
	cases := []struct {
		moves string
		max   int
		want  string
	}{
		{"", 10, ErrNotSolved.Error()},
		{"R", 10, ErrNotSolved.Error()},
		{"RDD", 10, "illegal move at position 2"},
		{"RX", 10, "unknown move"},
		{"RD", 1, ErrTooManyMoves.Error()},
	}
	for _, c := range cases {
		err := Verify(start, c.moves, c.max)
		if err == nil {
			t.Fatalf("moves %q: expected error containing %q", c.moves, c.want)
		}
		if !contains(err.Error(), c.want) {
			t.Fatalf("moves %q: got %q, want %q", c.moves, err.Error(), c.want)
		}
	}
}

func TestInvalidParamsPanic(t *testing.T) {
	assertPanics(t, func() { Solved(1) })
	assertPanics(t, func() { Solved(6) })
	assertPanics(t, func() { Generate([]byte("s"), 3, 0) })
	assertPanics(t, func() { Generate([]byte("s"), 3, MaxDepth+1) })
}

func TestMarkdown(t *testing.T) {
	md := Solved(2).Markdown()
	want := "| **1** | **2** |\n|:-:|:-:|\n| **3** | · |\n"
	if md != want {
		t.Fatalf("Markdown() =\n%s\nwant\n%s", md, want)
	}
}

// solveBFS finds a shortest solution of at most maxDepth moves.
func solveBFS(start Board, maxDepth int) (string, bool) {
	type node struct {
		b     Board
		moves string
	}
	seen := map[string]bool{start.Encode(): true}
	queue := []node{{start, ""}}
	for len(queue) > 0 {
		n := queue[0]
		queue = queue[1:]
		if n.b.IsSolved() {
			return n.moves, true
		}
		if len(n.moves) >= maxDepth {
			continue
		}
		for _, m := range []byte{'U', 'D', 'L', 'R'} {
			next, err := n.b.Move(m)
			if err != nil {
				continue
			}
			key := next.Encode()
			if seen[key] {
				continue
			}
			seen[key] = true
			queue = append(queue, node{next, n.moves + string(m)})
		}
	}
	return "", false
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func assertPanics(t *testing.T, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic")
		}
	}()
	f()
}
