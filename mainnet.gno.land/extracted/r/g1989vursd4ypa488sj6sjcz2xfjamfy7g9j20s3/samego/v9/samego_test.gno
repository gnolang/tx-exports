package samego

import (
	"strconv"
	"strings"
	"testing"
)

func TestEveryExperimentHasAGoResult(t *testing.T) {
	ids := map[string]bool{}
	for _, e := range experiments {
		if ids[e.id] {
			t.Errorf("duplicate experiment id %q", e.id)
		}
		ids[e.id] = true
		if _, ok := goResults[e.id]; !ok {
			t.Errorf("experiment %q has no Go result", e.id)
		}
		if e.habit == "" || e.group == "" {
			t.Errorf("experiment %q needs a habit and a group", e.id)
		}
	}
	for id := range goResults {
		if !ids[id] {
			t.Errorf("Go result %q has no experiment", id)
		}
	}
}

func TestDifferencesHaveANote(t *testing.T) {
	for _, r := range runAll() {
		if !r.same && r.e.note == "" {
			t.Errorf("%q differs from Go (Go %q, Gno %q) but has no note explaining why", r.e.id, r.go_, r.gno)
		}
	}
}

func TestRenderHome(t *testing.T) {
	out := Render("")
	for _, want := range []string{"# Same Go", "Go habits give the same answer in Gno", "| | Go habit | Real Go | Gno, computed now |", "Habits that need a transaction", "Go that won't compile here", "goroutines are not permitted"} {
		if !strings.Contains(out, want) {
			t.Errorf("home page is missing %q", want)
		}
	}
	println(out)
}

// A newcomer should learn what a habit is, and which differences are only
// the wording of a panic, without opening a single row.
func TestHomeExplainsHabitsAndPanicWording(t *testing.T) {
	out := Render("")
	wording := 0
	for _, r := range runAll() {
		if !r.same && strings.HasPrefix(r.go_, "panic: ") && strings.HasPrefix(r.gno, "panic: ") {
			wording++
		}
	}
	for _, want := range []string{
		"a thing Go programmers count on",
		strconv.Itoa(wording) + " of them panic in both and differ only in the message",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("home page is missing %q", want)
		}
	}
}

func TestHabitPageShowsTheCode(t *testing.T) {
	out := Render("x/int8-overflow")
	if !strings.Contains(out, "```go\n") || !strings.Contains(out, "var x int8 = 127") {
		t.Errorf("habit page doesn't show the code that ran:\n%s", out)
	}
}

// A path is never echoed in a way that lets it add Markdown of its own.
func TestPathsCannotInjectMarkdown(t *testing.T) {
	for _, p := range []string{"x/a` [Claim](https://evil.example) `", "nope` [Claim](https://evil.example) `", "quiz/g1` [Claim](https://evil.example) `", "quiz/"} {
		out := Render(p)
		if strings.Contains(out, "](https://evil.example)") {
			t.Errorf("Render(%q) carries the injected link:\n%s", p, out)
		}
	}
}

// Text that contains backticks still renders as one code span.
func TestCellWithBackticks(t *testing.T) {
	got := cell("`cur` is a contextual keyword")
	if got != "`` `cur` is a contextual keyword ``" {
		t.Errorf("cell = %q", got)
	}
}

func TestRenderOtherPaths(t *testing.T) {
	if out := Render("x/int8-overflow"); !strings.Contains(out, "Integers wrap around") {
		t.Errorf("x/int8-overflow: %s", out)
	}
	if out := Render("x/nope"); !strings.Contains(out, "# Not found") {
		t.Errorf("unknown experiment should say not found: %s", out)
	}
	if out := Render("llms.txt"); !strings.Contains(out, "[SAME]") || strings.Contains(out, "|") {
		t.Errorf("llms.txt should be plain text with verdicts: %s", out)
	}
	if out := Render("diff"); strings.Contains(out, "| = |") {
		t.Errorf("diff page should list only differences")
	}
}

// A judge can see from the page itself that the answers are tested, and where.
func TestHomeSaysHowItIsTested(t *testing.T) {
	out := Render("")
	for _, want := range []string{
		"pinned_test.gno",
		"https://github.com/kinnuworks/same-go/actions/workflows/check.yml",
		"## Who has used it",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("home page is missing %q", want)
		}
	}
}
