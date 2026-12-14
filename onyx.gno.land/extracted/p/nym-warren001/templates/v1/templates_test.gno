package templates

import (
	"strings"
	"testing"
	"unicode"

	"gno.land/p/nym-warren001/kit/v1"
)

func TestWalkMovesOnlyThroughExits(t *testing.T) {
	s := newSim(t, walker{}, "north", "trapdoor")
	if r, _ := s.do(alice, "go north"); r.Move != "north" || len(r.Lines) != 0 {
		t.Fatalf("go north: %+v", r)
	}
	if r, _ := s.do(alice, "go trapdoor"); r.Move != "trapdoor" {
		t.Fatalf("go trapdoor: %+v", r)
	}
	for _, line := range []string{
		"go south",            // not an exit
		"go",                  // nowhere
		"go through trapdoor", // the target is the first word, as for every gate
		"north",               // the grammar turns this into "go north"; a bare word is no verb
		"look north",          // other verbs
		"take north",
		"open trapdoor",
	} {
		s.pass(alice, line)
	}
}

func TestFlagKey(t *testing.T) {
	cases := []struct{ prefix, name, want string }{
		{"door-", "north", "door-north"},
		{"loot-", "Old Chest", "loot-old-chest"},
		{"talk-", "the Warden", "talk-warden"},
		{"talk-", "Mrs. O'Leary", "talk-mrs-oleary"},
		{"lock-", "brass_dial", "lock-brass-dial"},
		{"riddle-", "", "riddle"},
		{"riddle-", "!!!", "riddle"},
		{"loot-", "--chest--", "loot-chest"},
	}
	for _, c := range cases {
		if got := flagKey(c.prefix, c.name); got != c.want {
			t.Errorf("flagKey(%q, %q) = %q, want %q", c.prefix, c.name, got, c.want)
		}
	}
	// Whatever the name, the key is a valid flag key.
	odd := []string{
		"Ünïcödé", "../../etc", "a\x00b", "   ", "x=y", "DOOR", "日本語の扉",
		strings.Repeat("z", 200), "observatory telescope", "observatory telescopes",
	}
	seen := map[string]string{}
	for _, name := range odd {
		k := flagKey("riddle-", name)
		if !kit.IsWord(k, kit.MaxFlagKey) {
			t.Errorf("flagKey(%q) = %q is not a valid flag key", name, k)
		}
		if prev, dup := seen[k]; dup && !same(words(prev), words(name)) {
			t.Errorf("flagKey(%q) and flagKey(%q) collide: %q", prev, name, k)
		}
		seen[k] = name
	}
	// Names in other scripts get keys of their own.
	if k := flagKey("talk-", "日本語の扉"); k == "talk" || !strings.HasPrefix(k, "talk-") || len(k) != len("talk-")+4 {
		t.Fatalf("non-ASCII key: %q", k)
	}
	// Long names that share a beginning stay apart.
	a, b := flagKey("lock-", "observatory telescope"), flagKey("lock-", "observatory telescopes")
	if a == b || len(a) != kit.MaxFlagKey || !strings.HasPrefix(a, "lock-observ") {
		t.Fatalf("long keys: %q %q", a, b)
	}
}

func TestWords(t *testing.T) {
	cases := map[string]string{
		"A Shadow!":             "shadow",
		"It's an echo":          "its echo",
		"  The   END.  ":        "end",
		"“Fire”":                "fire",
		"well-known":            "well known",
		"café—au lait":          "café au lait",
		"the":                   "",
		"Rock, paper; scissors": "rock paper scissors",
		"O’Brien":               "obrien",
		"日本\u3000語":             "日本 語", // the grammar splits on every Unicode space
		"tick\u2009tock":        "tick tock",
		"one\u00a0two":          "one two",
	}
	for in, want := range cases {
		if got := strings.Join(words(in), " "); got != want {
			t.Errorf("words(%q) = %q, want %q", in, got, want)
		}
		if got := strings.Join(phrase(strings.Fields(strings.ToLower(in))), " "); got != want {
			t.Errorf("phrase(%q) = %q, want %q", in, got, want)
		}
	}
}

