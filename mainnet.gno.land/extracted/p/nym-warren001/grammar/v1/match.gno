package grammar

import (
	"strings"
	"unicode/utf8"
)

// Mentions reports whether args, a Cmd's Args, refer to the thing called
// name whose kind is kind: an item, a prop, a person.
//
// A thing is mentioned by its noun (the last word of its name) or by its
// kind, standing first in args, right after a stopword (with to on in into
// onto from at under my your and), or right after another word of its own
// name; or by its whole name as a run of consecutive words. For a "brass
// key" of kind "key":
//
//	use brass key          // yes: "key" follows "brass"
//	unlock door with key   // yes: "key" follows "with"
//	take key               // yes: "key" comes first
//	unlock door key        // no: a "door key" is some other key
//	take rusty key         // no: so is a "rusty key"
//
// A one-word name matches wherever it appears. name is read the way Parse
// reads a command (lowercased, articles and trailing punctuation dropped), so
// a thing called "The Duke's Ring." is mentioned by "take duke's ring".
func Mentions(args []string, name, kind string) bool {
	kind = strings.ToLower(kind)
	// The world asks this about every item in reach, and nearly all of them
	// are not mentioned. Every mention involves the noun or the kind, so
	// rule those out before paying to split the whole name.
	if noun, ok := lastWord(name); ok && !has(args, noun) && !has(args, kind) {
		return false
	}
	nw := lex.words(name)
	noun := ""
	if len(nw) > 0 {
		noun = nw[len(nw)-1]
	}
	for p, a := range args {
		if a == "" || (a != noun && a != kind) {
			continue
		}
		if p == 0 || isStopword(args[p-1]) || has(nw, args[p-1]) {
			return true
		}
	}
	return hasRun(args, nw)
}

// Match returns the index of the first thing that args mention, where thing
// i is called names[i] and has kind kinds[i] ("" when kinds is shorter), or
// -1 when none is. When several are mentioned, ambiguous lists all their
// indices in order, so the caller can ask "which key?"; otherwise it is nil.
func Match(args []string, names, kinds []string) (idx int, ambiguous []int) {
	idx = -1
	for i, name := range names {
		kind := ""
		if i < len(kinds) {
			kind = kinds[i]
		}
		if !Mentions(args, name, kind) {
			continue
		}
		if idx < 0 {
			idx = i
			continue
		}
		if ambiguous == nil {
			ambiguous = []int{idx}
		}
		ambiguous = append(ambiguous, i)
	}
	return idx, ambiguous
}

// isStopword reports whether w may stand between a verb and the thing it
// acts on without saying which thing it is: "unlock door with key", "give
// key to bob", "drop my key".
func isStopword(w string) bool {
	switch w {
	case "with", "to", "on", "in", "into", "onto", "from",
		"at", "under", "my", "your", "and":
		return true
	default:
		return false
	}
}

// lastWord returns the noun of name, the last of words(name), when it can
// tell by reading only the end of name: the last word is plain ASCII and
// not an article. Otherwise ok is false and the caller must split name.
func lastWord(name string) (noun string, ok bool) {
	j := len(name)
	for j > 0 && name[j-1] <= ' ' {
		j--
	}
	i := j
	for i > 0 && name[i-1] > ' ' {
		if name[i-1] >= utf8.RuneSelf {
			return "", false
		}
		i--
	}
	noun = lex.norm(name[i:j])
	return noun, noun != "" && !lex.isArticle(noun)
}

func has(xs []string, w string) bool {
	for _, x := range xs {
		if x == w {
			return true
		}
	}
	return false
}

// hasRun reports whether run is not empty and occurs in xs as consecutive
// words.
func hasRun(xs, run []string) bool {
	if len(run) == 0 {
		return false
	}
	for i := 0; i+len(run) <= len(xs); i++ {
		if equal(xs[i:i+len(run)], run) {
			return true
		}
	}
	return false
}

func equal(a, b []string) bool {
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
