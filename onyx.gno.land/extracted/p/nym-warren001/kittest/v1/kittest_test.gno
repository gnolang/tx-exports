package kittest

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// The script of the design doc, verbatim.
const docScript = `# comments and blank lines are ignored
alice> @join alice
alice> look
  == The Threshold ==
bob> @join bob
alice> @dig threshold east study west
alice> go east
  Dusty Study
alice> pull lever
  floor drops away
alice> teleport
  !illegal move
`

func TestParseDocScript(t *testing.T) {
	want := []Step{
		{Line: 2, Actor: "alice", Kind: "join", Command: "alice"},
		{Line: 3, Actor: "alice", Kind: "do", Command: "look", Expect: []string{"== The Threshold =="}},
		{Line: 5, Actor: "bob", Kind: "join", Command: "bob"},
		{Line: 6, Actor: "alice", Kind: "dig", Command: "threshold east study west"},
		{Line: 7, Actor: "alice", Kind: "do", Command: "go east", Expect: []string{"Dusty Study"}},
		{Line: 9, Actor: "alice", Kind: "do", Command: "pull lever", Expect: []string{"floor drops away"}},
		{Line: 11, Actor: "alice", Kind: "do", Command: "teleport", Panics: "illegal move"},
	}
	expectSteps(t, Parse(docScript), want)
}

func TestParseCommands(t *testing.T) {
	script := "alice>   say  hi  there  \n" + // do keeps inner spacing
		"alice> @dig  hall   n  study\n" + // dig without a back exit
		"alice> @dig hall portal-2 tower down\n" +
		"alice> @source\n" + // other @-commands are the world's
		"alice> @joinx alice\n" +
		"alice> @join\tbob\n" +
		"alice >look\n" + // spaces around > are fine
		"alice> say 2 > 1\n" + // only the first > splits
		"alice> # not a comment\n" +
		"bob-2> look\n" +
		"x_y> look\n" +
		"a> look\n" +
		"abcdefghijklmnopqrst> look\n" + // 20 bytes
		"g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east study west\n"
	want := []Step{
		{Line: 1, Actor: "alice", Kind: "do", Command: "say  hi  there"},
		{Line: 2, Actor: "alice", Kind: "dig", Command: "hall n study"},
		{Line: 3, Actor: "alice", Kind: "dig", Command: "hall portal-2 tower down"},
		{Line: 4, Actor: "alice", Kind: "do", Command: "@source"},
		{Line: 5, Actor: "alice", Kind: "do", Command: "@joinx alice"},
		{Line: 6, Actor: "alice", Kind: "join", Command: "bob"},
		{Line: 7, Actor: "alice", Kind: "do", Command: "look"},
		{Line: 8, Actor: "alice", Kind: "do", Command: "say 2 > 1"},
		{Line: 9, Actor: "alice", Kind: "do", Command: "# not a comment"},
		{Line: 10, Actor: "bob-2", Kind: "do", Command: "look"},
		{Line: 11, Actor: "x_y", Kind: "do", Command: "look"},
		{Line: 12, Actor: "a", Kind: "do", Command: "look"},
		{Line: 13, Actor: "abcdefghijklmnopqrst", Kind: "do", Command: "look"},
		{Line: 14, Actor: "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s", Kind: "dig", Command: "threshold east study west"},
	}
	expectSteps(t, Parse(script), want)
}

func TestParseLayout(t *testing.T) {
	script := "\r\n" +
		"# a comment\r\n" +
		"   # an indented comment\n" +
		"\t\n" +
		"alice> look\r\n" +
		"\t== The Threshold ==\r\n" + // tab indents too
		"    # comments may sit between expectations\n" +
		"  Exits:   east  \n" + // trimmed, inner spacing kept
		"\n" +
		"  Here: bob\n" + // blank lines don't end a step
		"bob> look"
	want := []Step{
		{Line: 5, Actor: "alice", Kind: "do", Command: "look",
			Expect: []string{"== The Threshold ==", "Exits:   east", "Here: bob"}},
		{Line: 11, Actor: "bob", Kind: "do", Command: "look"},
	}
	expectSteps(t, Parse(script), want)
}

func TestParseExpectations(t *testing.T) {
	script := `alice> look
  \!important
  \# heading
  \\backslash
  a ! in the middle
alice> go up
  !   warren: you can't dig from hall!
alice> @dig a b c
  !not yours
`
	want := []Step{
		{Line: 1, Actor: "alice", Kind: "do", Command: "look",
			Expect: []string{"!important", "# heading", "\\backslash", "a ! in the middle"}},
		{Line: 6, Actor: "alice", Kind: "do", Command: "go up", Panics: "warren: you can't dig from hall!"},
		{Line: 8, Actor: "alice", Kind: "dig", Command: "a b c", Panics: "not yours"},
	}
	expectSteps(t, Parse(script), want)
}

