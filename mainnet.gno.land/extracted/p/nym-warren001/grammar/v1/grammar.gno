// Package grammar reads what a Warren player types. Parse turns a line of
// input into a canonical verb and lowercase argument words; Mentions and
// Match decide which thing in a room those words are about.
//
// It is a parser in the old text-adventure tradition, a small and forgiving
// vocabulary of synonyms and compass points rather than natural language,
// and it is pure: the world and every room that imports it read a command
// exactly the same way.
package grammar

import (
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nym-warren001/kit/v1"
)

// MaxRaw is the most bytes of a command Parse reads; the rest is dropped.
const MaxRaw = 200

// maxText bounds what one say or emote can carry.
const maxText = 140

// Cmd is one parsed command.
type Cmd struct {
	Verb string   // canonical verb, lowercase; "" for empty input
	Args []string // lowercase words after the verb; articles (a, an, the) removed
	Raw  string   // the input, cleaned by kit.Clean and capped at MaxRaw bytes
	Text string   // say/emote only: the rest of the input in its original case, at most 140 bytes
}

// Parse reads one command. It accepts any string, never panics, and returns
// an empty Verb when there is nothing to do.
//
//	Parse("Pick up the brass key.")  // Verb "take", Args [brass key]
//	Parse("n")                       // Verb "go", Args [north]
//	Parse(`"Hello, Bob!`)            // Verb "say", Args [hello bob], Text "Hello, Bob!"
//	Parse("pull lever")              // Verb "pull", Args [lever]: rooms own their verbs
func Parse(input string) Cmd {
	// Trim before capping so leading padding cannot push the command out of
	// the first MaxRaw bytes. kit.Clean deletes control characters, newlines
	// included, so nothing a player types can forge a line of output.
	raw := kit.Clean(strings.TrimSpace(input), MaxRaw)
	var verb, rest string
	switch {
	case raw == "":
		return Cmd{}
	case raw[0] == '\'' || raw[0] == '"':
		verb, rest = "say", raw[1:]
	case raw[0] == ':':
		verb, rest = "emote", raw[1:]
	default:
		verb, rest = lex.firstWord(raw)
	}

	// "pick up" and "put down" are two-word synonyms. "pick" and "put" on
	// their own stay verbs for rooms: pick lock, put coin in slot.
	if verb == "pick" || verb == "put" {
		w, after := lex.cut(rest)
		if phrase := verb + " " + lex.norm(w); lex.canon(phrase) != phrase {
			verb, rest = phrase, after
		}
	}

	args := lex.words(rest)
	if dir, ok := lex.direction(verb); ok {
		// A bare direction is a move: "n" means "go north".
		verb, args = "go", append([]string{dir}, args...)
	}
	verb = lex.canon(verb)
	if verb == "go" && len(args) > 0 {
		if dir, ok := lex.direction(args[0]); ok {
			args[0] = dir
		}
	}

	cmd := Cmd{Verb: verb, Args: args, Raw: raw}
	if verb == "say" || verb == "emote" {
		// rest is a piece of raw, which kit.Clean has already cleaned, so
		// capping it is all kit.Clean(rest, maxText) would still do, for a
		// fraction of the gas.
		cmd.Text = strings.TrimSpace(clip(strings.TrimSpace(rest), maxText))
	}
	return cmd
}

// Canon maps a verb synonym to its canonical verb: "l" gives "look", "x"
// gives "examine", the phrase "pick up" gives "take". Any other word comes
// back lowercased but otherwise as typed, because rooms own their verbs
// (pull, read, answer, ...). Directions are not verbs; see Direction.
func Canon(word string) string { return lex.canon(strings.ToLower(word)) }

// canon is Canon for a word that is already lowercase, as Parse's are.
func (lexer) canon(w string) string {
	switch w {
	case "l":
		return "look"
	case "x", "inspect":
		return "examine"
	case "i", "inv":
		return "inventory"
	case "get", "grab", "pick up":
		return "take"
	case "put down":
		return "drop"
	case "walk", "move", "travel":
		return "go"
	case "?":
		return "help"
	default:
		return w
	}
}

// Direction reports whether word names a direction, and its canonical name:
// "n" and "North" both give "north". The directions are the eight compass
// points and their abbreviations (n, ne, ...), up and down (u, d), and in
// and out. Other exit names, such as trapdoor or portal, are not directions:
// players reach them with "go trapdoor".
func Direction(word string) (string, bool) { return lex.direction(strings.ToLower(word)) }

