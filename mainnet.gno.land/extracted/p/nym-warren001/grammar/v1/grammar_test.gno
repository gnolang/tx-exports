package grammar

import (
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nym-warren001/kit/v1"
)

// parseCase is one row of a Parse table. args is the expected Args joined
// by single spaces ("" for none); Args never hold spaces, so this is exact.
type parseCase struct {
	in, verb, args, text string
}

func runParse(t *testing.T, cases []parseCase) {
	t.Helper()
	for _, c := range cases {
		got := Parse(c.in)
		if got.Verb != c.verb || strings.Join(got.Args, " ") != c.args || got.Text != c.text {
			t.Errorf("Parse(%q) = {Verb: %q, Args: %q, Text: %q}, want {%q, %q, %q}",
				c.in, got.Verb, strings.Join(got.Args, " "), got.Text, c.verb, c.args, c.text)
		}
		checkInvariants(t, c.in, got)
	}
}

// checkInvariants holds for every Cmd, whatever the input.
func checkInvariants(t *testing.T, in string, c Cmd) {
	t.Helper()
	if len(c.Raw) > MaxRaw || !utf8.ValidString(c.Raw) || kit.Clean(c.Raw, MaxRaw) != c.Raw {
		t.Errorf("Parse(%q): Raw %q is not clean", in, c.Raw)
	}
	if len(c.Text) > maxText || kit.Clean(c.Text, maxText) != c.Text {
		t.Errorf("Parse(%q): Text %q is not clean", in, c.Text)
	}
	if c.Text != "" && c.Verb != "say" && c.Verb != "emote" {
		t.Errorf("Parse(%q): Text set for verb %q", in, c.Verb)
	}
	if c.Verb == "" && (len(c.Args) > 0 || c.Text != "") {
		t.Errorf("Parse(%q): empty verb with args or text", in)
	}
	if c.Verb != strings.ToLower(c.Verb) || strings.IndexFunc(c.Verb, unicode.IsSpace) >= 0 {
		t.Errorf("Parse(%q): bad verb %q", in, c.Verb)
	}
	for _, a := range c.Args {
		if a == "" || a != strings.ToLower(a) || strings.IndexFunc(a, unicode.IsSpace) >= 0 ||
			strings.TrimRight(a, ".,!?;:") != a || lex.isArticle(a) {
			t.Errorf("Parse(%q): bad arg %q", in, a)
		}
	}
}

func TestParseEmpty(t *testing.T) {
	for _, in := range []string{"", " ", "   \t  ", "\n", "\x00\x01\x1f\x7f", "\u202e\u2066\ufeff", "\u00a0"} {
		if c := Parse(in); c.Verb != "" || c.Args != nil || c.Raw != "" || c.Text != "" {
			t.Errorf("Parse(%q) = %+v, want the zero Cmd", in, c)
		}
	}
	// Input that is only punctuation keeps its Raw but has nothing to do.
	for _, in := range []string{".", "!", "...", ";:", ", . !"} {
		if c := Parse(in); c.Verb != "" || c.Args != nil || c.Raw != in {
			t.Errorf("Parse(%q) = %+v, want only Raw", in, c)
		}
	}
}

func TestParsePlain(t *testing.T) {
	runParse(t, []parseCase{
		{"look", "look", "", ""},
		{"pull lever", "pull", "lever", ""},
		{"Pull Lever", "pull", "lever", ""},
		{"  pull   the   lever  ", "pull", "lever", ""},
		{"answer a riddle with an echo", "answer", "riddle with echo", ""},
		{"read book", "read", "book", ""},
		{"@source", "@source", "", ""},
		{"@exits now", "@exits", "now", ""},
		{"xyzzy", "xyzzy", "", ""},
	})
}

