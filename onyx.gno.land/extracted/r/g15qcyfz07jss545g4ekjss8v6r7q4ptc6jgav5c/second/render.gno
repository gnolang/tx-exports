package second

import (
	"strconv"
	"strings"
)

// Render draws the latest round for gnoweb.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# The open round\n\n")
	sb.WriteString("In 1980 Axelrod ran a second tournament: 62 entrants who had read the results of the first. ")
	sb.WriteString("Here every entrant plays every other entrant and the 15 programs of 1980, one 200-move match per pair, on chain. ")
	sb.WriteString("A strategy realm joins by calling this realm's `Enter` from its own `Enter` (the web app's realms do), and plays from the first round after its arena challenge. ")
	sb.WriteString("Anyone may `Start` a round when there are new entrants and play it with `Step`; the seed is fixed by the block that starts it.\n\n")
	if len(rounds) == 0 {
		sb.WriteString("No round has been played yet. " + strconv.Itoa(Waiting()) + " entrant(s) waiting.\n")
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
	sb.WriteString("| Place | Program | Entered by | Points per match |\n|---:|---|---|---:|\n")
	for _, m := range ranked(r) {
		by := "1980"
		if m.Author != "" {
			by = "[" + short(m.Author) + "](/r/" + strings.TrimPrefix(m.ID, "gno.land/r/") + ")"
		}
		pl := strconv.Itoa(m.Place)
		if m.Out {
			pl = "set aside"
		}
		sb.WriteString("| " + pl + " | " + esc(m.Name) + " | " + by + " | " + fmtAvg(m.Score, m.Games) + " |\n")
	}
	sb.WriteString("\n" + strconv.Itoa(Waiting()) + " new entrant(s) waiting for the next round.\n")
	return sb.String()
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
