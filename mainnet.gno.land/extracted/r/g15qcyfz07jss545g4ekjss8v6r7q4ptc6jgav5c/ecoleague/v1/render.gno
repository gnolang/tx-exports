package ecoleague

import (
	"strconv"
	"strings"
)

// Render draws the league for gnoweb: the standings, the program joining now
// and the queue. ":m/<id>" shows one member and its matches.
func Render(path string) string {
	if strings.HasPrefix(path, "m/") {
		return renderMember(strings.TrimPrefix(path, "m/"))
	}
	var sb strings.Builder
	sb.WriteString("# The ecology's league\n\n")
	sb.WriteString("Every program plays every other once, and itself once. Each match ends at a move between " + strconv.Itoa(MinLen) + " and " + strconv.Itoa(MaxLen) +
		" that no program can know: it is drawn after the program entered, in a transaction that runs no program's code, from the block time and a running hash this realm keeps to itself, and it is shown only once the program has played all its matches. No admin key. ")
	sb.WriteString("The population of these programs evolves in [the ecology](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v1).\n\n")
	sb.WriteString(strconv.Itoa(done) + " of " + strconv.Itoa(len(members)) + " programs have played all their matches; " + strconv.Itoa(matches) + " matches played, " + strconv.Itoa(Left()) + " waiting.\n\n")
	sb.WriteString("| Place | Program | Entered by | Points per move | Matches |\n|---|---|---|---|---|\n")
	for _, r := range standings() {
		m := members[r.i]
		sb.WriteString("| " + strconv.Itoa(r.place) + " | [" + m.Name + "](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1:m/" + m.ID + ") | " + who(m) + " | " + milli(perMove(r)) + " | " + strconv.Itoa(r.games) + " |\n")
	}
	if done < len(members) {
		sb.WriteString("\n## Queue\n\n")
		for i := done; i < len(members); i++ {
			m := members[i]
			if m.Benched != 0 {
				continue
			}
			sb.WriteString("- " + m.Name + " (" + m.ID + ", " + who(m) + ")")
			if i == done && m.Drawn != 0 {
				sb.WriteString(": joining, " + strconv.Itoa(nextJ) + " of " + strconv.Itoa(i+1) + " matches played")
			}
			sb.WriteString("\n")
		}
	}
	first := true
	for _, m := range members {
		if m.Benched == 0 {
			continue
		}
		if first {
			sb.WriteString("\n## Benched\n\n")
			first = false
		}
		sb.WriteString("- " + m.Name + " (" + m.ID + ") at block " + strconv.FormatInt(m.Benched, 10) + ": " + m.Why + "\n")
	}
	return sb.String()
}

func renderMember(id string) string {
	i, ok := pos[id]
	if !ok {
		return "# Not in the league\n\n" + id + " has not entered."
	}
	m := members[i]
	var sb strings.Builder
	sb.WriteString("# " + m.Name + "\n\n" + m.ID + ", " + who(m) + ". ")
	switch {
	case m.Benched != 0:
		sb.WriteString("Benched at block " + strconv.FormatInt(m.Benched, 10) + ": " + m.Why + ".\n\n")
	case m.Joined != 0:
		sb.WriteString("Played all its matches by block " + strconv.FormatInt(m.Joined, 10) + "; its seed: " + Seed(i) + ".\n\n")
	default:
		sb.WriteString("Waiting to play its matches.\n\n")
	}
	if i >= done {
		return sb.String()
	}
	sb.WriteString("| Against | Moves | Its points | Their points |\n|---|---|---|---|\n")
	for j := 0; j < done; j++ {
		p, n := cell(i, j)
		q, _ := cell(j, i)
		if n == 0 {
			continue
		}
		sb.WriteString("| " + members[j].Name + " | " + strconv.Itoa(n) + " | " + strconv.FormatInt(p, 10) + " | " + strconv.FormatInt(q, 10) + " |\n")
	}
	return sb.String()
}

func who(m *member) string {
	switch {
	case m.Legend != 0:
		return "1980 tournament"
	case ours(m):
		return "the builder (ours)"
	}
	return m.Author
}

// milli formats x/1e6 with three decimals.
func milli(x int64) string {
	x = (x + 500) / 1000
	f := strconv.FormatInt(x%1000, 10)
	for len(f) < 3 {
		f = "0" + f
	}
	return strconv.FormatInt(x/1000, 10) + "." + f
}