func TestParseSynonyms(t *testing.T) {
	runParse(t, []parseCase{
		{"l", "look", "", ""},
		{"L", "look", "", ""},
		{"l at lever", "look", "at lever", ""},
		{"x lever", "examine", "lever", ""},
		{"X LEVER", "examine", "lever", ""},
		{"inspect lever", "examine", "lever", ""},
		{"examine lever", "examine", "lever", ""},
		{"i", "inventory", "", ""},
		{"inv", "inventory", "", ""},
		{"inventory", "inventory", "", ""},
		{"get key", "take", "key", ""},
		{"grab key", "take", "key", ""},
		{"take key", "take", "key", ""},
		{"pick up key", "take", "key", ""},
		{"PICK UP the Brass Key.", "take", "brass key", ""},
		{"pick up", "take", "", ""},
		{"pick, up key", "take", "key", ""},
		{"put down key", "drop", "key", ""},
		{"put down", "drop", "", ""},
		{"drop key", "drop", "key", ""},
		{"walk north", "go", "north", ""},
		{"move n", "go", "north", ""},
		{"travel e", "go", "east", ""},
		{"go", "go", "", ""},
		{"?", "help", "", ""},
		{"??", "help", "", ""},
		{"?!", "help", "", ""},
		{"? lever", "help", "lever", ""},
		{"help", "help", "", ""},
		{"help?", "help", "", ""},
		// Only the listed phrases are synonyms: rooms keep pick and put.
		{"pick lock", "pick", "lock", ""},
		{"pick", "pick", "", ""},
		{"pick the up", "pick", "up", ""},
		{"put key down", "put", "key down", ""},
		{"put coin in slot", "put", "coin in slot", ""},
		{"put up", "put", "up", ""},
		{"pickup key", "pickup", "key", ""},
		// Synonyms apply to the verb, never to arguments.
		{"read l", "read", "l", ""},
		{"take x", "take", "x", ""},
	})
}

func TestCanon(t *testing.T) {
	for in, want := range map[string]string{
		"l": "look", "x": "examine", "inspect": "examine", "i": "inventory",
		"inv": "inventory", "get": "take", "grab": "take", "pick up": "take",
		"put down": "drop", "walk": "go", "move": "go", "travel": "go",
		"?": "help", "Get": "take", "PICK UP": "take",
		// Everything else is returned lowercased and otherwise unchanged.
		"look": "look", "examine": "examine", "pull": "pull", "Pull": "pull",
		"n": "n", "pick": "pick", "put": "put", "pick  up": "pick  up", "": "",
	} {
		if got := Canon(in); got != want {
			t.Errorf("Canon(%q) = %q, want %q", in, got, want)
		}
	}
}

// directions maps every direction word to its canonical name.
var directions = map[string]string{
	"n": "north", "s": "south", "e": "east", "w": "west",
	"ne": "northeast", "nw": "northwest", "se": "southeast", "sw": "southwest",
	"u": "up", "d": "down",
	"north": "north", "south": "south", "east": "east", "west": "west",
	"northeast": "northeast", "northwest": "northwest",
	"southeast": "southeast", "southwest": "southwest",
	"up": "up", "down": "down", "in": "in", "out": "out",
}

func TestDirection(t *testing.T) {
	for in, want := range directions {
		for _, w := range []string{in, strings.ToUpper(in)} {
			if got, ok := Direction(w); !ok || got != want {
				t.Errorf("Direction(%q) = %q, %v; want %q", w, got, ok, want)
			}
		}
	}
	for _, w := range []string{"", "trapdoor", "portal", "north-east", "north east", "nn", "upstairs",
		"left", "inside", "o", "i", "l", " n", "n."} {
		if got, ok := Direction(w); ok || got != "" {
			t.Errorf("Direction(%q) = %q, %v; want not a direction", w, got, ok)
		}
	}
}

