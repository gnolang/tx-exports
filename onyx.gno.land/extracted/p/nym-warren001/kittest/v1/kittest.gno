// Package kittest reads transcript tests for Warren rooms.
//
// A transcript is a play session written down: who typed what, and what the
// world must answer.
//
//	# comments and blank lines are ignored
//	alice> @join alice
//	alice> look
//	  == The Threshold ==
//	alice> @dig threshold east study west
//	alice> go east
//	  Dusty Study
//	alice> teleport
//	  !illegal move
//
// Parse turns a transcript into Steps, and Step.Check judges what one call
// did. The loop that plays the steps against the world lives in the room's
// own _test.gno, because a /p/ package cannot import a realm; README.md has
// it. kittest never imports "testing", so it can be deployed and imported by
// any room.
package kittest

import (
	"strconv"
	"strings"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-warren001/kit/v1"
)

// Step is one command of a transcript and what it must produce.
type Step struct {
	Line    int      // line of the command in the script, from 1
	Actor   string   // who types it: "alice"
	Kind    string   // "do" | "join" | "dig"
	Command string   // do: the command; join: the name; dig: "from dir to back"
	Expect  []string // substrings expected in order in the output
	Panics  string   // non-empty: the call must panic with a message containing this
}

// maxActor is the longest actor name: testutils.TestAddress packs the name
// into the 20 bytes of an address.
const maxActor = 20

// Parse reads a transcript:
//
//   - Blank lines, and lines whose first non-blank character is #, are
//     ignored.
//   - "actor> command" is a step. The actor is a name of 1-20 of a-z 0-9 _ -
//     (starting with a letter or digit, not ending in _), or an address, to
//     act as a real account such as a room's owner. "@join name" and "@dig
//     from dir to [back]" are join and dig steps; any other command,
//     @-commands included, is a do step.
//   - An indented line is an expectation for the step above it: text that
//     must appear in the output, after the text of the expectation before
//     it. "!text" instead means the call must panic with a message
//     containing text; such a step expects no output. A leading \ is
//     dropped, so "\!" and "\#" expect a literal ! or #.
//
// Parse panics with "kittest: line N: ..." at the first line it cannot
// read, so a broken script fails loudly instead of testing less than it
// says.
func Parse(script string) []Step {
	var steps []Step
	for i, line := range strings.Split(script, "\n") {
		n := i + 1
		line = strings.TrimRight(line, "\r")
		text := strings.TrimSpace(line)
		switch {
		case text == "" || text[0] == '#':
			continue
		case line[0] == ' ' || line[0] == '\t':
			if len(steps) == 0 {
				fail(n, "expectation before any command")
			}
			expect(&steps[len(steps)-1], n, text)
		default:
			steps = append(steps, step(n, line))
		}
	}
	return steps
}

// step reads the "actor> command" line n.
func step(n int, line string) Step {
	actor, command, ok := strings.Cut(line, ">")
	if !ok {
		fail(n, "want \"actor> command\" or an indented expectation, got "+strconv.Quote(line))
	}
	actor, command = strings.TrimSpace(actor), strings.TrimSpace(command)
	if !validActor(actor) {
		fail(n, "bad actor "+strconv.Quote(actor)+": use 1-20 of a-z 0-9 _ -, "+
			"starting with a letter or digit and not ending in _, or an address")
	}
	if command == "" {
		fail(n, actor+" has no command")
	}
	s := Step{Line: n, Actor: actor, Kind: "do", Command: command}
	switch f := strings.Fields(command); f[0] {
	case "@join":
		if len(f) != 2 {
			fail(n, "want \"@join <name>\"")
		}
		s.Kind, s.Command = "join", f[1]
	case "@dig":
		if len(f) != 4 && len(f) != 5 {
			fail(n, "want \"@dig <from> <dir> <to> [back]\"")
		}
		s.Kind, s.Command = "dig", strings.Join(f[1:], " ")
	}
	return s
}

