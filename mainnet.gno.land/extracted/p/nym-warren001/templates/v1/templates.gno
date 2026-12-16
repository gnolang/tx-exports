package templates

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
)

// maxProp is the longest scene prop name kit.Validate accepts in a scene
// change.
const maxProp = 12

// Walk moves the player through an exit the room has. A room that declares
// the "go" verb receives every movement command, so it ends its chain with
// Walk to keep its ungated exits working:
//
//	if r, ok := gate.Handle(ctx); ok { return r }
//	if r, ok := templates.Walk(ctx); ok { return r }
//
// Walk handles "go <dir>" only when dir is one of ctx.Exits and leaves every
// other command, including "go" somewhere that is not an exit, to the room.
func Walk(ctx kit.Ctx) (kit.Reply, bool) {
	if dir := goal(ctx); dir != "" && ctx.HasExit(dir) {
		return kit.Reply{}.Go(dir), true
	}
	return kit.Reply{}, false
}

// goal is the exit a "go" command aims at, or "". The grammar puts the
// canonical direction first ("n" and "go n" both arrive as go [north]).
// Walk and every gate read the target through this one function: if they
// disagreed, "go through trapdoor" could slip past a gate on "trapdoor" and
// out through Walk.
func goal(ctx kit.Ctx) string {
	if ctx.Verb != "go" {
		return ""
	}
	return ctx.Arg(0)
}

// exitWord reports whether s names an exit the way the world does: a word
// of at most kit.MaxExitName bytes, and not one of the abbreviations
// n, s, e, w, ne, nw, se, sw, u and d. The world names a dug exit, and the
// grammar names the exit a "go" aims at (goal), by its full direction
// ("north"), so a gate on "n" would never match a move and would leave its
// way open without a word.
func exitWord(s string) bool {
	switch s {
	case "n", "s", "e", "w", "ne", "nw", "se", "sw", "u", "d":
		return false
	}
	return kit.IsWord(s, kit.MaxExitName)
}

// through moves the player through exit. A gate may name an exit the room
// has not dug yet (or has since undug), and kit.Validate refuses a Move
// through a missing exit, so that case gets the world's own refusal instead.
func through(ctx kit.Ctx, exit string) kit.Reply {
	if !ctx.HasExit(exit) {
		return kit.Say("You can't go that way.")
	}
	return kit.Reply{}.Go(exit)
}

// pick finds an item of kind ("" = any kind) minted by issuer ("" = any
// issuer): first among the items the command named, then, if heldToo, among
// everything the player holds. Only a named item may be consumed: kit.Validate
// rejects a Take of anything else.
func pick(ctx kit.Ctx, issuer, kind string, heldToo bool) (kit.ItemRef, bool) {
	if it, ok := ctx.NamedFrom(issuer, kind); ok {
		return it, true
	}
	if heldToo {
		for _, it := range ctx.Held {
			if (kind == "" || it.Kind == kind) && (issuer == "" || it.Issuer == issuer) {
				return it, true
			}
		}
	}
	return kit.ItemRef{}, false
}

// --- Words -----------------------------------------------------------------
//
// Templates compare what players type with what authors wrote on every
// command, so these helpers are single byte or rune loops with fast paths
// for text that is already plain. The general-purpose route (strings.ToLower,
// a strings.Builder, strings.Fields, strings.Join) costs several times the
// gas in the VM.

// refers reports whether args name any of things. A thing is reached by its
// last word, so "talk to sage" and "talk to old sage" both reach "the Old
// Sage". An argument matches that word either as words would write it
// ("oleary") or as the grammar delivers it ("o'leary"), so arguments, nearly
// always plain already, are compared without being re-read. Empty things are
// skipped.
func refers(args []string, things ...string) bool {
	for _, thing := range things {
		word, tok := thing, thing
		if !plain(thing) {
			ws := words(thing)
			if len(ws) == 0 {
				continue
			}
			word, tok = ws[len(ws)-1], lastToken(thing)
		} else if thing == "" {
			continue
		}
		for _, a := range args {
			if a == word || a == tok {
				return true
			}
		}
	}
	return false
}

// lastToken is the last word of s as the grammar delivers words: split on
// spaces, lowercased, trailing .,!?;: stripped.
func lastToken(s string) string {
	end := len(s)
	for end > 0 && strings.IndexByte(" .,!?;:", s[end-1]) >= 0 {
		end--
	}
	start := end
	for start > 0 && s[start-1] != ' ' {
		start--
	}
	tok := []byte(s[start:end])
	for i, c := range tok {
		if c >= 'A' && c <= 'Z' {
			tok[i] = c + 'a' - 'A'
		}
	}
	return string(tok)
}

// plain reports whether s is already a single word as words produces them
// (lowercase letters and digits), as exits, props and the grammar's
// arguments nearly always are.
func plain(s string) bool {
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return false
		}
	}
	return true
}

// words splits s into lowercase words for comparison. Apostrophes vanish
// ("it's" is "its"), every other punctuation mark separates words, and the
// articles a, an and the are dropped (as the grammar drops them from
// ctx.Args). Authors' text and players' words both go through it, so they
// compare equal however either was capitalized or punctuated.
func words(s string) []string {
	var out []string
	var w []byte
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			w = append(w, byte(r))
		case r >= 'A' && r <= 'Z':
			w = append(w, byte(r)+'a'-'A')
		case r == '\'' || r == '‘' || r == '’':
			// dropped, so "it's" and "its" agree
		case r > 0x7f && !strings.ContainsRune(wideMarks, r):
			w = append(w, strings.ToLower(string(r))...) // letters of other scripts are kept
		default:
			out = appendWord(out, w)
			w = w[:0]
		}
	}
	return appendWord(out, w)
}

