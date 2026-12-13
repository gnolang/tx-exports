package foulbrew_v2

import (
	"strconv"
	"strings"

	hr "gno.land/p/g1pz0jmxzathsvfgkykscuugcz3vjq7xg5s9p7rw/foulbrew/hiddenrole"
)

// Render: "" lists tables, "t/<id>" shows one table as an outsider sees it.
func Render(path string) string {
	if strings.HasPrefix(path, "t/") {
		id, err := strconv.ParseUint(path[2:], 10, 64)
		if err != nil || id == 0 || id >= nextID {
			return "# No such table"
		}
		return renderTable(tables[id-1])
	}
	var b strings.Builder
	b.WriteString("# Foul Brew\n\nOne gnome has spiked the ale. Nobody deals the cards, and the chain never learns who acts at night.\n\n")
	b.WriteString("| Table | Seats | Speed | Phase |\n| --- | --- | --- | --- |\n")
	for i := len(tables) - 1; i >= 0 && i >= len(tables)-50; i-- {
		t := tables[i]
		sp := "quick"
		if t.Slow {
			sp = "slow"
		}
		b.WriteString("| [" + strconv.FormatUint(t.ID, 10) + "](:t/" + strconv.FormatUint(t.ID, 10) + ") | " +
			strconv.Itoa(len(t.Seats)) + "/" + strconv.Itoa(t.Size) + " | " + sp + " | " + t.Phase.String() + " |\n")
	}
	return b.String()
}

func renderTable(t *Table) string {
	var b strings.Builder
	id := strconv.FormatUint(t.ID, 10)
	b.WriteString("# Table " + id + "\n\n")
	b.WriteString("**Phase:** " + t.Phase.String())
	if t.Round > 0 {
		b.WriteString(" · **Round:** " + strconv.Itoa(int(t.Round)))
	}
	b.WriteString(" · **Ends after block:** " + strconv.FormatInt(t.Deadline, 10) + "\n\n")
	if t.Winner != "" {
		b.WriteString("**Result:** " + t.Winner + "\n\n")
	}
	b.WriteString("| Mug | Player | State | Role | Vote | Says |\n| --- | --- | --- | --- | --- | --- |\n")
	for i, s := range t.Seats {
		state := "alive"
		if !s.Alive {
			state = "out"
		}
		role := "hidden"
		if s.Revealed {
			role = strings.TrimPrefix(strings.TrimPrefix(roleName(t.Roles[s.Slot]), "a "), "the ")
		}
		vote := ""
		if s.Vote == Skip {
			vote = "skip"
		} else if s.Vote >= 0 {
			vote = "mug " + strconv.Itoa(s.Vote)
		}
		b.WriteString("| " + strconv.Itoa(i) + " | " + s.Addr.String() + " | " + state + " | " + role + " | " + vote + " | " + escape(s.Said) + " |\n")
	}
	if t.Roles != nil {
		sp, hb := hr.Counts(t.Size)
		b.WriteString("\n**Dealt:** " + strconv.Itoa(sp) + " Spiker(s), " + strconv.Itoa(hb) + " Herbalist, " +
			strconv.Itoa(t.Size-sp-hb) + " Gnomes. Roles are public per ticket slot; which seat holds which ticket is not.\n")
	}
	if t.Phase == Night {
		b.WriteString("\n**What the chain sees tonight:** " + strconv.Itoa(t.proofs) + " of " + strconv.Itoa(t.alive()) +
			" proofs arrived. Each is a valid proof from some living seat. Not which seat, not which role.\n")
	}
	b.WriteString("\n## Log\n\n")
	for i := len(t.Log) - 1; i >= 0; i-- {
		b.WriteString("- " + t.Log[i] + "\n")
	}
	return b.String()
}

// escape keeps player text from breaking the table or injecting markdown links.
func escape(s string) string {
	r := strings.NewReplacer("|", "/", "[", "(", "]", ")", "<", "‹", ">", "›", "*", "", "_", " ", "`", "'")
	return r.Replace(s)
}
