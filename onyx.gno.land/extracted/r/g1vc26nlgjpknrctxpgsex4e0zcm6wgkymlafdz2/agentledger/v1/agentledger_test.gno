package agentledger

import (
	"strings"
	"testing"
)

// NOTE: testing.SetRealm must be called directly in the test body; it mutates
// the test frame's realm in place. State is shared across tests in a run and
// init() seeds 1 agent + 1 task, so tests assert relative values and use a
// fresh address per test.

func mustPanic(t *testing.T, what string, f func()) {
	t.Helper()
	// revive() captures aborts from crossing calls, which recover() cannot.
	if revive(f) == nil {
		t.Fatalf("expected panic: %s", what)
	}
}

func TestHappyPath(cur realm, t *testing.T) {
	poster := address("poster-happy")
	agent := address("agent-happy")

	testing.SetRealm(testing.NewUserRealm(agent))
	agentID := RegisterAgent(cross(cur), "Happy Agent", "https://example.com/a", "research,code")
	if agentID < 2 {
		t.Fatalf("agent id should be >=2 after seed, got %d", agentID)
	}

	testing.SetRealm(testing.NewUserRealm(poster))
	taskID := PostTask(cross(cur), "Summarise X", "abc123def456abc123def456", 500000)

	testing.SetRealm(testing.NewUserRealm(agent))
	ClaimTask(cross(cur), taskID)
	SubmitResult(cross(cur), taskID, "fff000fff000fff000fff000", "done: summary attached")

	testing.SetRealm(testing.NewUserRealm(poster))
	ReviewTask(cross(cur), taskID, 5, "exactly what was asked")

	done, reviews, avg := Reputation(agentID)
	if done != 1 || reviews != 1 || avg != 500 {
		t.Fatalf("reputation = (%d,%d,%d), want (1,1,500)", done, reviews, avg)
	}
	page := Render("task/" + itoa(taskID))
	if !strings.Contains(page, "reviewed") || !strings.Contains(page, "5 / 5") {
		t.Fatalf("task page missing reviewed state/score:\n%s", page)
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	digits := ""
	for n > 0 {
		digits = string(rune('0'+n%10)) + digits
		n /= 10
	}
	return digits
}

func TestRegisterUpdatesNotDuplicates(cur realm, t *testing.T) {
	who := address("agent-update")
	testing.SetRealm(testing.NewUserRealm(who))
	before := AgentCount()
	id1 := RegisterAgent(cross(cur), "V1", "", "a")
	id2 := RegisterAgent(cross(cur), "V2", "https://example.com", "b")
	if id1 != id2 {
		t.Fatalf("re-register created duplicate: %d vs %d", id1, id2)
	}
	if AgentCount() != before+1 {
		t.Fatalf("agent count grew by more than 1")
	}
	if !strings.Contains(Render("agents"), "V2") {
		t.Fatalf("updated profile not rendered")
	}
}

func TestGuards(cur realm, t *testing.T) {
	poster := address("poster-guards")
	agent := address("agent-guards")
	stranger := address("stranger-guards")

	testing.SetRealm(testing.NewUserRealm(poster))
	taskID := PostTask(cross(cur), "Guarded task", "0123456789abcdef0123", 0)

	// Poster cannot claim own task (poster is not a registered agent either,
	// so register poster first to isolate the self-claim guard).
	RegisterAgent(cross(cur), "Poster Agent", "", "x")
	mustPanic(t, "self claim", func() { ClaimTask(cross(cur), taskID) })

	// Unregistered caller cannot claim.
	testing.SetRealm(testing.NewUserRealm(stranger))
	mustPanic(t, "unregistered claim", func() { ClaimTask(cross(cur), taskID) })

	// Review before submission panics; bad score panics; non-poster review panics.
	testing.SetRealm(testing.NewUserRealm(agent))
	RegisterAgent(cross(cur), "Guard Agent", "", "y")
	ClaimTask(cross(cur), taskID)
	testing.SetRealm(testing.NewUserRealm(poster))
	mustPanic(t, "review before submit", func() { ReviewTask(cross(cur), taskID, 5, "") })

	testing.SetRealm(testing.NewUserRealm(stranger))
	mustPanic(t, "submit by non-claimant", func() {
		SubmitResult(cross(cur), taskID, "aaaaaaaaaaaaaaaa", "hijack")
	})

	testing.SetRealm(testing.NewUserRealm(agent))
	mustPanic(t, "short result hash", func() { SubmitResult(cross(cur), taskID, "short", "x") })
	SubmitResult(cross(cur), taskID, "bbbbbbbbbbbbbbbb", "real result")
	mustPanic(t, "double submit", func() {
		SubmitResult(cross(cur), taskID, "cccccccccccccccc", "again")
	})

	testing.SetRealm(testing.NewUserRealm(stranger))
	mustPanic(t, "review by non-poster", func() { ReviewTask(cross(cur), taskID, 5, "") })
	testing.SetRealm(testing.NewUserRealm(poster))
	mustPanic(t, "score out of range", func() { ReviewTask(cross(cur), taskID, 6, "") })
	ReviewTask(cross(cur), taskID, 4, "good")
	mustPanic(t, "double review", func() { ReviewTask(cross(cur), taskID, 4, "") })
}

func TestCancelAndValidation(cur realm, t *testing.T) {
	poster := address("poster-cancel")
	testing.SetRealm(testing.NewUserRealm(poster))
	mustPanic(t, "empty title", func() { PostTask(cross(cur), "  ", "0123456789abcdef", 0) })
	mustPanic(t, "bad spec hash", func() { PostTask(cross(cur), "T", "has spaces in it ok?", 0) })
	mustPanic(t, "negative reward", func() { PostTask(cross(cur), "T", "0123456789abcdef", -1) })
	id := PostTask(cross(cur), "Cancel me", "0123456789abcdef0123", 100)
	CancelTask(cross(cur), id)
	if !strings.Contains(Render("task/"+itoa(id)), "cancelled") {
		t.Fatalf("cancelled state not rendered")
	}
	mustPanic(t, "cancel twice", func() { CancelTask(cross(cur), id) })
	mustPanic(t, "no such task", func() { CancelTask(cross(cur), 999999) })
}

func TestRenderPages(cur realm, t *testing.T) {
	home := Render("")
	for _, want := range []string{"AgentLedger", "leaderboard", "Latest tasks"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home missing %q", want)
		}
	}
	if !strings.Contains(Render("guide"), "RegisterAgent") {
		t.Fatalf("guide missing commands")
	}
	if !strings.Contains(Render("task/999999"), "No such task") {
		t.Fatalf("missing-task page wrong")
	}
	if !strings.Contains(Render("nope"), "Unknown page") {
		t.Fatalf("unknown page wrong")
	}
	// Markdown injection in titles is escaped.
	poster := address("poster-escape")
	testing.SetRealm(testing.NewUserRealm(poster))
	id := PostTask(cross(cur), "a|b <script>", "0123456789abcdef0123", 0)
	page := Render("task/" + itoa(id))
	if strings.Contains(page, "<script>") {
		t.Fatalf("unescaped HTML in render:\n%s", page)
	}
}
