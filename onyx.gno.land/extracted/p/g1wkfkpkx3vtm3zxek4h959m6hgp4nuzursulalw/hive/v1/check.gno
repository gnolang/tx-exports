package hive

import (
	"errors"
	"strings"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/wordlist/v1"
)

// MinLen is the shortest accepted word.
const MinLen = 4

// PangramBonus is added to the score of a word that uses all seven letters.
const PangramBonus = 7

var (
	ErrTooShort  = errors.New("too short (4 letters minimum)")
	ErrBadLetter = errors.New("uses a letter that is not in the hive")
	ErrNoCenter  = errors.New("is missing the center letter")
	ErrNotWord   = errors.New("is not in the word list")
)

// rules are checked in order; the first one a word breaks is its error.
var rules = []struct {
	broken func(p Puzzle, w string) bool
	err    error
}{
	{func(_ Puzzle, w string) bool { return len(w) < MinLen }, ErrTooShort},
	{func(p Puzzle, w string) bool { return strings.Trim(w, p.Letters()) != "" }, ErrBadLetter},
	{func(p Puzzle, w string) bool { return strings.IndexByte(w, p.Center) < 0 }, ErrNoCenter},
	{func(_ Puzzle, w string) bool { return !wordlist.Has(w) }, ErrNotWord},
}

// Check validates w against p and the word list and returns its points.
// It returns a non-nil error naming the first rule broken.
func Check(p Puzzle, w string) (points int, pangram bool, err error) {
	for _, r := range rules {
		if r.broken(p, w) {
			return 0, false, r.err
		}
	}
	pangram = isPangram(p, w)
	return score(w, pangram), pangram, nil
}

func isPangram(p Puzzle, w string) bool {
	for _, c := range p.Letters() {
		if strings.IndexRune(w, c) < 0 {
			return false
		}
	}
	return true
}

func score(w string, pangram bool) int {
	n := len(w)
	if n == MinLen {
		n = 1
	}
	if pangram {
		n += PangramBonus
	}
	return n
}
