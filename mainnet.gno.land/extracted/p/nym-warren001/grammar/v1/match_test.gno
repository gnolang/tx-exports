package grammar

import (
	"strings"
	"testing"
)

// argsOf parses a command and returns its Args, the way the world builds
// ctx.Args before asking whether a command names a thing.
func argsOf(command string) []string { return Parse(command).Args }

func TestMentions(t *testing.T) {
	cases := []struct {
		command, name, kind string
		want                bool
	}{
		// The examples of the design doc.
		{"use brass key", "brass key", "key", true},
		{"unlock door with key", "brass key", "key", true},
		{"unlock door key", "brass key", "key", false},

		// The noun may come first, after a stopword, or after a name word.
		{"take key", "brass key", "", true},
		{"take the key", "brass key", "", true},
		{"take brass key", "brass key", "", true},
		{"take shiny brass key", "brass key", "", true},
		{"take key brass", "brass key", "", true},
		{"take rusty key", "brass key", "", false},
		{"take door key", "brass key", "", false},
		{"give key to bob", "brass key", "", true},
		{"tie rope to key", "brass key", "", true}, // "key" not first: "to" itself must count
		{"tie rope key", "brass key", "", false},
		{"give bob my key", "brass key", "", true},
		{"give bob your key", "brass key", "", true},
		{"put coin and key", "brass key", "", true},
		{"look at key", "brass key", "", true},
		{"look under key", "brass key", "", true},
		{"put lens on key", "brass key", "", true},
		{"put lens onto key", "brass key", "", true},
		{"put lens in key", "brass key", "", true},
		{"put lens into key", "brass key", "", true},
		{"take lens from key", "brass key", "", true},
		{"unlock chest with the brass key.", "brass key", "", true},

		// The kind obeys the same rule as the noun.
		{"take tool", "brass key", "tool", true},
		{"unlock door with tool", "brass key", "tool", true},
		{"unlock door tool", "brass key", "tool", false},
		{"take brass tool", "brass key", "tool", true},
		{"take TOOL", "brass key", "Tool", true},

		// Only the last word of the name is its noun.
		{"take brass", "brass key", "", false},
		{"take brass", "brass key", "brass", true},

		// The whole name, consecutive, always counts.
		{"take old map of the realm", "old map of the realm", "", true},
		{"read map of realm", "old map of the realm", "", true},
		{"read map", "old map of the realm", "", false},
		{"read map", "old map of the realm", "map", true},
		{"unlock door key", "door key", "", true},
		{"unlock iron door key", "door key", "", true},

		// A one-word name is its own whole name: it matches anywhere.
		{"unlock door key", "key", "", true},
		{"pull red lever", "lever", "", true},
		{"pull red lever", "red lever", "", true},
		{"pull blue lever", "red lever", "", false},

		// Names are read like commands: case, articles, punctuation.
		{"take duke's ring", "The Duke's Ring.", "", true},
		{"pet mr pickles", "Mr. Pickles", "", true},
		{"take sword", "Rusty SWORD", "", true},
		{"take épée", "ÉPÉE", "", true},
		{"talk to warden", "the Warden", "", true},

		// Words must match whole, never as prefixes or substrings.
		{"take keys", "brass key", "key", false},
		{"take ke", "brass key", "key", false},
		{"take brasskey", "brass key", "", false},

		// Nothing to match.
		{"", "brass key", "key", false},
		{"look", "brass key", "key", false},
		{"take key", "", "", false},
		{"take key", "the", "", false},
		{"take key", "...", "", false},
		{"take key", "", "key", true},
		{"unlock door key", "", "key", false},
	}
	for _, c := range cases {
		if got := Mentions(argsOf(c.command), c.name, c.kind); got != c.want {
			t.Errorf("Mentions(%q, %q, %q) = %v, want %v", c.command, c.name, c.kind, got, c.want)
		}
	}
}

func TestMentionsRawArgs(t *testing.T) {
	// Mentions trusts args to be normalized (it is given ctx.Args); empty
	// words never match an empty noun or kind.
	if Mentions([]string{"", ""}, "", "") || Mentions([]string{""}, "...", "") {
		t.Error("empty args matched an empty name")
	}
	if Mentions(nil, "key", "key") {
		t.Error("nil args matched")
	}
	if !Mentions([]string{"brass", "key"}, "brass key", "") {
		t.Error("plain args")
	}
}

