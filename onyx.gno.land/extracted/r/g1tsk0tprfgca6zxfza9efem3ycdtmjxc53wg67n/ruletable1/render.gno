package ruletable1

import (
	"strconv"
	"strings"
)

var pairs = []string{"CC", "CD", "DC", "DD"}

// Render shows the slot: free, or the program it holds, state by state.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# A rule table of the Arena of Realms\n\n")
	sb.WriteString("A program entered as data, not code: a small finite-state machine this realm runs for the leagues ")
	sb.WriteString("(the clean league ecoleague/v1 and the noisy world's league). It starts in state 0; each state holds the chance of cooperating while in it ")
	sb.WriteString("and the state it goes to after each pair of last moves (its own, the opponent's). The table cannot change once entered.\n\n")
	if table == "" {
		sb.WriteString("This slot is free.\n")
		return sb.String()
	}
	sb.WriteString("## " + name + "\n\nEntered at block " + strconv.FormatInt(entered, 10))
	if owner != "" {
		sb.WriteString(" for " + owner)
	}
	if replaces != "" {
		sb.WriteString(", standing in for " + replaces + " while Onyx's code approvers had not enabled it")
	}
	sb.WriteString(".\n\nTable: `" + table + "`\n\n| state | chance of C | after CC | after CD | after DC | after DD |\n|---|---|---|---|---|---|\n")
	for s := 0; 9*s+8 <= len(table); s++ {
		p, _ := strconv.Atoi(table[9*s : 9*s+4])
		sb.WriteString("| " + strconv.Itoa(s) + " | " + strconv.FormatFloat(float64(p)/10, 'f', -1, 64) + "% |")
		for k := range pairs {
			sb.WriteString(" " + string(table[9*s+4+k]) + " |")
		}
		sb.WriteString("\n")
	}
	return sb.String()
}
