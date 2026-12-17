package checker

import (
	"strings"
	"testing"
)

func TestUnknownRealmIsGrey(t *testing.T) {
	if Verdict("gno.land/r/nobody/dao") != "grey" {
		t.Fatalf("unknown realm must be grey")
	}
	if !strings.Contains(Render("check/gno.land/r/nobody/dao"), "[!NOTE] GREY") {
		t.Fatalf("check page must say GREY for unknown realm")
	}
	if !strings.Contains(Render("json/gno.land/r/nobody/dao"), "\"grey\"") {
		t.Fatalf("json must say grey for unknown realm")
	}
	if Render("json") != "[]" {
		t.Fatalf("empty list must be [], got %s", Render("json"))
	}
	if !strings.Contains(Render(""), "Auditors read the code") {
		t.Fatalf("home page missing pitch")
	}
}

func TestCleanName(t *testing.T) {
	if got := cleanName("Open DAO"); got != "Open DAO" {
		t.Fatalf("got %q", got)
	}
	if got := cleanName("[x](javascript:alert)**"); got != "xjavascriptalert" {
		t.Fatalf("markdown must be dropped, got %q", got)
	}
}

func TestWhatIfForm(t *testing.T) {
	if !strings.Contains(Render("whatif?dao=gno.land/r/nobody/dao&from=a&to=b"), "GREY") {
		t.Fatalf("what-if on an unknown realm must say GREY")
	}
	if !strings.Contains(Render("whatif?dao=&from=a"), "Fill in") {
		t.Fatalf("an empty form must ask to fill in")
	}
}
