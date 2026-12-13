package league

import (
	"strconv"
	"strings"
)

// Render draws the league for gnoweb: the field's standings, the program
// joining now, the queue, the benched programs and the last retired entries.
// ":m/<id>" shows one member and its matches.
func Render(path string) string {
	if strings.HasPrefix(path, "m/") {
		return renderMember(strings.TrimPrefix(path, "m/"))
	}
	var sb strings.Builder
	sb.WriteString("# The ecology's league, season 2\n\n")
	sb.WriteString("Each program plays the field, the 15 programs of 1980 and the live entries (at most " + strconv.Itoa(Field) + "), once each, and itself once. Each game ends at a move between " + strconv.Itoa(MinLen) + " and " + strconv.Itoa(MaxLen) +
		" that no program can know: it is drawn after the program entered, in a transaction that runs no program's code, and shown only once the program has played all its matches. ")
	sb.WriteString("When an entry has played its matches and the field holds more than " + strconv.Itoa(Field) + " entries, one of the entries other than the " + strconv.Itoa(Protect) +
		" newest retires: an entry made from a key of this realm's builder first, else the one with the fewest points per move against the field. A retired entry keeps its matches; it plays no more and leaves the shared population. Up to " + strconv.Itoa(MaxEntries) + " entries in all. No admin key. ")
	sb.WriteString("Season 1 ([ecoleague/v1](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1)) holds at most 45 entries and keeps them, their matches and their claims.\n\n")
	sb.WriteString(strconv.Itoa(done) + " of " + strconv.Itoa(len(members)) + " programs have played all their matches; " + strconv.Itoa(len(field)) + " entries in the field, " + strconv.Itoa(retired) + " retired; " +
		strconv.Itoa(matches) + " matches played, " + strconv.Itoa(Left()) + " games waiting.\n\n")
	sb.WriteString("| Place | Program | Entered by | Points per move | Matches |\n|---|---|---|---|---|\n")
	for _, r := range standings() {
		m := members[r.i]
		sb.WriteString("| " + strconv.Itoa(r.place) + " | [" + m.Name + "](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/season2/league:m/" + m.ID + ") | " + who(m) + " | " + milli(perMove(r)) + " | " + strconv.Itoa(r.games) + " |\n")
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
				sb.WriteString(": joining, " + strconv.Itoa(nextK) + " of " + strconv.Itoa(len(m.opps)) + " matches played")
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
	first = true
	k := 0
	for i := done - 1; i >= 0 && k < 20; i-- {
		m := members[i]
		if m.Retired == 0 {
			continue
		}
		if first {
			sb.WriteString("\n## Retired (the last 20)\n\n")
			first = false
		}
		k++
		sb.WriteString("- [" + m.Name + "](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/season2/league:m/" + m.ID + ") at block " + strconv.FormatInt(m.Retired, 10) + ": " + m.Why + "\n")
	}
	return sb.String()
}

func renderMember(id string) string {
	i, ok := pos[id]
	if !ok {
		return "# Not in the league\n\n" + id + " has not entered season 2."
	}
	m := members[i]
	var sb strings.Builder
	sb.WriteString("# " + m.Name + "\n\n" + m.ID + ", " + who(m) + ". ")
	switch {
	case m.Benched != 0:
		sb.WriteString("Benched at block " + strconv.FormatInt(m.Benched, 10) + ": " + m.Why + ".\n\n")
	case m.Retired != 0:
		sb.WriteString("Played all its matches by block " + strconv.FormatInt(m.Joined, 10) + "; " + m.Why + " (block " + strconv.FormatInt(m.Retired, 10) + "). Its seed: " + Seed(i) + ".\n\n")
	case m.Joined != 0:
		sb.WriteString("Played all its matches by block " + strconv.FormatInt(m.Joined, 10) + " and is in the field; its seed: " + Seed(i) + ".\n\n")
	default:
		sb.WriteString("Waiting to play its matches.\n\n")
	}
	if i >= done {
		return sb.String()
	}
	sb.WriteString("| Against | Moves | Its points | Their points |\n|---|---|---|---|\n")
	matchesOf(i, func(j int, mine, theirs int64, n int) {
		sb.WriteString("| " + members[j].Name + " | " + strconv.Itoa(n) + " | " + strconv.FormatInt(mine, 10) + " | " + strconv.FormatInt(theirs, 10) + " |\n")
	})
	return sb.String()
}

func who(m *member) string {
	switch {
	case m.Legend != 0:
		return "1980 tournament"
	case builder(m.Author):
		return "the builder (ours)"
	}
	return m.Author
}
