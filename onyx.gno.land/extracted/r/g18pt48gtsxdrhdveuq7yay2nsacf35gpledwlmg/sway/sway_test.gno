package sway

import (
	"strings"
	"testing"
)

func TestUnknownRealmIsGrey(t *testing.T) {
	if Verdict("gno.land/r/nobody/dao") != "grey" {
		t.Fatalf("unknown realm must be grey")
	}
	if !strings.Contains(Render("check/gno.land/r/nobody/dao"), "**GREY**") {
		t.Fatalf("check page must say GREY for unknown realm")
	}
	if !strings.Contains(Render("json/gno.land/r/nobody/dao"), "\"grey\"") {
		t.Fatalf("json must say grey for unknown realm")
	}
	if !strings.Contains(Render(""), "Auditors read the code") {
		t.Fatalf("home page missing pitch")
	}
}