// expect adds the indented line n, already trimmed to text, to s.
func expect(s *Step, n int, text string) {
	if text[0] == '!' {
		msg := strings.TrimSpace(text[1:])
		switch {
		case msg == "":
			fail(n, "\"!\" needs the panic message to expect")
		case s.Panics != "":
			fail(n, "the step already expects a panic")
		case len(s.Expect) > 0:
			fail(n, "a step that panics has no output to expect")
		}
		s.Panics = msg
		return
	}
	text = strings.TrimPrefix(text, "\\")
	switch {
	case text == "":
		fail(n, "empty expectation")
	case s.Panics != "":
		fail(n, "a step that panics has no output to expect")
	case s.Kind == "dig":
		fail(n, "@dig has no output to expect, only a !panic")
	}
	s.Expect = append(s.Expect, text)
}

func validActor(a string) bool {
	if address(a).IsValid() {
		return true
	}
	// TestAddress pads names with _, so "bob" and "bob_" would be one account.
	return kit.IsWord(a, maxActor) && !strings.HasSuffix(a, "_")
}

func fail(n int, msg string) {
	panic("kittest: line " + strconv.Itoa(n) + ": " + msg)
}

// Check compares what the step's call did with what the script expects.
// got is the call's output, and abort is the value revive returned for the
// call: nil when it returned normally. Check returns "" when they agree, or
// a readable report that starts with the script line, ready for t.Fatal.
func (s Step) Check(got string, abort any) string {
	if abort != nil || s.Panics != "" {
		return s.checkPanic(got, abort)
	}
	at := 0 // where the next expectation may start
	for i, want := range s.Expect {
		k := strings.Index(got[at:], want)
		if k < 0 {
			return s.missing(i, got, strings.Contains(got, want))
		}
		at += k + len(want)
	}
	return ""
}

func (s Step) checkPanic(got string, abort any) string {
	switch {
	case abort == nil:
		return s.header() +
			"\n  want a panic containing " + strconv.Quote(s.Panics) +
			"\n  but the call returned" + block(got)
	case s.Panics == "":
		return s.header() + "\n  unexpected panic: " + strconv.Quote(message(abort))
	case !strings.Contains(message(abort), s.Panics):
		return s.header() +
			"\n  want a panic containing " + strconv.Quote(s.Panics) +
			"\n  got panic " + strconv.Quote(message(abort))
	}
	return ""
}

// missing reports that expectation i was not found after the ones before
// it; seen says whether it occurs earlier in the output.
func (s Step) missing(i int, got string, seen bool) string {
	var b strings.Builder
	b.WriteString(s.header())
	b.WriteString("\n  want, in order:")
	for j, want := range s.Expect {
		mark := "ok     "
		switch {
		case j == i:
			mark = "MISSING"
		case j > i:
			mark = "       "
		}
		b.WriteString("\n    " + mark + " " + strconv.Quote(want))
		if j == i && seen {
			b.WriteString(" (it appears, but too early: order matters)")
		}
	}
	b.WriteString("\n  got" + block(got))
	return b.String()
}

// header names the step the way the script wrote it.
func (s Step) header() string {
	cmd := s.Command
	switch s.Kind {
	case "join":
		cmd = "@join " + cmd
	case "dig":
		cmd = "@dig " + cmd
	}
	return "line " + strconv.Itoa(s.Line) + ": " + s.Actor + "> " + cmd
}

// block indents output under a report line, marking each line with | so
// blank lines and stray spaces stay visible.
func block(out string) string {
	if out == "" {
		return " nothing"
	}
	return ":\n    | " + strings.ReplaceAll(out, "\n", "\n    | ")
}

// message is the text of a value that revive caught: the world panics with
// strings, but a room's bug may panic with an error or a runtime error.
func message(abort any) string { return ufmt.Sprint(abort) }

// Addr is the account an actor plays as. A name that already is an address
// stands for itself, so a script can act as a room's real owner. Any other
// name maps to testutils.TestAddress(name), the name padded with _ into an
// address, which makes "alice" the same account in every package's tests.
func Addr(name string) address {
	if address(name).IsValid() {
		// Bech32 also allows all upper case, but the chain writes and
		// compares addresses in lower case: "G1..." must be the same owner.
		return address(strings.ToLower(name))
	}
	if len(name) > maxActor {
		panic("kittest: actor name " + strconv.Quote(name) + " is longer than 20 bytes")
	}
	return testutils.TestAddress(name)
}