func TestParseDirections(t *testing.T) {
	var cases []parseCase
	for in, want := range directions {
		cases = append(cases,
			parseCase{in, "go", want, ""},
			parseCase{strings.ToUpper(in) + ".", "go", want, ""},
			parseCase{"go " + in, "go", want, ""},
			parseCase{"Go the " + strings.ToUpper(in) + "!", "go", want, ""},
			parseCase{"walk " + in, "go", want, ""},
		)
	}
	cases = append(cases,
		parseCase{"go trapdoor", "go", "trapdoor", ""},
		parseCase{"go Portal.", "go", "portal", ""},
		parseCase{"n quickly", "go", "north quickly", ""},
		// Only the word right after the verb is a direction to canonicalize.
		parseCase{"go to n", "go", "to n", ""},
		parseCase{"go n s", "go", "north s", ""},
		// A direction is only a move in verb position.
		parseCase{"look n", "look", "n", ""},
		parseCase{"climb up", "climb", "up", ""},
	)
	runParse(t, cases)
}

func TestParseSpeech(t *testing.T) {
	runParse(t, []parseCase{
		{"'hello", "say", "hello", "hello"},
		{`"Hello, Bob!`, "say", "hello bob", "Hello, Bob!"},
		{`"Hello, Bob!"`, "say", `hello bob!"`, `Hello, Bob!"`},
		{"' Mind   the GAP ", "say", "mind gap", "Mind   the GAP"},
		{"'", "say", "", ""},
		{`"`, "say", "", ""},
		{`'n`, "say", "n", "n"},
		{`"say hi`, "say", "say hi", "say hi"},
		{"   'padded", "say", "padded", "padded"},
		{":waves.", "emote", "waves", "waves."},
		{": Waves Hello", "emote", "waves hello", "Waves Hello"},
		{":", "emote", "", ""},
		{"::", "emote", "", ":"},
		{":)", "emote", ")", ")"},
		{"say Hello World", "say", "hello world", "Hello World"},
		{"SAY Hi", "say", "hi", "Hi"},
		{"Say, hi there", "say", "hi there", "hi there"},
		{"say", "say", "", ""},
		{"say the end", "say", "end", "the end"},
		{"emote grins widely", "emote", "grins widely", "grins widely"},
		{"Emote: Grins", "emote", "grins", "Grins"},
		{"emote", "emote", "", ""},
		{"say Ça VA", "say", "ça va", "Ça VA"},
		{":🎉 dances", "emote", "🎉 dances", "🎉 dances"},
		{"... say hi", "say", "hi", "hi"},
		// Speech is not a command: no synonyms or directions inside it.
		{"say l", "say", "l", "l"},
		{"'pick up key", "say", "pick up key", "pick up key"},
	})
}

func TestParseSpeechLimits(t *testing.T) {
	long := strings.Repeat("Ab", 150)
	for _, in := range []string{"say " + long, "'" + long, ":" + long} {
		c := Parse(in)
		if c.Text != long[:maxText] {
			t.Errorf("Parse(%q...).Text has %d bytes, want the first %d", in[:8], len(c.Text), maxText)
		}
		if len(c.Raw) != MaxRaw {
			t.Errorf("Parse(%q...).Raw has %d bytes, want %d", in[:8], len(c.Raw), MaxRaw)
		}
	}
	// A cap that lands just after a space leaves no trailing space, as
	// kit.Clean would not.
	if c := Parse("say " + strings.Repeat("a", maxText-1) + " b"); c.Text != strings.Repeat("a", maxText-1) {
		t.Errorf("Text = %q, want %d a's and no trailing space", c.Text, maxText-1)
	}
	// Truncation never splits a rune.
	c := Parse("say " + strings.Repeat("é", 100))
	if c.Text != strings.Repeat("é", maxText/2) {
		t.Errorf("Text %q split a rune", c.Text)
	}
	// Control characters and bidi overrides cannot reach Text.
	c = Parse("say he\x00llo\nthere \u202eevil\u202c\u2066!")
	if c.Text != "hellothere evil!" {
		t.Errorf("Text = %q", c.Text)
	}
}

