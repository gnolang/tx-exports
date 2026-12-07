package taverntales

import (
	"strconv"
	"strings"
)

// inlineText neutralizes user-supplied text (titles, tale lines) for
// safe display inside the realm's own markdown: line breaks are folded
// to spaces and markdown control characters are escaped, so a patron's
// line cannot break out of its list item or forge headings/links.
// The realm deliberately has no external package dependencies (stdlib
// only) so it deploys as one self-contained addpkg; see PLAN.md for
// the note on swapping this for gno.land/p/nt/markdown/sanitize/v0.
func inlineText(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '>', '|', '<':
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// selfPath is this realm's own path on the network it is deployed to.
// The deploy runbook (PLAN.md) rewrites it to the address-based
// namespace (gno.land/r/<deployer-address>/taverntales) before addpkg.
const selfPath = "gno.land/r/g1j6xq0dhrkmqnr20xc4llyyc4duqll4pc6zxcy9/taverntales"

// Render serves the tavern's pages on gnoweb:
//
//	""          the hall: every tale, open and sealed, plus the board
//	"tale/<id>" one tale, line by line, with its storytellers
//	"board"     the storyteller leaderboard
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "board":
		return renderBoard()
	case strings.HasPrefix(path, "tale/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "tale/"))
		if err != nil {
			return "# Tavern Tales\n\nNo such tale.\n"
		}
		return renderTale(id)
	default:
		return "# Tavern Tales\n\nNo such page in the tavern.\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Tales\n\n")
	b.WriteString("Pull up a stool. The patrons of this tavern tell tales together, " +
		"one line at a time — no storyteller may speak twice in a row, and a tale " +
		"is sealed once it reaches " + strconv.Itoa(maxLinesPerTale) + " lines.\n\n")
	b.WriteString("Open a tale or continue one with `OpenTale` / `AddLine` " +
		"(see the realm's help page). Every line below is a real on-chain transaction.\n\n")

	if len(tales) == 0 {
		b.WriteString("No tales yet. The fire is lit — open the first one.\n")
		return b.String()
	}

	b.WriteString("## Tales by the fire\n\n")
	for i, t := range tales {
		id := i + 1
		state := "being told"
		if t.Complete {
			state = "sealed"
		}
		b.WriteString("- [" + inlineText(t.Title) + "](/r/" +
			strings.TrimPrefix(selfPath, "gno.land/r/") + ":tale/" + strconv.Itoa(id) + ")" +
			" — " + strconv.Itoa(len(t.Lines)) + "/" + strconv.Itoa(maxLinesPerTale) +
			" lines, " + state + "\n")
	}
	b.WriteString("\n[The storyteller board](/r/" +
		strings.TrimPrefix(selfPath, "gno.land/r/") + ":board)\n")
	return b.String()
}

func renderTale(id int) string {
	if id < 1 || id > len(tales) {
		return "# Tavern Tales\n\nNo such tale.\n"
	}
	t := tales[id-1]
	var b strings.Builder
	b.WriteString("# " + inlineText(t.Title) + "\n\n")
	b.WriteString("Opened by " + t.Opener.String() + " · " +
		strconv.Itoa(len(t.Lines)) + "/" + strconv.Itoa(maxLinesPerTale) + " lines")
	if t.Complete {
		b.WriteString(" · **sealed**\n\n")
	} else {
		b.WriteString(" · still being told — add the next line with `AddLine`\n\n")
	}
	for i, ln := range t.Lines {
		b.WriteString(strconv.Itoa(i+1) + ". " + inlineText(ln.Text) +
			" — *" + ln.Author.String() + "*\n")
	}
	return b.String()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🏆 Storyteller Board\n\n")
	if len(storyteller) == 0 {
		b.WriteString("No one has spoken yet.\n")
		return b.String()
	}
	// Rank by lines told, most first; stable for ties (first to reach
	// the count keeps the higher seat), matching TopStoryteller.
	ranked := make([]address, len(storyteller))
	copy(ranked, storyteller)
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && lineCounts[ranked[j]] > lineCounts[ranked[j-1]]; j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	for i, addr := range ranked {
		b.WriteString(strconv.Itoa(i+1) + ". " + addr.String() +
			" — " + strconv.Itoa(lineCounts[addr]) + " lines\n")
	}
	return b.String()
}
