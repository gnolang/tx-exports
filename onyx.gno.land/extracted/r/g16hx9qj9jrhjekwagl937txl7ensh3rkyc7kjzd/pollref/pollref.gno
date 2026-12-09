// Package pollref is the Town Square poll: the live realm learners explore in
// Quest 1. It holds one question. Anyone can vote once, and the page shows the
// running tally.
package pollref

import (
	"errors"
	"strconv"
	"strings"
)

const Question = "What should the Gno community build next?"

var (
	Options = []string{"Games", "Tools for builders", "Community apps", "Art and music"}
	votes   = make([]int, len(Options))
	voted   = map[address]bool{} // who has already voted
	total   int
)

// Vote records one vote for option (0-based) from whoever is calling.
// It returns an error instead of panicking, so callers can react to it.
func Vote(cur realm, option int) error {
	voter := cur.Previous().Address()
	if option < 0 || option >= len(Options) {
		return errors.New("no such option: " + strconv.Itoa(option))
	}
	if voted[voter] {
		return errors.New("this address has already voted")
	}
	voted[voter] = true
	votes[option]++
	total++
	return nil
}

// HasVoted reports whether addr has voted. The questline realm uses it to
// check Quest 1.
func HasVoted(addr address) bool { return voted[addr] }

// Votes returns a copy of the tally, one number per option.
func Votes() []int {
	out := make([]int, len(votes))
	copy(out, votes)
	return out
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Town Square poll\n\n")
	b.WriteString("**" + Question + "**\n\n")
	for i, opt := range Options {
		b.WriteString("- " + strconv.Itoa(i) + ". " + opt + ": " + strconv.Itoa(votes[i]) + " vote")
		if votes[i] != 1 {
			b.WriteString("s")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n" + strconv.Itoa(total) + " people have voted. Each address can vote once.\n")
	return b.String()
}
