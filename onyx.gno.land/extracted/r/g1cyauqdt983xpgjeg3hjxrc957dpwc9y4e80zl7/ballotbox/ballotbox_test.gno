package ballotbox

import (
	"strings"
	"testing"
)

var (
	alice = address("g1alicealicealicealicealicealicealiceal")
	bob   = address("g1bobbobbobbobbobbobbobbobbobbobbobbo")
	carol = address("g1carolcarolcarolcarolcarolcarolcarolca")
)

func reset() {
	polls = nil
}

func mustPanic(t *testing.T, what string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("expected panic: %s", what)
		}
	}()
	fn()
}

func TestFullFlow(t *testing.T) {
	reset()
	id := createPoll(alice, "Best night to visit the tavern?")
	if id != 0 {
		t.Fatalf("first poll id = %d, want 0", id)
	}
	addOption(alice, id, "Friday")
	addOption(alice, id, "Saturday")
	addOption(alice, id, "Sunday")

	vote(bob, id, 1)
	vote(carol, id, 1)
	vote(alice, id, 0)

	p := getPoll(id)
	if totalVotes(p) != 3 {
		t.Fatalf("total votes = %d, want 3", totalVotes(p))
	}
	if p.Votes[1] != 2 {
		t.Fatalf("Saturday votes = %d, want 2", p.Votes[1])
	}

	closePoll(alice, id)
	if !p.Closed {
		t.Fatal("poll should be closed")
	}
}

func TestOneVotePerAddress(t *testing.T) {
	reset()
	id := createPoll(alice, "Soup or stew?")
	addOption(alice, id, "Soup")
	addOption(alice, id, "Stew")
	vote(bob, id, 0)
	mustPanic(t, "second vote by same address", func() { vote(bob, id, 1) })
}

func TestOnlyCreatorManages(t *testing.T) {
	reset()
	id := createPoll(alice, "Ale or cider?")
	mustPanic(t, "add option by non-creator", func() { addOption(bob, id, "Ale") })
	addOption(alice, id, "Ale")
	addOption(alice, id, "Cider")
	mustPanic(t, "close by non-creator", func() { closePoll(bob, id) })
}

func TestVotingRules(t *testing.T) {
	reset()
	id := createPoll(alice, "Live music?")
	mustPanic(t, "vote before options exist", func() { vote(bob, id, 0) })
	addOption(alice, id, "Yes")
	addOption(alice, id, "No")
	mustPanic(t, "vote for missing option", func() { vote(bob, id, 7) })
	mustPanic(t, "add option after first vote", func() {
		vote(bob, id, 0)
		addOption(alice, id, "Maybe")
	})
	mustPanic(t, "vote on unknown poll", func() { vote(bob, 99, 0) })
	closePoll(alice, id)
	mustPanic(t, "vote after close", func() { vote(carol, id, 0) })
	mustPanic(t, "double close", func() { closePoll(alice, id) })
}

func TestValidation(t *testing.T) {
	reset()
	mustPanic(t, "empty question", func() { createPoll(alice, "   ") })
	id := createPoll(alice, "Darts tournament?")
	for i := 0; i < maxOptions; i++ {
		addOption(alice, id, "team")
	}
	mustPanic(t, "too many options", func() { addOption(alice, id, "one more") })
}

func TestRender(t *testing.T) {
	reset()
	empty := Render("")
	if !strings.Contains(empty, "No polls yet") {
		t.Fatalf("empty board render missing placeholder: %q", empty)
	}
	id := createPoll(alice, "Best house brew?")
	addOption(alice, id, "Stout")
	addOption(alice, id, "Porter")
	vote(bob, id, 0)

	board := Render("")
	if !strings.Contains(board, "Best house brew?") {
		t.Fatalf("board render missing question: %q", board)
	}
	page := Render("poll/0")
	if !strings.Contains(page, "Stout") || !strings.Contains(page, "1 votes") {
		t.Fatalf("poll render wrong: %q", page)
	}
	if !strings.Contains(Render("poll/42"), "Unknown poll") {
		t.Fatal("unknown poll should render a friendly message")
	}
}

// TestExportedCreatePoll exercises the on-chain wrapper once; the
// realm caller in tests is the framework's default test user.
func TestExportedCreatePoll(cur realm, t *testing.T) {
	reset()
	id := CreatePoll(cross(cur), "Does the wrapper work?")
	if PollCount() != 1 {
		t.Fatalf("poll count = %d, want 1", PollCount())
	}
	p := getPoll(id)
	if p.Question != "Does the wrapper work?" {
		t.Fatalf("question = %q", p.Question)
	}
	if p.Creator == address("") {
		t.Fatal("creator must be recorded from the realm caller")
	}
}
