// Package wordplay is a small, reusable toolkit for five-letter word games
// on Gno.land: Wordle-style scoring (with correct duplicate-letter rules),
// hard-mode checks, packed dictionaries with binary search, salted
// commitments for commit-reveal play, emoji share grids and SVG boards.
//
// It is stateless and has no dependency on any realm, so any game can
// import it.
package wordplay

import (
	"errors"
	"strings"
)

// Game constants.
const (
	WordLen    = 5
	MaxGuesses = 6
)

// Marks, one per letter of a guess.
const (
	Hit     = 'g' // right letter, right spot (green)
	Present = 'y' // letter is in the word, elsewhere (yellow)
	Miss    = 'x' // letter is not in the word (or already used up)
)

// Solved is the mark string of a correct guess.
const Solved = "ggggg"

var (
	ErrWordLen   = errors.New("a word must be exactly 5 letters a-z")
	ErrMarks     = errors.New("marks must be 5 symbols, each g (hit), y (present) or x (miss)")
	ErrHardGreen = errors.New("hard mode: keep every green letter in place")
	ErrHardYell  = errors.New("hard mode: reuse every yellow letter")
)

// Normalize trims and lowercases w, and checks that it is exactly five
// ASCII letters.
func Normalize(w string) (string, error) {
	w = strings.ToLower(strings.TrimSpace(w))
	if len(w) != WordLen {
		return "", ErrWordLen
	}
	for i := 0; i < len(w); i++ {
		if w[i] < 'a' || w[i] > 'z' {
			return "", ErrWordLen
		}
	}
	return w, nil
}

// Score compares a guess with the answer and returns five marks.
//
// Duplicate letters follow the usual rules: greens are assigned first, and
// a letter is marked yellow only as many times as it still appears unmatched
// in the answer. For answer "abbey", guess "babes" scores "yyggx" and guess
// "bobby" scores "yxgxg": the third b turns grey because the answer has only
// two. Both inputs must already be normalized.
func Score(guess, answer string) string {
	var marks [WordLen]byte
	var left [26]int
	for i := 0; i < WordLen; i++ {
		if guess[i] == answer[i] {
			marks[i] = Hit
		} else {
			left[answer[i]-'a']++
		}
	}
	for i := 0; i < WordLen; i++ {
		if marks[i] == Hit {
			continue
		}
		c := guess[i] - 'a'
		if left[c] > 0 {
			marks[i] = Present
			left[c]--
		} else {
			marks[i] = Miss
		}
	}
	return string(marks[:])
}

// ValidMarks checks a mark string such as "gyxxg".
func ValidMarks(m string) error {
	if len(m) != WordLen {
		return ErrMarks
	}
	for i := 0; i < len(m); i++ {
		if m[i] != Hit && m[i] != Present && m[i] != Miss {
			return ErrMarks
		}
	}
	return nil
}

// IsSolved reports whether marks are all green.
func IsSolved(marks string) bool { return marks == Solved }

// CheckHard enforces hard mode: every green from earlier rounds must stay in
// place and every yellow letter must be reused. guesses and marks are the
// rounds played so far.
func CheckHard(next string, guesses, marks []string) error {
	for r := range guesses {
		g, m := guesses[r], marks[r]
		var need [26]int
		for i := 0; i < WordLen; i++ {
			switch m[i] {
			case Hit:
				if next[i] != g[i] {
					return ErrHardGreen
				}
				need[g[i]-'a']++
			case Present:
				need[g[i]-'a']++
			}
		}
		var have [26]int
		for i := 0; i < WordLen; i++ {
			have[next[i]-'a']++
		}
		for c := 0; c < 26; c++ {
			if have[c] < need[c] {
				return ErrHardYell
			}
		}
	}
	return nil
}

// Consistent reports whether candidate could still be the answer given the
// rounds played so far: scoring every earlier guess against it reproduces
// the same marks. Solvers and hint tools use it.
func Consistent(candidate string, guesses, marks []string) bool {
	for r := range guesses {
		if Score(guesses[r], candidate) != marks[r] {
			return false
		}
	}
	return true
}

// Keyboard folds all rounds into one best-known mark per letter a-z:
// Hit beats Present beats Miss; 0 means the letter was not tried yet.
func Keyboard(guesses, marks []string) [26]byte {
	var k [26]byte
	rank := func(b byte) int {
		switch b {
		case Hit:
			return 3
		case Present:
			return 2
		case Miss:
			return 1
		}
		return 0
	}
	for r := range guesses {
		for i := 0; i < WordLen; i++ {
			c := guesses[r][i] - 'a'
			if rank(marks[r][i]) > rank(k[c]) {
				k[c] = marks[r][i]
			}
		}
	}
	return k
}
