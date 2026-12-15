package samego

import (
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
	if out := Render("diff"); strings.Contains(out, "| same |") {
		t.Errorf("diff page should list only differences")
	}
}