// TestWideSpaces pins wideMarks to Unicode's White_Space set, on which the
// grammar splits arguments: every non-ASCII space must separate words.
func TestWideSpaces(t *testing.T) {
	for _, rg := range unicode.White_Space.R16 {
		for r := rune(rg.Lo); r <= rune(rg.Hi); r += rune(rg.Stride) {
			if r > 0x7f && !strings.ContainsRune(wideMarks, r) {
				t.Errorf("wideMarks lacks the space U+%04X", r)
			}
		}
	}
	if len(unicode.White_Space.R32) != 0 {
		t.Error("White_Space grew spaces beyond the BMP; check wideMarks")
	}
}

// TestClean pins the fast path of clean to kit.Clean, which it stands in for.
func TestClean(t *testing.T) {
	for _, s := range []string{
		"", "plain text", " lead", "trail ", "\ttab", "del\x7f", "nl\nnl", "café", "‮evil",
		strings.Repeat("x", 31), strings.Repeat("x", 32), strings.Repeat("x", 33), strings.Repeat("é", 20),
		"~!@#$%^&*()_+{}|:<>?", "  ",
	} {
		if got, want := clean(s, kit.MaxItemName), kit.Clean(s, kit.MaxItemName); got != want {
			t.Errorf("clean(%q) = %q, kit.Clean gives %q", s, got, want)
		}
	}
}

func TestRefers(t *testing.T) {
	args := []string{"to", "old", "sage"}
	if !refers(args, "the Old Sage") || !refers(args, "", "sage") || refers(args, "Warden") || refers(args) {
		t.Fatal("refers")
	}
	if !refers([]string{"o'leary"}, "Mrs. O'Leary") || !refers([]string{"oleary"}, "Mrs. O'Leary") ||
		!refers([]string{"well-known"}, "the Well-Known") || !refers([]string{"known"}, "the Well-Known") {
		t.Fatal("refers must match both the grammar's and words' form of a name")
	}
	if lastToken("Mrs. O'Leary!?") != "o'leary" || lastToken("...") != "" || lastToken("Sage") != "sage" {
		t.Fatal("lastToken")
	}
	if !same(phrase([]string{"the", "o'leary", "x"}), []string{"oleary", "x"}) || same([]string{"a"}, []string{"a", "b"}) {
		t.Fatal("phrase/same")
	}
}

func TestPhrases(t *testing.T) {
	if theList([]string{"a"}) != "the a" ||
		theList([]string{"a", "b"}) != "the a and the b" ||
		theList([]string{"a", "b", "c"}) != "the a, the b and the c" {
		t.Fatal("theList")
	}
	if an("lens") != "a lens" || an("orb") != "an orb" {
		t.Fatal("an")
	}
	if sentence("the Warden") != "The Warden" || sentence("Élan") != "Élan" || sentence("") != "" {
		t.Fatal("sentence")
	}
}

func TestReward(t *testing.T) {
	if _, ok := reward(kit.Grant{}, "Riddle", "x"); ok {
		t.Fatal("a zero Grant is no reward")
	}
	g, ok := reward(kit.Grant{Kind: "map", Name: "  ", Note: "line\none" + strings.Repeat("!", 200)}, "Riddle", "x")
	if !ok || g.Name != "map" || g.Note != kit.Clean(g.Note, kit.MaxItemNote) || strings.Contains(g.Note, "\n") {
		t.Fatalf("reward: %+v", g)
	}
	if msg := kit.Validate(kit.Reply{}.Give(g.Kind, g.Name, g.Note), kit.Ctx{}); msg != "" {
		t.Fatal(msg)
	}
	panics(t, `templates: Riddle "x": item kind "Silver Feather"`, func() {
		reward(kit.Grant{Kind: "Silver Feather"}, "Riddle", "x")
	})
}