// direction is Direction for a word that is already lowercase.
func (lexer) direction(w string) (string, bool) {
	switch w {
	case "n", "north":
		return "north", true
	case "s", "south":
		return "south", true
	case "e", "east":
		return "east", true
	case "w", "west":
		return "west", true
	case "ne", "northeast":
		return "northeast", true
	case "nw", "northwest":
		return "northwest", true
	case "se", "southeast":
		return "southeast", true
	case "sw", "southwest":
		return "southwest", true
	case "u", "up":
		return "up", true
	case "d", "down":
		return "down", true
	case "in", "out":
		return w, true
	default:
		return "", false
	}
}

// Builtin reports whether the world itself handles verb. verb is canonical,
// as Parse returns it: Builtin("look") is true, Builtin("l") is false. Every
// @-command (@source, @exits, ...) is the world's. The world still lets a
// room answer "take" and "examine" for things that are not items, and "go"
// in rooms that declare it.
func Builtin(verb string) bool {
	switch verb {
	case "look", "go", "say", "emote", "who", "inventory",
		"examine", "take", "drop", "give", "home", "help":
		return true
	default:
		return strings.HasPrefix(verb, "@")
	}
}

// firstWord splits s into its verb and the raw text after it. The verb is
// the first word that is more than punctuation, so "... look" still looks;
// a word of bare punctuation with a question mark in it ("?", "??", "?!")
// is the help verb "?".
func (lexer) firstWord(s string) (verb, rest string) {
	for s != "" {
		var w string
		w, s = lex.cut(s)
		if v := lex.norm(w); v != "" {
			return v, s
		}
		if strings.Contains(w, "?") {
			return "?", s
		}
	}
	return "", ""
}

// The helpers below scan bytes themselves: strings.TrimRight with a cutset
// and the func-valued strings helpers cost several times the gas, and this
// is the inner loop of every command and of every item the world matches a
// command against.
//
// Those that Parse calls are methods of lexer, called through lex, for gas
// too: on gno.land every package-level function is a stored object that a
// transaction loads when it first calls it (~70k gas on chain), while
// methods come with their type, which loads with the package (~15k gas a
// method). Every command a player sends is parsed, so this saves some 0.4M
// gas a command (measured on gnodev).
type lexer int

const lex lexer = 0

// cut splits s after its first word, skipping the white space before it.
// rest keeps its original spacing and case, which say and emote need.
func (lexer) cut(s string) (word, rest string) {
	i := 0
	for i < len(s) {
		n := lex.spaceAt(s, i)
		if n == 0 {
			break
		}
		i += n
	}
	j := i
	for j < len(s) && lex.spaceAt(s, j) == 0 {
		j++
	}
	return s[i:j], s[j:]
}

// spaceAt returns the length in bytes of the white space rune at s[i], or 0.
// Every byte up to ' ' (tab, NUL and the other C0 controls) counts as
// space, for text that never went through kit.Clean (such as a name given
// to Mentions); lastWord in match.gno relies on the same rule.
func (lexer) spaceAt(s string, i int) int {
	c := s[i]
	if c <= ' ' {
		return 1
	}
	if c < utf8.RuneSelf {
		return 0
	}
	if r, n := utf8.DecodeRuneInString(s[i:]); unicode.IsSpace(r) {
		return n
	}
	return 0
}

// clip returns the longest prefix of s, valid UTF-8, that fits in max bytes
// without splitting a rune.
func clip(s string, max int) string {
	if len(s) <= max {
		return s
	}
	for max > 0 && !utf8.RuneStart(s[max]) {
		max--
	}
	return s[:max]
}

// words splits s into argument words, each normalized by norm, dropping
// articles and words that were nothing but punctuation.
func (lexer) words(s string) []string {
	var out []string
	for s != "" {
		var w string
		w, s = lex.cut(s)
		if w = lex.norm(w); w != "" && !lex.isArticle(w) {
			out = append(out, w)
		}
	}
	return out
}

// norm strips a word's trailing punctuation and lowercases it.
func (lexer) norm(w string) string {
	i := len(w)
	for i > 0 && lex.isTrailing(w[i-1]) {
		i--
	}
	return strings.ToLower(w[:i])
}

// isTrailing reports whether c is punctuation that may end a word without
// being part of it: "key.", "help?", "Bob!".
func (lexer) isTrailing(c byte) bool {
	return c == '.' || c == ',' || c == '!' || c == '?' || c == ';' || c == ':'
}

func (lexer) isArticle(w string) bool {
	return w == "a" || w == "an" || w == "the"
}
