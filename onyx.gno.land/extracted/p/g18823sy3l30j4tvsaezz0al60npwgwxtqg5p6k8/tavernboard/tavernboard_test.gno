package tavernboard

import (
	"strings"
	"testing"
)

func mustPost(t *testing.T, b *Board, poster address, title string, reward int64) int64 {
	t.Helper()
	id, err := b.Post(poster, title, "do the thing", reward, 1_700_000_000)
	if err != nil {
		t.Fatalf("Post failed: %v", err)
	}
	return id
}

func TestPostValid(t *testing.T) {
	b := NewBoard()
	id := mustPost(t, b, "g1alice", "Fetch moonwater", 2_000_000)
	if id != 1 {
		t.Fatalf("want id 1, got %d", id)
	}
	q, err := b.Get(1)
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	if q.Title != "Fetch moonwater" || q.Status != StatusOpen || q.Reward != 2_000_000 {
		t.Fatalf("bad quest: %+v", q)
	}
	if q.Poster != "g1alice" || q.Claimer != "" {
		t.Fatalf("bad poster/claimer: %+v", q)
	}
	total, open, _, _, _ := b.Counts()
	if total != 1 || open != 1 {
		t.Fatalf("counts want (1,1), got (%d,%d)", total, open)
	}
}

func TestPostValidation(t *testing.T) {
	b := NewBoard()
	cases := []struct {
		name   string
		poster address
		title  string
		desc   string
		reward int64
	}{
		{"empty poster", "", "Valid title", "d", 2_000_000},
		{"short title", "g1alice", "ab", "d", 2_000_000},
		{"long title", "g1alice", strings.Repeat("x", 81), "d", 2_000_000},
		{"long desc", "g1alice", "Valid title", strings.Repeat("x", 501), 2_000_000},
		{"zero reward", "g1alice", "Valid title", "d", 0},
		{"dust reward", "g1alice", "Valid title", "d", 999_999},
		{"huge reward", "g1alice", "Valid title", "d", 1_000_000_000_001},
	}
	for _, c := range cases {
		if _, err := b.Post(c.poster, c.title, c.desc, c.reward, 1); err == nil {
			t.Fatalf("%s: want error, got nil", c.name)
		}
	}
	total, _, _, _, _ := b.Counts()
	if total != 0 {
		t.Fatalf("failed posts must not add quests, got %d", total)
	}
}

func TestClaimFlow(t *testing.T) {
	b := NewBoard()
	id := mustPost(t, b, "g1alice", "Fetch moonwater", 2_000_000)
	// Poster cannot claim their own quest.
	if err := b.Claim("g1alice", id); err != ErrOwnQuest {
		t.Fatalf("own claim: want ErrOwnQuest, got %v", err)
	}
	// Unknown quest.
	if err := b.Claim("g1bob", 99); err != ErrQuestNotFound {
		t.Fatalf("unknown quest: want ErrQuestNotFound, got %v", err)
	}
	// Bob claims.
	if err := b.Claim("g1bob", id); err != nil {
		t.Fatalf("Claim failed: %v", err)
	}
	// Double claim fails.
	if err := b.Claim("g1carol", id); err != ErrAlreadyClaimed {
		t.Fatalf("double claim: want ErrAlreadyClaimed, got %v", err)
	}
	// Non-claimer cannot unclaim.
	if err := b.Unclaim("g1carol", id); err != ErrNotClaimer {
		t.Fatalf("unclaim by stranger: want ErrNotClaimer, got %v", err)
	}
	// Claimer releases it.
	if err := b.Unclaim("g1bob", id); err != nil {
		t.Fatalf("Unclaim failed: %v", err)
	}
	// Carol claims the freed quest.
	if err := b.Claim("g1carol", id); err != nil {
		t.Fatalf("re-claim failed: %v", err)
	}
	q, _ := b.Get(id)
	if q.Status != StatusClaimed || q.Claimer != "g1carol" {
		t.Fatalf("bad state after re-claim: %+v", q)
	}
}

func TestCompleteFlow(t *testing.T) {
	b := NewBoard()
	id := mustPost(t, b, "g1alice", "Fetch moonwater", 2_000_000)
	// Cannot complete an open (unclaimed) quest.
	if _, _, err := b.Complete("g1alice", id, 1_700_000_100); err != ErrNotClaimed {
		t.Fatalf("complete open: want ErrNotClaimed, got %v", err)
	}
	if err := b.Claim("g1bob", id); err != nil {
		t.Fatalf("Claim failed: %v", err)
	}
	// Non-poster cannot complete.
	if _, _, err := b.Complete("g1bob", id, 1_700_000_100); err != ErrNotPoster {
		t.Fatalf("complete by claimer: want ErrNotPoster, got %v", err)
	}
	// Poster completes: pays the claimer.
	claimer, reward, err := b.Complete("g1alice", id, 1_700_000_100)
	if err != nil {
		t.Fatalf("Complete failed: %v", err)
	}
	if claimer != "g1bob" || reward != 2_000_000 {
		t.Fatalf("payout want (g1bob, 2000000), got (%s, %d)", claimer, reward)
	}
	// Already done.
	if _, _, err := b.Complete("g1alice", id, 1_700_000_200); err != ErrAlreadyCompleted {
		t.Fatalf("double complete: want ErrAlreadyCompleted, got %v", err)
	}
	if err := b.Claim("g1carol", id); err != ErrAlreadyCompleted {
		t.Fatalf("claim done quest: want ErrAlreadyCompleted, got %v", err)
	}
	// Stats recorded.
	completed, earned := b.Stats("g1bob")
	if completed != 1 || earned != 2_000_000 {
		t.Fatalf("stats want (1, 2000000), got (%d, %d)", completed, earned)
	}
}