func TestParseArticles(t *testing.T) {
	runParse(t, []parseCase{
		{"take the key", "take", "key", ""},
		{"take a key", "take", "key", ""},
		{"take an apple", "take", "apple", ""},
		{"take The KEY", "take", "key", ""},
		{"take the the a an key", "take", "key", ""},
		{"take a", "take", "", ""},
		{"take the.", "take", "", ""},
		{"take theater", "take", "theater", ""},
		{"take another apple", "take", "another apple", ""},
		{"unlock the door with the key", "unlock", "door with key", ""},
		// Articles are only removed from Args.
		{"the key", "the", "key", ""},
	})
}

func TestParsePunctuation(t *testing.T) {
	runParse(t, []parseCase{
		{"look!", "look", "", ""},
		{"look.", "look", "", ""},
		{"look?", "look", "", ""},
		{"take key.", "take", "key", ""},
		{"take key!?", "take", "key", ""},
		{"take key;", "take", "key", ""},
		{"take key:", "take", "key", ""},
		{"take key, lever.", "take", "key lever", ""},
		{"take . key", "take", "key", ""},
		{"take ... key ?!", "take", "key", ""},
		{"... look", "look", "", ""},
		{"!!! look", "look", "", ""},
		// Only trailing punctuation goes, and only these marks.
		{"take key,lever", "take", "key,lever", ""},
		{"take ...key", "take", "...key", ""},
		{"take key's", "take", "key's", ""},
		{"take (key)", "take", "(key)", ""},
		{"take key-ring", "take", "key-ring", ""},
		{"take k.e.y.", "take", "k.e.y", ""},
		{"dial 4.2", "dial", "4.2", ""},
	})
}

func TestParseUnicodeAndControl(t *testing.T) {
	runParse(t, []parseCase{
		{"\x00\x01look\x7f", "look", "", ""},
		{"\ufefflook", "look", "", ""},
		{"\u202etake key", "take", "key", ""},
		{"take\u2066 key\u2069", "take", "key", ""},
		{"\u0085look\u009f", "look", "", ""},
		// Control characters are deleted, not read as spaces.
		{"go\tnorth", "gonorth", "", ""},
		{"look\naround", "lookaround", "", ""},
		// Unicode white space does separate words.
		{"\u00a0look\u00a0north", "look", "north", ""},
		{"take\u3000key", "take", "key", ""},
		{"EXAMINE ÉPÉE", "examine", "épée", ""},
		{"x ΣΟΦΊΑ", "examine", "σοφία", ""},
		{"take 🗝", "take", "🗝", ""},
		{"привет мир", "привет", "мир", ""},
		{"take \xffkey", "take", "\ufffdkey", ""},
	})
	if c := Parse("take \xffkey\x00"); c.Raw != "take \ufffdkey" {
		t.Errorf("Raw = %q, want invalid UTF-8 replaced and control chars gone", c.Raw)
	}
	if c := Parse("\u00a0look\u00a0north\u00a0"); c.Raw != "look\u00a0north" {
		t.Errorf("Raw = %q, want trimmed with inner spacing kept", c.Raw)
	}
}

func TestParseMaxRaw(t *testing.T) {
	// After "take ", the cap leaves 195 bytes: 48 times "key " and a "key".
	c := Parse("take " + strings.Repeat("key ", 100))
	if len(c.Raw) != MaxRaw || len(c.Args) != 49 {
		t.Errorf("Raw %d bytes, %d args", len(c.Raw), len(c.Args))
	}
	// A word cut by the cap is kept as far as it goes.
	c = Parse("take " + strings.Repeat("k", 300))
	if c.Raw != "take "+strings.Repeat("k", MaxRaw-5) || c.Args[0] != strings.Repeat("k", MaxRaw-5) {
		t.Errorf("Raw %q", c.Raw)
	}
	// Multi-byte runes are never split.
	c = Parse(strings.Repeat("é", 150))
	if c.Raw != strings.Repeat("é", MaxRaw/2) {
		t.Errorf("Raw has %d bytes", len(c.Raw))
	}
	// Leading padding does not count against the cap.
	if c := Parse(strings.Repeat(" ", 1000) + "look"); c.Verb != "look" {
		t.Errorf("padded look parsed as %q", c.Verb)
	}
	// Anything past the cap is ignored entirely.
	if c := Parse(strings.Repeat("x", MaxRaw) + " lever"); len(c.Args) != 0 {
		t.Errorf("args beyond MaxRaw: %v", c.Args)
	}
}

