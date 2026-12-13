package lanternriddles

import (
	"strings"
	"testing"
)

// Fixed test addresses (test-only, never used on any network).
var (
	alice = address("g1qyqszqgpqyqszqgpqyqszqgpqyqszqgpp0aavc")
	bob   = address("g1qgpqyqszqgpqyqszqgpqyqszqgpqyqszstmc8w")
	carol = address("g1qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcr3m6ed0")
)

func equal(t *testing.T, got, want interface{}) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

// aborts asserts f aborts (cross-realm panic) with a message containing substr.
func aborts(t *testing.T, substr string, f func()) {
	t.Helper()
	v := revive(f)
	if v == nil {
		t.Fatalf("expected abort containing %q, got none", substr)
	}
	if !strings.Contains(sprintAny(v), substr) {
		t.Fatalf("abort %v does not contain %q", v, substr)
	}
}

func sprintAny(v interface{}) string {
	if s, ok := v.(string); ok {
		return s
	}
	return "abort"
}

func reset() {
	riddles = nil
	players = map[address]*Player{}
	openCount = map[address]int{}
}

// NOTE: testing.SetOriginCaller must be called directly in the test body;
// wrapping it in a helper loses the caller switch after the first call.

func TestHashAnswerNormalization(t *testing.T) {
	a := HashAnswer("  The   Moon ", "salt1")
	b := HashAnswer("the moon", "salt1")
	equal(t, a, b)
	equal(t, len(a), 64)
	if HashAnswer("the moon", "salt2") == a {
		t.Fatalf("different salt must change the hash")
	}
}

func TestPostAndSolve(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	id := PostRiddle(cross(cur),
		"I shine at night but I am not a star. What am I?",
		"look up", HashAnswer("the moon", "s1"), "s1")
	equal(t, id, 1)

	testing.SetOriginCaller(bob)
	g1 := Guess(cross(cur), id, "a candle")
	equal(t, g1, "wrong")
	g2 := Guess(cross(cur), id, "  THE   Moon")
	equal(t, g2, "correct")

	// Bob: 10 + 5 quick bonus (solved on attempt 2). Alice: +3 poster points.
	equal(t, players[bob].Points, 15)
	equal(t, players[bob].Solved, 1)
	equal(t, players[alice].Points, 3)
	equal(t, riddles[0].Open, false)
	equal(t, riddles[0].Revealed, "the moon")
}

func TestPosterCannotGuessOwn(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	id := PostRiddle(cross(cur), "What has keys but cannot open a lock?",
		"", HashAnswer("a piano", "s"), "s")
	aborts(t, "poster cannot guess", func() { Guess(cross(cur), id, "a piano") })
}

func TestOneOpenRiddlePerUser(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	PostRiddle(cross(cur), "What runs but never walks at all?",
		"", HashAnswer("a river", "s"), "s")
	aborts(t, "already have an open riddle", func() {
		PostRiddle(cross(cur), "What has a face and two hands?",
			"", HashAnswer("a clock", "s"), "s")
	})
}

func TestCloseWithReveal(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	id := PostRiddle(cross(cur), "What gets wetter the more it dries?",
		"", HashAnswer("a towel", "pepper"), "pepper")

	// Wrong reveal is rejected.
	aborts(t, "does not match", func() { CloseRiddle(cross(cur), id, "a sponge") })

	c := CloseRiddle(cross(cur), id, "A Towel")
	equal(t, c, "closed")
	equal(t, riddles[0].Revealed, "a towel")

	// After closing, Alice may post again.
	id2 := PostRiddle(cross(cur), "What belongs to you but others use it more?",
		"", HashAnswer("your name", "s"), "s")
	equal(t, id2, 2)
}

func TestSlowSolveNoBonus(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	id := PostRiddle(cross(cur), "What has many needles but never sews?",
		"", HashAnswer("a pine tree", "s"), "s")
	testing.SetOriginCaller(bob)
	Guess(cross(cur), id, "a cactus")
	Guess(cross(cur), id, "a tailor")
	Guess(cross(cur), id, "a hedgehog")
	g := Guess(cross(cur), id, "a pine tree")
	equal(t, g, "correct")
	equal(t, players[bob].Points, SolverPoints) // attempt 4: no bonus
}

func TestSetNameAndLeaderboard(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	SetName(cross(cur), "Alice the Bright")
	id := PostRiddle(cross(cur), "What can you catch but never throw back?",
		"", HashAnswer("a cold", "s"), "s")
	testing.SetOriginCaller(carol)
	SetName(cross(cur), "Carol")
	Guess(cross(cur), id, "a cold")
	board := Leaderboard()
	if !strings.Contains(board, "Carol") || !strings.Contains(board, "Alice the Bright") {
		t.Fatalf("leaderboard missing names:\n%s", board)
	}
	if strings.Index(board, "Carol") > strings.Index(board, "Alice") {
		t.Fatalf("solver (15 pts) must rank above poster (3 pts):\n%s", board)
	}
}

func TestRenderShowsOpenRiddle(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	PostRiddle(cross(cur), "I speak without a mouth and hear without ears. What am I?",
		"sound", HashAnswer("an echo", "s"), "s")
	page := Render("")
	for _, want := range []string{"Lantern Riddles", "Open riddles", "speak without a mouth", "Leaderboard", "How to play"} {
		if !strings.Contains(page, want) {
			t.Fatalf("render missing %q", want)
		}
	}
	if strings.Contains(page, "an echo") {
		t.Fatalf("render must not leak the answer")
	}
}

func TestInvalidInputs(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	cases := []func(){
		func() { PostRiddle(cross(cur), "short?", "", HashAnswer("x", "s"), "s") },
		func() { PostRiddle(cross(cur), "A long enough question here?", "", "nothex", "s") },
		func() { Guess(cross(cur), 99, "whatever") },
	}
	for _, fn := range cases {
		aborts(t, "", fn)
	}
}
