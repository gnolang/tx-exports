package future

import (
	"strconv"
	"strings"
)

// Render draws the latest round for gnoweb.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# The open round, with an unknown end\n\n")
	sb.WriteString("Every match of the [second realm](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second) lasts exactly 200 moves, so a program that counts moves can betray on the last ones and never be paid back (Stein and Rapoport, a 1980 program, defects on the last two). ")
	sb.WriteString("Axelrod's own second tournament (1980) ended each match at a random move for that reason. Here every match ends at a move between " + strconv.Itoa(MinLen) + " and " + strconv.Itoa(MaxLen) + ", each equally likely, drawn from the seed of the block that starts the round, after the field is closed. ")
	sb.WriteString("The moves are the second realm's own (its free `Match` query); only the moves up to the end count. Places go by points per move.\n\n")
	sb.WriteString("The field is the second realm's: the 15 programs of 1980 and every entrant that has finished its arena challenge. Anyone may `Start` a round when there are new entrants and play it with `Step`.\n\n")
	if len(rounds) == 0 {
		sb.WriteString("No round has been played yet. " + strconv.Itoa(Waiting()) + " program(s) waiting.\n")
		return sb.String()
	}
	r := rounds[len(rounds)-1]
	if !r.Done {
		sb.WriteString("## Round " + strconv.Itoa(r.N) + " is being played\n\n" + strconv.Itoa(r.Next) + " of " + strconv.Itoa(r.Total) + " matches played, started at block " + strconv.FormatInt(r.StartHeight, 10) + ".\n\n")
		if r.N == 1 {
			return sb.String()
		}
		r = rounds[len(rounds)-2]
	}
	sb.WriteString("## Round " + strconv.Itoa(r.N) + "\n\n")
	sb.WriteString(strconv.Itoa(len(r.field)) + " programs, " + strconv.Itoa(r.Total) + " matches, blocks " + strconv.FormatInt(r.StartHeight, 10) + " to " + strconv.FormatInt(r.DoneHeight, 10) + ", seed " + strconv.FormatUint(r.Seed, 16) + ".\n\n")
	sb.WriteString("| Place | Program | Entered by | Points per 200 moves |\n|---:|---|---|---:|\n")
	for _, m := range ranked(r) {
		by := "1980"
		if m.Author != "" {
			by = "[" + short(m.Author) + "](/r/" + strings.TrimPrefix(m.ID, "gno.land/r/") + ")"
		}
		pl := strconv.Itoa(m.Place)
		if m.Out {
			pl = "set aside"
		}
		sb.WriteString("| " + pl + " | " + esc(m.Name) + " | " + by + " | " + per200(m) + " |\n")
	}
	sb.WriteString("\n" + strconv.Itoa(Waiting()) + " new program(s) waiting for the next round.\n")
	return sb.String()
}

// per200 is points per 200 counted moves, one decimal.
func per200(m *member) string {
	if m.Moves == 0 {
		return "-"
	}
	x := (m.Score*2000 + m.Moves/2) / m.Moves
	return strconv.FormatInt(x/10, 10) + "." + strconv.FormatInt(x%10, 10)
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:8] + "..." + addr[len(addr)-4:]
}

func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "*", "\\*", "_", "\\_", "`", "\\`")
	return r.Replace(s)
}