func TestCancelFlow(t *testing.T) {
	b := NewBoard()
	id := mustPost(t, b, "g1alice", "Fetch moonwater", 2_000_000)
	// Non-poster cannot cancel.
	if _, err := b.Cancel("g1bob", id); err != ErrNotPoster {
		t.Fatalf("cancel by stranger: want ErrNotPoster, got %v", err)
	}
	// Poster cancels the open quest: full refund.
	refund, err := b.Cancel("g1alice", id)
	if err != nil {
		t.Fatalf("Cancel failed: %v", err)
	}
	if refund != 2_000_000 {
		t.Fatalf("refund want 2000000, got %d", refund)
	}
	// Cancelled quest cannot be claimed.
	if err := b.Claim("g1bob", id); err != ErrNotOpen {
		t.Fatalf("claim cancelled: want ErrNotOpen, got %v", err)
	}
	// Cannot cancel a claimed quest.
	id2 := mustPost(t, b, "g1alice", "Second quest", 3_000_000)
	if err := b.Claim("g1bob", id2); err != nil {
		t.Fatalf("Claim failed: %v", err)
	}
	if _, err := b.Cancel("g1alice", id2); err != ErrNotOpen {
		t.Fatalf("cancel claimed: want ErrNotOpen, got %v", err)
	}
}

func TestLeaderboard(t *testing.T) {
	b := NewBoard()
	// Alice posts 3 quests; Bob completes 2, Carol completes 1 (bigger reward).
	a := mustPost(t, b, "g1alice", "Quest one", 2_000_000)
	c := mustPost(t, b, "g1alice", "Quest two", 5_000_000)
	d := mustPost(t, b, "g1alice", "Quest three", 2_000_000)
	if err := b.Claim("g1bob", a); err != nil {
		t.Fatalf("Claim a: %v", err)
	}
	if err := b.Claim("g1carol", c); err != nil {
		t.Fatalf("Claim c: %v", err)
	}
	if err := b.Claim("g1bob", d); err != nil {
		t.Fatalf("Claim d: %v", err)
	}
	if _, _, err := b.Complete("g1alice", a, 10); err != nil {
		t.Fatalf("Complete a: %v", err)
	}
	if _, _, err := b.Complete("g1alice", c, 11); err != nil {
		t.Fatalf("Complete c: %v", err)
	}
	if _, _, err := b.Complete("g1alice", d, 12); err != nil {
		t.Fatalf("Complete d: %v", err)
	}
	lb := b.Leaderboard()
	if len(lb) != 2 {
		t.Fatalf("leaderboard want 2 rows, got %d", len(lb))
	}
	if lb[0].Address != "g1bob" || lb[0].Completed != 2 || lb[0].Earned != 4_000_000 {
		t.Fatalf("rank 1 want bob (2, 4000000), got %+v", lb[0])
	}
	if lb[1].Address != "g1carol" || lb[1].Completed != 1 || lb[1].Earned != 5_000_000 {
		t.Fatalf("rank 2 want carol (1, 5000000), got %+v", lb[1])
	}
	// Open list is empty after all three are done.
	if open := b.Open(); len(open) != 0 {
		t.Fatalf("open want 0, got %d", len(open))
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := map[int64]string{
		1_000_000:   "1 GNOT",
		2_500_000:   "2.5 GNOT",
		1_500_000:   "1.5 GNOT",
		1_000_001:   "1.000001 GNOT",
		1_000_100:   "1.0001 GNOT",
		0:           "0 GNOT",
		123_456_789: "123.456789 GNOT",
	}
	for in, want := range cases {
		if got := FormatGNOT(in); got != want {
			t.Fatalf("FormatGNOT(%d) want %q, got %q", in, want, got)
		}
	}
}

func TestGetMissing(t *testing.T) {
	b := NewBoard()
	if _, err := b.Get(0); err != ErrQuestNotFound {
		t.Fatalf("Get(0): want ErrQuestNotFound, got %v", err)
	}
	if _, err := b.Get(1); err != ErrQuestNotFound {
		t.Fatalf("Get(1) on empty board: want ErrQuestNotFound, got %v", err)
	}
}

func TestEscapeInline(t *testing.T) {
	if got := EscapeInline("a|b[c](d) `e` <f>"); got != "a\\|b\\[c\\](d) \\`e\\` &lt;f>" {
		t.Fatalf("EscapeInline = %q", got)
	}
	if got := EscapeInline("line1\nline2"); got != "line1 line2" {
		t.Fatalf("newline not folded: %q", got)
	}
	if got := EscapeInline("back\\slash"); got != "back\\\\slash" {
		t.Fatalf("backslash not escaped: %q", got)
	}
}

func TestEscapeBlock(t *testing.T) {
	in := "# Heading\n> quote\n- list\nplain | pipe"
	got := EscapeBlock(in)
	if !strings.HasPrefix(got, "\\# Heading") {
		t.Fatalf("heading marker not escaped: %q", got)
	}
	if !strings.Contains(got, "\\> quote") || !strings.Contains(got, "\\- list") {
		t.Fatalf("block markers not escaped: %q", got)
	}
	if !strings.Contains(got, "plain \\| pipe") {
		t.Fatalf("pipe not escaped: %q", got)
	}
}