func TestParseRaw(t *testing.T) {
	for in, want := range map[string]string{
		"  Pick Up  the KEY. ": "Pick Up  the KEY.",
		"'Hello":               "'Hello",
		"n":                    "n",
		"x\x00y":               "xy",
	} {
		if got := Parse(in).Raw; got != want {
			t.Errorf("Parse(%q).Raw = %q, want %q", in, got, want)
		}
	}
}

func TestParseFreshArgs(t *testing.T) {
	// Two parses never share an Args backing array.
	a, b := Parse("n"), Parse("n")
	a.Args[0] = "mutated"
	if b.Args[0] != "north" {
		t.Error("Args alias between calls")
	}
}

func TestBuiltin(t *testing.T) {
	for _, v := range []string{"look", "go", "say", "emote", "who", "inventory", "examine",
		"take", "drop", "give", "home", "help", "@source", "@exits", "@whoami", "@", "@anything"} {
		if !Builtin(v) {
			t.Errorf("Builtin(%q) = false", v)
		}
	}
	// Builtin expects canonical verbs: synonyms and room verbs are not.
	for _, v := range []string{"", "pull", "read", "answer", "l", "x", "get", "i", "n", "north",
		"Look", " look", "looks", "at@", "pick up", "?"} {
		if Builtin(v) {
			t.Errorf("Builtin(%q) = true", v)
		}
	}
	// Every verb Parse produces from a synonym is a builtin.
	for _, in := range []string{"l", "x", "inspect", "i", "inv", "get", "grab", "pick up",
		"put down", "walk", "move", "travel", "?", "n", "'hi", ":waves"} {
		if v := Parse(in).Verb; !Builtin(v) {
			t.Errorf("Parse(%q).Verb = %q is not a builtin", in, v)
		}
	}
}

// TestParseNeverPanics feeds Parse a deterministic stream of hostile inputs
// built from fragments that exercise every branch, and checks the Cmd
// invariants on each. A panic fails the test.
func TestParseNeverPanics(t *testing.T) {
	frags := []string{
		"", " ", "  ", "\t", "\n", "\r", "\x00", "\x7f", "\x85", "\xff", "\xc3", "\u00a0", "\u3000",
		"\u202e", "\u2066", "\ufeff", "'", `"`, ":", "?", "!", ".", ",", ";", "...",
		"a", "an", "the", "n", "NE", "up", "in", "go", "walk", "pick", "up", "put", "down",
		"say", "emote", "l", "x", "i", "get", "@", "@source", "é", "Σ", "🎉", "key", "Brass",
		strings.Repeat("z", 90), strings.Repeat("é", 45),
	}
	seed := uint32(20261202)
	for i := 0; i < 400; i++ {
		var b strings.Builder
		n := int(seed>>24) % 24
		for j := 0; j < n; j++ {
			seed = seed*1664525 + 1013904223 // Numerical Recipes LCG
			b.WriteString(frags[int(seed>>16)%len(frags)])
		}
		seed = seed*1664525 + 1013904223
		in := b.String()
		c := Parse(in)
		checkInvariants(t, in, c)
		// Text is exactly kit.Clean of what follows the quote, trimmed first
		// (like Raw) so leading spaces don't eat into the cap.
		q := Parse("'" + in)
		if want := kit.Clean(strings.TrimSpace(q.Raw[1:]), maxText); q.Text != want {
			t.Errorf("Parse(%q).Text = %q, want %q", "'"+in, q.Text, want)
		}
		// Hostile text as a thing's name must not upset Mentions either.
		if Mentions(c.Args, in, in) != mentionsRef(c.Args, in, in) {
			t.Errorf("Mentions(%q, %q) disagrees with the plain rule", c.Args, in)
		}
	}
}