// wideMarks are the non-ASCII characters that separate words: punctuation,
// and every space unicode.IsSpace knows beyond ASCII, because the grammar
// splits arguments on those. (Listing them costs less than importing
// unicode, whose tables would load with this package.)
const wideMarks = "“”«»„…–—¡¿·•" +
	"\u0085\u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006" +
	"\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000"

// appendWord appends w to out unless it is empty or an article.
func appendWord(out []string, w []byte) []string {
	switch string(w) {
	case "", "a", "an", "the":
		return out
	}
	return append(out, string(w))
}

// phrase is the words of all args, in order.
func phrase(args []string) []string {
	var out []string
	for _, a := range args {
		if plain(a) && a != "a" && a != "an" && a != "the" {
			out = append(out, a)
		} else {
			out = append(out, words(a)...)
		}
	}
	return out
}

// same reports whether two word lists are equal.
func same(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// flagKey derives a flag key "<prefix><name>" that always passes
// kit.IsWord(key, kit.MaxFlagKey); prefix must start with a letter and end
// in '-'. name is reduced to its words joined by '-', so ("door-", "north")
// gives "door-north" and ("talk-", "the Old Sage") gives "talk-old-sage".
// When that is too long, or name has letters a key cannot hold (other
// scripts), the key keeps a readable head and ends in four hex digits of
// sha256 of the words, so such names still get keys of their own.
func flagKey(prefix, name string) string {
	if plain(name) && len(prefix)+len(name) <= kit.MaxFlagKey && name != "a" && name != "an" && name != "the" {
		if name == "" {
			return prefix[:len(prefix)-1]
		}
		return prefix + name // an exit, a prop, a one-word noun: the usual case
	}
	ws := words(name)
	key := []byte(prefix[:len(prefix)-1])
	exact := true
	for _, w := range ws {
		sep := len(key)
		key = append(key, '-')
		for i := 0; i < len(w); i++ {
			if w[i] < 0x80 {
				key = append(key, w[i])
			} else {
				exact = false // a key has no room for other scripts
			}
		}
		if len(key) == sep+1 { // nothing of this word fits in a key
			key = key[:sep]
		}
	}
	if exact && len(key) <= kit.MaxFlagKey {
		return string(key)
	}
	if len(key) > kit.MaxFlagKey-5 {
		key = key[:kit.MaxFlagKey-5]
		for key[len(key)-1] == '-' { // the prefix starts with a letter, so this stops
			key = key[:len(key)-1]
		}
	}
	sum := sha256.Sum256([]byte(strings.Join(ws, " ")))
	return string(key) + "-" + hex.EncodeToString(sum[:2])
}

// --- Items -----------------------------------------------------------------

// checkGrant panics if g would make kit.Validate refuse the reply that mints
// it. That is the author's mistake, so it is reported here, naming the
// template, rather than as the world's refusal of the whole reply. g's text
// needs no check: reward cleans it.
func checkGrant(g kit.Grant, typ, name string) {
	if g.Kind != "" && !kit.IsWord(g.Kind, kit.MaxKind) {
		fail(typ, name, "item kind "+quote(g.Kind)+" must be a word of at most 16 bytes")
	}
}

// reward prepares an item a template mints. A Grant without a Kind means
// "no item". The display text is cleaned and defaulted, so sloppy prose can
// never make a reply invalid.
func reward(g kit.Grant, typ, name string) (kit.Grant, bool) {
	if g.Kind == "" {
		return g, false
	}
	checkGrant(g, typ, name)
	g.Name = orElse(clean(g.Name, kit.MaxItemName), g.Kind)
	g.Note = clean(g.Note, kit.MaxItemNote)
	return g, true
}

// clean is kit.Clean(s, max) with a fast path for text that is already
// clean, as authors' text nearly always is: printable ASCII that fits, with
// no surrounding spaces, which kit.Clean would return unchanged.
func clean(s string, max int) string {
	if len(s) <= max && (s == "" || s[0] != ' ' && s[len(s)-1] != ' ') {
		i := 0
		for i < len(s) && s[i] >= 0x20 && s[i] < 0x7f {
			i++
		}
		if i == len(s) {
			return s
		}
	}
	return kit.Clean(s, max)
}

// give mints g for the player and says so.
func give(r kit.Reply, g kit.Grant, line string) kit.Reply {
	return r.Give(g.Kind, g.Name, g.Note).Then(line)
}

// itemName is an item's display name, falling back to its kind.
func itemName(it kit.ItemRef) string { return orElse(it.Name, it.Kind) }

// --- Text --------------------------------------------------------------------

// fail panics on a configuration mistake: `templates: Door "north": ...`.
func fail(typ, name, problem string) {
	panic("templates: " + typ + " " + quote(name) + ": " + problem)
}

// orElse returns s, or def when s is empty.
func orElse(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

// sentence capitalizes the first letter of s, for messages that begin with
// an author's name such as "the Warden".
func sentence(s string) string {
	if s != "" && s[0] >= 'a' && s[0] <= 'z' {
		return string(s[0]-'a'+'A') + s[1:]
	}
	return s
}

// an prefixes word with "a" or "an".
func an(word string) string {
	if word != "" && strings.IndexByte("aeiou", word[0]) >= 0 {
		return "an " + word
	}
	return "a " + word
}

// theList renders names as "the a", "the a and the b", "the a, the b and the c".
func theList(names []string) string {
	s := ""
	for i, n := range names {
		switch {
		case i == 0:
		case i == len(names)-1:
			s += " and "
		default:
			s += ", "
		}
		s += "the " + n
	}
	return s
}

func index(xs []string, x string) int {
	for i, s := range xs {
		if s == x {
			return i
		}
	}
	return -1
}

func quote(s string) string { return "\"" + s + "\"" }
