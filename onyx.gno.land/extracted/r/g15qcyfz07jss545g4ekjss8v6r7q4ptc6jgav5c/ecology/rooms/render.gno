package rooms

import (
	"strconv"
	"strings"

	eco2 "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2"
	nrep "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/replay"
)

// Render: "" lists the rooms, newest first; "<id>" is one room's entries ranked by their replays.
func Render(path string) string {
	if path == "" {
		return list()
	}
	i, ok := byID[path]
	if !ok {
		return "# No room " + md(path) + "\n\n[Every room](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/rooms)\n"
	}
	return page(rooms[i], eco2.BoardJSON(), nrep.BoardJSON())
}

func list() string {
	var b strings.Builder
	b.WriteString("# Class rooms\n\n")
	b.WriteString("A room collects the entries of one class or group and ranks them by the replays of 1980 the chain played for each of them, ")
	b.WriteString("in the clean world and in the noisy world (1% of moves misread). A room stores only names and realm paths; its page reads the results when it is shown.\n\n")
	if len(rooms) == 0 {
		b.WriteString("No room yet.\n")
		return b.String()
	}
	b.WriteString("| Room | Entries | Created at block |\n|---|---:|---:|\n")
	for i := len(rooms) - 1; i >= 0 && i >= len(rooms)-100; i-- {
		r := rooms[i]
		b.WriteString("| [" + md(r.Name) + "](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/rooms:" + r.ID + ") | " + strconv.Itoa(len(r.Entries)) + " | " + strconv.FormatInt(r.Height, 10) + " |\n")
	}
	return b.String()
}

func page(r *room, clean, noisy string) string {
	var b strings.Builder
	b.WriteString("# " + md(r.Name) + "\n\n")
	b.WriteString("Room `" + r.ID + "`, created at block " + strconv.FormatInt(r.Height, 10) + " by `" + string(r.Creator) + "`. ")
	b.WriteString(strconv.Itoa(len(r.Entries)) + " entr" + plural(len(r.Entries), "y", "ies") + ".\n\n")
	b.WriteString("Each entry's replay of 1980: the 15 programs of 1980 and the entry from equal shares, 1,000 generations, played on chain by ")
	b.WriteString("[ecology/v2](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecology/v2) (clean) and [noisy/replay](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/replay) (1% of moves misread). ")
	b.WriteString("Ranked by the mean of the two end shares; an entry with one replay so far comes after those with two.\n\n")
	if len(r.Entries) == 0 {
		b.WriteString("No entry yet.\n")
		return b.String()
	}
	b.WriteString("| # | Entry | Clean world | Noisy world | Mean share |\n|---:|---|---|---|---:|\n")
	for k, x := range Rank(r.Entries, clean, noisy) {
		name := x.Name
		if name == "" {
			name = x.Path[strings.LastIndex(x.Path, "/")+1:]
		}
		n := cell(x.Noisy, x.NoisyRank, x.NoisyExtinct)
		if x.NoisyReentry {
			n += " (the builder's re-entry of the same code)"
		}
		mean := "–"
		if s := score(x); s >= 0 {
			mean = pct(s)
		}
		b.WriteString("| " + strconv.Itoa(k+1) + " | [" + md(name) + "](/r/" + x.Path[len("gno.land/r/"):] + ") | " + cell(x.Clean, x.CleanRank, x.CleanExtinct) + " | " + n + " | " + mean + " |\n")
	}
	return b.String()
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
