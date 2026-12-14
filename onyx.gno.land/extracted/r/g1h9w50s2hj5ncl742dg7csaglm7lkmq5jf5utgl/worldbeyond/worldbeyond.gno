// Package worldbeyond records a player's progress through eight chambers.
// Each chamber is a small Go/Gno puzzle whose numbers depend on the player's
// address, so one player's answer does not fit another.
package worldbeyond

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	chambers  = 8
	maxRecent = 10
)

var names = [chambers]string{
	"Memory Shore", "Elemental Garden", "Gate of Decisions", "Endless Maze",
	"Function Temple", "Crystal Library", "Ancient Kingdom", "Final Realm",
}

var (
	progress  avl.Tree // address string -> int (chambers solved)
	recent    []string // latest finishers, at most maxRecent
	finishers int
)

// Solve submits the answer for the caller's next chamber.
// Only a direct wallet call is accepted.
func Solve(cur realm, chamber int, answer int) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	caller := cur.Previous().Address()
	done := Progress(caller)
	if done >= chambers {
		panic("all chambers already solved")
	}
	if chamber != done+1 {
		panic("solve chambers in order")
	}
	a, b := Params(chamber, caller)
	if answer != expected(chamber, a, b) {
		panic("wrong answer")
	}

	progress.Set(caller.String(), chamber)
	if chamber == chambers {
		finishers++
		recent = append(recent, caller.String())
		if len(recent) > maxRecent {
			recent = recent[1:]
		}
	}
	chain.Emit("ChamberSolved", "player", caller.String(), "chamber", strconv.Itoa(chamber))
}

// Progress returns how many chambers the player has solved.
func Progress(player address) int {
	done, _ := progress.Get(player.String()).(int)
	return done
}

// Params returns the two puzzle numbers for this player and chamber.
func Params(chamber int, player address) (int, int) {
	s := player.String()
	h := 0
	for i := 0; i < len(s); i++ {
		h = (h*31 + int(s[i])) % 100003
	}
	h += chamber * 17
	return 2 + h%7, 2 + (h/7)%5
}

// expected computes the value printed by each chamber's code sample.
func expected(chamber, a, b int) int {
	switch chamber {
	case 1: // variables
		return a + b*2
	case 2: // integer division
		return (a * 10) / b
	case 3: // conditions
		if a > b {
			return a - b
		}
		return a + b
	case 4: // loop with continue
		n := a + 5
		return n*(n+1)/2 - b
	case 5: // multiple return values
		return a*b - (a + b)
	case 6: // slices
		return 4*a + b
	case 7: // value and pointer receivers
		return a + b
	case 8: // persistent realm state
		return a + 3*b
	}
	panic("unknown chamber")
}

// Render shows the home page, or a passport when path is a player address.
func Render(path string) string {
	var out strings.Builder
	if path != "" {
		player := address(path)
		if !player.IsValid() {
			return "# Not found\n"
		}
		done := Progress(player)
		out.WriteString("# Passport\n\n`" + player.String() + "`\n\n")
		for i, name := range names {
			mark := "[ ]"
			if i < done {
				mark = "[x]"
			}
			out.WriteString("- " + mark + " " + name + "\n")
		}
		return out.String()
	}

	out.WriteString("# The World Beyond\n\n")
	out.WriteString("Eight chambers that teach how Gno differs from Go.\n\n")
	out.WriteString("Explorers: " + strconv.Itoa(progress.Size()) + "\n\n")
	out.WriteString("Finished all chambers: " + strconv.Itoa(finishers) + "\n\n")
	out.WriteString("## Latest finishers\n\n")
	if len(recent) == 0 {
		out.WriteString("Nobody yet.\n")
	}
	for i := len(recent) - 1; i >= 0; i-- {
		out.WriteString("- `" + recent[i] + "`\n")
	}
	return out.String()
}