func TestMatch(t *testing.T) {
	names := []string{"brass key", "iron key", "old map", "silver feather"}
	kinds := []string{"key", "key", "map", "feather"}
	cases := []struct {
		command string
		idx     int
		amb     string // indices joined by spaces
	}{
		{"take brass key", 0, ""},
		{"take iron key", 1, ""},
		{"take key", 0, "0 1"},
		{"unlock door with key", 0, "0 1"},
		{"take map", 2, ""},
		{"take feather", 3, ""},
		{"take feather and map", 2, "2 3"},
		{"take key and map", 0, "0 1 2"},
		{"take rusty key", -1, ""},
		{"take lamp", -1, ""},
		{"", -1, ""},
	}
	for _, c := range cases {
		idx, amb := Match(argsOf(c.command), names, kinds)
		if idx != c.idx || joinInts(amb) != c.amb {
			t.Errorf("Match(%q) = %d, [%s]; want %d, [%s]", c.command, idx, joinInts(amb), c.idx, c.amb)
		}
		if c.amb == "" && amb != nil {
			t.Errorf("Match(%q): ambiguous = %v, want nil", c.command, amb)
		}
	}
}

func TestMatchKinds(t *testing.T) {
	// kinds may be shorter than names (or nil): the rest have no kind.
	names := []string{"brass key", "red lever", "chest"}
	if idx, amb := Match(argsOf("pull handle"), names, []string{"key", "handle"}); idx != 1 || amb != nil {
		t.Errorf("short kinds: %d %v", idx, amb)
	}
	if idx, amb := Match(argsOf("open chest"), names, nil); idx != 2 || amb != nil {
		t.Errorf("nil kinds: %d %v", idx, amb)
	}
	// Extra kinds are ignored.
	if idx, _ := Match(argsOf("take ghost"), names, []string{"", "", "", "ghost"}); idx != -1 {
		t.Errorf("extra kinds matched: %d", idx)
	}
	// Duplicate things are ambiguous, in order.
	dup := []string{"coin", "coin", "coin"}
	if idx, amb := Match(argsOf("take coin"), dup, nil); idx != 0 || joinInts(amb) != "0 1 2" {
		t.Errorf("duplicates: %d %v", idx, amb)
	}
	if idx, amb := Match(argsOf("take coin"), nil, nil); idx != -1 || amb != nil {
		t.Errorf("no names: %d %v", idx, amb)
	}
}

// mentionsRef is the rule of Mentions written plainly, without its fast
// path, to check that the fast path never changes an answer.
func mentionsRef(args []string, name, kind string) bool {
	nw := lex.words(name)
	kind = strings.ToLower(kind)
	for p, a := range args {
		if a == "" || (len(nw) == 0 || a != nw[len(nw)-1]) && a != kind {
			continue
		}
		if p == 0 || isStopword(args[p-1]) || has(nw, args[p-1]) {
			return true
		}
	}
	return hasRun(args, nw)
}

func TestMentionsFastPath(t *testing.T) {
	names := []string{
		"brass key", "Brass KEY.", "key ...", "key ?!", "the", "a key the", "Lord of the",
		"épée", "rusty épée", "key\u00a0ring", "ring\u00a0", " key ", "\tkey\t", "key\x00",
		"", "...", "mr. pickles", "door key", "key", "\xffkey", "brass \xffkey",
	}
	commands := []string{
		"take key", "unlock door key", "use brass key", "take ring", "take épée",
		"take rusty épée", "take the", "read lord of", "pet pickles", "take key ring",
		"take \xffkey", "", "x",
	}
	for _, name := range names {
		for _, cmd := range commands {
			args := argsOf(cmd)
			for _, kind := range []string{"", "key", "KEY", "ring", "épée"} {
				if got, want := Mentions(args, name, kind), mentionsRef(args, name, kind); got != want {
					t.Errorf("Mentions(%q, %q, %q) = %v, plain rule says %v", cmd, name, kind, got, want)
				}
			}
		}
	}
}

func joinInts(xs []int) string {
	var b strings.Builder
	for i, x := range xs {
		if i > 0 {
			b.WriteByte(' ')
		}
		b.WriteString(string(rune('0' + x)))
	}
	return b.String()
}
