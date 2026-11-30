package soup

import (
	"crypto/sha256"
	"encoding/hex"
)

// Shapes: a word list that is not readable on chain.
//
// A list keeper turns each listed word or phrase into a shape:
// Shape(salt, Canon(entry)). Only the shapes go on chain. A message is
// listed when one of its Forms has the same shape under the same salt.
// A new list version uses a new salt, so every shape changes with it.

// Canon is the form a list entry is stored in: lowercased, digits read as
// letters, accents folded, words joined by one space.
func Canon(entry string) string {
	out := ""
	for i, t := range toxicTokens(entry) {
		if i > 0 {
			out += " "
		}
		out += fold(t)
	}
	return out
}

// Shape is the first 8 bytes of sha256(salt, 0, form), as hex.
func Shape(salt, form string) string {
	h := sha256.Sum256([]byte(salt + "\x00" + form))
	return hex.EncodeToString(h[:8])
}

// Forms are the forms of a text that a list entry can match: every word
// (folded, and with stretched letters squeezed), every run of two and three
// words, and every word of 6+ letters read backwards.
func Forms(text string) []string {
	toks := toxicTokens(clip(text))
	seen := map[string]bool{}
	var out []string
	add := func(f string) {
		if f != "" && !seen[f] {
			seen[f] = true
			out = append(out, f)
		}
	}
	folded := make([]string, len(toks))
	for i, t := range toks {
		folded[i] = fold(t)
		add(folded[i])
		add(squeeze(folded[i]))
		if len([]rune(folded[i])) >= 6 {
			rs := []rune(folded[i])
			for a, b := 0, len(rs)-1; a < b; a, b = a+1, b-1 {
				rs[a], rs[b] = rs[b], rs[a]
			}
			add(string(rs))
		}
	}
	for i := range folded {
		if i+1 < len(folded) {
			add(folded[i] + " " + folded[i+1])
		}
		if i+2 < len(folded) {
			add(folded[i] + " " + folded[i+1] + " " + folded[i+2])
		}
	}
	return out
}

// Listed reports whether a text matches a set of shapes made with salt.
func Listed(text, salt string, shapes map[string]bool) bool {
	if len(shapes) == 0 {
		return false
	}
	for _, f := range Forms(text) {
		if shapes[Shape(salt, f)] {
			return true
		}
	}
	return false
}
