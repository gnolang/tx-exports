package tavern

import (
	"strings"
	"testing"
)

func TestStatusString(t *testing.T) {
	if StatusOpen.String() != "Open" || StatusClaimed.String() != "Claimed" {
		t.Fatalf("status strings wrong")
	}
	if StatusSubmitted.String() != "Submitted" || StatusDisputed.String() != "Disputed" {
		t.Fatalf("status strings wrong")
	}
	if StatusResolved.String() != "Resolved" || StatusRefunded.String() != "Refunded" {
		t.Fatalf("status strings wrong")
	}
	if StatusCancelled.String() != "Cancelled" {
		t.Fatalf("status strings wrong")
	}
	if Status(99).String() != "Unknown" {
		t.Fatalf("unknown status should be Unknown")
	}
}

func TestIsTerminal(t *testing.T) {
	if StatusOpen.IsTerminal() || StatusClaimed.IsTerminal() {
		t.Fatalf("open/claimed must not be terminal")
	}
	if StatusSubmitted.IsTerminal() || StatusDisputed.IsTerminal() {
		t.Fatalf("submitted/disputed must not be terminal")
	}
	if !StatusResolved.IsTerminal() || !StatusRefunded.IsTerminal() || !StatusCancelled.IsTerminal() {
		t.Fatalf("resolved/refunded/cancelled must be terminal")
	}
}

func TestValidateQuestInput(t *testing.T) {
	if ValidateQuestInput("Title", "Desc", 24) != "" {
		t.Fatalf("valid input rejected")
	}
	if ValidateQuestInput("", "D", 24) == "" {
		t.Fatalf("empty title accepted")
	}
	if ValidateQuestInput("   ", "D", 24) == "" {
		t.Fatalf("blank title accepted")
	}
	if ValidateQuestInput(strings.Repeat("x", 101), "D", 24) == "" {
		t.Fatalf("101-char title accepted")
	}
	if ValidateQuestInput("T", strings.Repeat("x", 1001), 24) == "" {
		t.Fatalf("1001-char desc accepted")
	}
	if ValidateQuestInput("T", "D", 0) == "" {
		t.Fatalf("0h deadline accepted")
	}
	if ValidateQuestInput("T", "D", 721) == "" {
		t.Fatalf("721h deadline accepted")
	}
	if ValidateQuestInput("T", "D", 720) != "" {
		t.Fatalf("720h deadline rejected")
	}
}

func TestValidateProof(t *testing.T) {
	if ValidateProof("https://example.com/done") != "" {
		t.Fatalf("valid proof rejected")
	}
	if ValidateProof("  ") == "" {
		t.Fatalf("blank proof accepted")
	}
	if ValidateProof(strings.Repeat("x", 501)) == "" {
		t.Fatalf("501-char proof accepted")
	}
}

func TestEscapeInline(t *testing.T) {
	in := "# Title [link](http://x) *bold* | table `code`"
	out := EscapeInline(in)
	if strings.Contains(out, "[link](http://x)") {
		t.Fatalf("link not escaped: %q", out)
	}
	if !strings.Contains(out, "\\# Title") {
		t.Fatalf("heading not escaped: %q", out)
	}
	if !strings.Contains(out, "\\*bold\\*") {
		t.Fatalf("bold not escaped: %q", out)
	}
	if strings.Contains(EscapeInline("a\nb\rc"), "\n") || strings.Contains(EscapeInline("a\nb\rc"), "\r") {
		t.Fatalf("newlines must become spaces")
	}
	if EscapeInline("plain text") != "plain text" {
		t.Fatalf("plain text must be unchanged")
	}
}

func TestShortAddr(t *testing.T) {
	if ShortAddr("") != "-" {
		t.Fatalf("empty addr should be -")
	}
	a := address("g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk")
	if ShortAddr(a) != "g12nvd...nngk" {
		t.Fatalf("unexpected short addr %q", ShortAddr(a))
	}
}
