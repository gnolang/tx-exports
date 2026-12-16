package hearthcore

import (
	"strings"
	"testing"
)

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	fn()
}

func TestSanitizeCollapsesWhitespace(t *testing.T) {
	got := SanitizeText("  hello\n\n# FAKE ADMIN\t world  ", 280)
	if got != "hello # FAKE ADMIN world" {
		t.Fatalf("got %q", got)
	}
	if strings.Contains(got, "\n") {
		t.Fatalf("newline survived: %q", got)
	}
}

func TestSanitizeRejectsControlChars(t *testing.T) {
	mustPanic(t, "nul", func() { SanitizeText("a\x00b", 280) })
	mustPanic(t, "bell", func() { SanitizeText("a\x07b", 280) })
}

func TestSanitizeRejectsEmptyAndLong(t *testing.T) {
	mustPanic(t, "empty", func() { SanitizeText("   \n\t ", 280) })
	mustPanic(t, "long", func() { SanitizeText(strings.Repeat("x", 281), 280) })
}

func TestEscapeForRenderNeutralizesMarkdown(t *testing.T) {
	got := EscapeForRender("[Claim GNOT](https://evil.example) # head")
	if strings.Contains(got, "[Claim GNOT](") {
		t.Fatalf("markdown link survived escaping: %q", got)
	}
}

func TestComputeStreak(t *testing.T) {
	if s, dup := ComputeStreak(0, 100, 0); s != 1 || dup {
		t.Fatalf("first: %d %v", s, dup)
	}
	if s, dup := ComputeStreak(100, 100, 3); s != 3 || !dup {
		t.Fatalf("duplicate: %d %v", s, dup)
	}
	if s, dup := ComputeStreak(100, 101, 3); s != 4 || dup {
		t.Fatalf("consecutive: %d %v", s, dup)
	}
	if s, dup := ComputeStreak(100, 103, 3); s != 1 || dup {
		t.Fatalf("gap: %d %v", s, dup)
	}
}

func TestRankTitleAndPadAndFormat(t *testing.T) {
	if RankTitle(0, 0, 0) != "Wanderer" {
		t.Fatal("wanderer")
	}
	if RankTitle(30, 10, 20) != "Tavern Keeper" {
		t.Fatal("keeper")
	}
	if PadID(1) != "0000000001" || PadID(12345678901) != "12345678901" {
		t.Fatal("pad")
	}
	if FormatUTC(0) != "1970-01-01 00:00 UTC" {
		t.Fatalf("format: %s", FormatUTC(0))
	}
	if !ValidCategory("QUEST") || ValidCategory("SPAM") {
		t.Fatal("category")
	}
}