func TestParseNothing(t *testing.T) {
	for _, script := range []string{"", "\n\n", "# only\n  # comments\n", "   \n\t\r\n"} {
		if steps := Parse(script); len(steps) != 0 {
			t.Errorf("Parse(%q) = %d steps, want none", script, len(steps))
		}
	}
}

func TestParseErrors(t *testing.T) {
	badActor := `: use 1-20 of a-z 0-9 _ -, starting with a letter or digit and not ending in _, or an address`
	cases := []struct{ script, want string }{
		{"  look", `line 1: expectation before any command`},
		{"# c\n\n  !boom", `line 3: expectation before any command`},
		{"look", `line 1: want "actor> command" or an indented expectation, got "look"`},
		{"alice> look\nlook", `line 2: want "actor> command" or an indented expectation, got "look"`},
		{"alice>", `line 1: alice has no command`},
		{"alice>   \t", `line 1: alice has no command`},
		{"> look", `line 1: bad actor ""` + badActor},
		{"Alice> look", `line 1: bad actor "Alice"` + badActor},
		{"al ice> look", `line 1: bad actor "al ice"` + badActor},
		{"bob_> look", `line 1: bad actor "bob_"` + badActor},
		{"-bob> look", `line 1: bad actor "-bob"` + badActor},
		{"zoë> look", `line 1: bad actor "zoë"` + badActor},
		{"abcdefghijklmnopqrstu> look", `line 1: bad actor "abcdefghijklmnopqrstu"` + badActor},
		{"g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882x> look", `line 1: bad actor "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882x"` + badActor}, // bad checksum
		{"alice> @join", `line 1: want "@join <name>"`},
		{"alice> @join a b", `line 1: want "@join <name>"`},
		{"alice> @dig a b", `line 1: want "@dig <from> <dir> <to> [back]"`},
		{"alice> @dig a b c d e", `line 1: want "@dig <from> <dir> <to> [back]"`},
		{"alice> look\n  !", `line 2: "!" needs the panic message to expect`},
		{"alice> look\n  !  ", `line 2: "!" needs the panic message to expect`},
		{"alice> look\n  !a\n  !b", `line 3: the step already expects a panic`},
		{"alice> look\n  out\n  !a", `line 3: a step that panics has no output to expect`},
		{"alice> look\n  !a\n  out", `line 3: a step that panics has no output to expect`},
		{"alice> @dig a b c\n  dug", `line 2: @dig has no output to expect, only a !panic`},
		{"alice> look\n  \\", `line 2: empty expectation`},
		{"# header\r\n\r\nalice> look\r\n  ok\r\nbob look\r\n", `line 5: want "actor> command" or an indented expectation, got "bob look"`},
	}
	for _, c := range cases {
		if got := parseError(c.script); got != "kittest: "+c.want {
			t.Errorf("Parse(%q) panicked with\n\t%q\nwant\n\t%q", c.script, got, "kittest: "+c.want)
		}
	}
}

// parseError returns the message Parse panics with, or "" if it doesn't.
func parseError(script string) (msg string) {
	defer func() {
		if r := recover(); r != nil {
			msg = r.(string)
		}
	}()
	Parse(script)
	return ""
}

func TestCheckOutput(t *testing.T) {
	s := Step{Line: 7, Actor: "alice", Kind: "do", Command: "go east",
		Expect: []string{"== Dusty Study ==", "Exits: west", "Here: bob"}}
	ok := "== Dusty Study ==\nA cramped study.\nExits: west\nHere: bob, carol."
	if d := s.Check(ok, nil); d != "" {
		t.Errorf("in-order output rejected:\n%s", d)
	}
	if d := (Step{Line: 1, Actor: "a", Kind: "do", Command: "x"}).Check("", nil); d != "" {
		t.Errorf("a step with no expectations must accept anything:\n%s", d)
	}

	d := s.Check("== Dusty Study ==\nA cramped study.\nExits: north", nil)
	want := `line 7: alice> go east
  want, in order:
    ok      "== Dusty Study =="
    MISSING "Exits: west"
            "Here: bob"
  got:
    | == Dusty Study ==
    | A cramped study.
    | Exits: north`
	if d != want {
		t.Errorf("missing report:\n%s\nwant:\n%s", d, want)
	}

	// The first expectation is found; the second only occurs before it.
	d = s.Check("Exits: west\n== Dusty Study ==\nHere: bob", nil)
	want = `line 7: alice> go east
  want, in order:
    ok      "== Dusty Study =="
    MISSING "Exits: west" (it appears, but too early: order matters)
            "Here: bob"
  got:
    | Exits: west
    | == Dusty Study ==
    | Here: bob`
	if d != want {
		t.Errorf("order report:\n%s\nwant:\n%s", d, want)
	}

	d = s.Check("", nil)
	want = `line 7: alice> go east
  want, in order:
    MISSING "== Dusty Study =="
            "Exits: west"
            "Here: bob"
  got nothing`
	if d != want {
		t.Errorf("empty-output report:\n%s\nwant:\n%s", d, want)
	}
}

