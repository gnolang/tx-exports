// Package hive holds the pure rules of Spellcask: the puzzle schedule,
// word validation, scoring and ranks. It keeps no state.
package hive

import "strconv"

// Puzzle is one day's seven letters and its precomputed answer totals.
type Puzzle struct {
	Number   int    // 1-based puzzle number shown to players
	Center   byte   // required letter
	Outer    string // the other six letters, sorted
	MaxScore int    // precomputed offline against wordlist
	Words    int    // number of accepted answers
	Pangrams int    // number of answers using all seven letters
}

const recordLen = 14 // see schedule

// Count returns the number of scheduled puzzles.
func Count() int { return (len(schedule) - 1) / recordLen }

// ForDay returns the puzzle for day index d (d >= 0, day 0 = launch day).
// Puzzles repeat after Count() days; Number keeps counting.
func ForDay(d int) Puzzle {
	if d < 0 {
		panic("hive: negative day")
	}
	r := schedule[1+d%Count()*recordLen:]
	return Puzzle{
		Number:   d + 1,
		Center:   r[0],
		Outer:    r[1:7],
		MaxScore: atoi(r[7:10]),
		Words:    atoi(r[10:12]),
		Pangrams: atoi(r[12:13]),
	}
}

// Letters returns all seven letters, center first.
func (p Puzzle) Letters() string { return string(p.Center) + p.Outer }

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		panic("hive: corrupt schedule: " + err.Error())
	}
	return n
}