func TestCheckRepeatsDoNotOverlap(t *testing.T) {
	s := Step{Line: 1, Actor: "a", Kind: "do", Command: "count", Expect: []string{"tick", "tick"}}
	if d := s.Check("tick tock tick", nil); d != "" {
		t.Errorf("two ticks rejected:\n%s", d)
	}
	if d := s.Check("tick tock", nil); !strings.Contains(d, `MISSING "tick" (it appears, but too early`) {
		t.Errorf("one tick accepted for two:\n%s", d)
	}
	s.Expect = []string{"aa", "a"}
	if d := s.Check("aa", nil); d == "" {
		t.Error("expectations overlapped")
	}
	if d := s.Check("aaa", nil); d != "" {
		t.Errorf("aaa rejected:\n%s", d)
	}
}

func TestCheckPanics(t *testing.T) {
	refuse := Step{Line: 11, Actor: "alice", Kind: "do", Command: "teleport", Panics: "illegal move"}
	if d := refuse.Check("", "warren: room study: illegal move \"throne\""); d != "" {
		t.Errorf("matching panic rejected:\n%s", d)
	}
	cases := []struct {
		step  Step
		got   string
		abort any
		want  string
	}{
		{refuse, "", "warren: join first", `line 11: alice> teleport
  want a panic containing "illegal move"
  got panic "warren: join first"`},
		{refuse, "Whoosh!\nYou are in the throne room.", nil, `line 11: alice> teleport
  want a panic containing "illegal move"
  but the call returned:
    | Whoosh!
    | You are in the throne room.`},
		{refuse, "", nil, `line 11: alice> teleport
  want a panic containing "illegal move"
  but the call returned nothing`},
		{Step{Line: 2, Actor: "alice", Kind: "join", Command: "alice"}, "", "warren: name taken",
			`line 2: alice> @join alice
  unexpected panic: "warren: name taken"`},
		{Step{Line: 3, Actor: "bob", Kind: "dig", Command: "a n b"}, "", errors.New("boom"),
			`line 3: bob> @dig a n b
  unexpected panic: "boom"`},
		{Step{Line: 4, Actor: "bob", Kind: "do", Command: "x", Expect: []string{"y"}}, "y", 42,
			`line 4: bob> x
  unexpected panic: "42"`},
		{Step{Line: 5, Actor: "bob", Kind: "do", Command: "x", Panics: "4"}, "", 42, ``},
	}
	for _, c := range cases {
		if d := c.step.Check(c.got, c.abort); d != c.want {
			t.Errorf("Check(%q, %v):\n%s\nwant:\n%s", c.got, c.abort, d, c.want)
		}
	}
}

func TestAddr(t *testing.T) {
	// The testutils golden: kittest actors are testutils.TestAddress accounts.
	if a := Addr("author1"); a != "g1v96hg6r0wgc47h6lta047h6lta047h6lm33tq6" || a != testutils.TestAddress("author1") {
		t.Errorf("Addr(author1) = %s", a)
	}
	seen := map[address]string{}
	for _, name := range []string{"a", "alice", "bob", "bob-2", "x_y", "carol", "abcdefghijklmnopqrst", ""} {
		a := Addr(name)
		if !a.IsValid() || !strings.HasPrefix(a.String(), "g1") || a != Addr(name) {
			t.Errorf("Addr(%q) = %q is not a valid, stable address", name, a)
		}
		if other, dup := seen[a]; dup {
			t.Errorf("Addr(%q) == Addr(%q)", name, other)
		}
		seen[a] = name
	}
	owner := "g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s"
	if Addr(owner) != address(owner) {
		t.Errorf("an address must stand for itself")
	}
	// Bech32 also accepts an all-caps address. It is the same account, so
	// it must not become a second one that owns nothing.
	if a := Addr(strings.ToUpper(owner)); a != address(owner) {
		t.Errorf("Addr(upper-case owner) = %q, want %q", a, owner)
	}
	if steps := Parse(strings.ToUpper(owner) + "> look"); Addr(steps[0].Actor) != address(owner) {
		t.Errorf("an upper-case address actor is not the owner")
	}
	defer func() {
		if r := recover(); r != `kittest: actor name "abcdefghijklmnopqrstu" is longer than 20 bytes` {
			t.Errorf("long name: recovered %v", r)
		}
	}()
	Addr("abcdefghijklmnopqrstu")
}

func expectSteps(t *testing.T, got, want []Step) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("got %d steps, want %d:\n%v", len(got), len(want), got)
	}
	for i := range want {
		g, w := got[i], want[i]
		if g.Line != w.Line || g.Actor != w.Actor || g.Kind != w.Kind || g.Command != w.Command ||
			g.Panics != w.Panics || strings.Join(g.Expect, "\x00") != strings.Join(w.Expect, "\x00") ||
			len(g.Expect) != len(w.Expect) {
			t.Errorf("step %d:\n got %+v\nwant %+v", i, g, w)
		}
	}
}
