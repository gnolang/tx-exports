package lounge

import (
	"strconv"
	"strings"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	wrapped "gno.land/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

const (
	thumbWidth = 230
	barShown   = 10 // the newest guests at the bar
	barLooked  = 50 // of the newest to come to it, some seated since
	listShown  = 20 // tables listed
	self       = "/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/lounge/v1"
	yearbook   = "/r/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/wrapped/v1"
)

// Render pages:
//
//	""    the first table with a free seat, the bar, and the other tables
//	"<n>" table n
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	n, err := strconv.Atoi(path)
	if err != nil || tableAt(n) == nil {
		return "# Not found\n"
	}
	return ufmt.Sprintf("[← The Lounge](%s)\n\n", self) + renderTable(n)
}

func renderHome() string {
	out := "# The Lounge\n\n" +
		"Nine seats at a table, one for each Season 1 persona. A table is full when all nine have shown up, " +
		"so bring the ones that are missing.\n\n" +
		ufmt.Sprintf("**%d** full · **%d** seated · **%d** at the bar\n\n", full, guests.Size()-atBar, atBar) +
		"<gno-form exec=\"Enter\">\n<gno-input name=\"line\" placeholder=\"Take your seat, with a line for the table\" />\n</gno-form>\n\n" +
		ufmt.Sprintf("You need a signature in the [yearbook](%s): Season 1 for a seat, or the [demo season](%s:demo) for the bar.\n\n", yearbook, yearbook)
	out += renderTable(open())
	if atBar > 0 {
		out += "\n## At the bar\n\n"
		n := 0
		for g, looked := newest, 0; g != nil && n < barShown && looked < barLooked; g, looked = g.prev, looked+1 {
			if g.table == 0 {
				out += "- " + g.String() + "\n"
				n++
			}
		}
	}
	if tables.Size() > 1 {
		out += "\n## Tables\n\n"
		for n := 1; n <= tables.Size() && n <= listShown; n++ {
			out += ufmt.Sprintf("- [Table %d](%s:%d) · %d of %d\n", n, self, n, len(tableAt(n).seated), seats)
		}
	}
	return out
}

// open is the first table with a free seat: every table before a full one is full, as seats fill in
// order.
func open() int {
	return full + 1
}

func renderTable(n int) string {
	t := tableAt(n)
	if t == nil {
		t = &table{}
	}
	status := ufmt.Sprintf("%d of %d", len(t.seated), seats)
	if t.full > 0 {
		status = ufmt.Sprintf("full since block %d", t.full)
	}
	out := ufmt.Sprintf("## Table %d · %s\n\n<gno-columns>\n", n, status)
	for i, id := range card.Personas() {
		if i > 0 {
			out += "\n<gno-columns-sep />\n\n"
		}
		addr, ok := t.seated[id]
		if !ok {
			out += card.Empty(id, thumbWidth) + "\n"
			continue
		}
		img := wrapped.CardOf(season, address(addr), thumbWidth)
		if img == "" { // it took its signature back; the seat stays taken
			img = card.Empty(id, thumbWidth)
		}
		out += "[" + img + "](" + yearbook + ":" + season + "/" + addr + ")\n\n" + guestOf(address(addr)).String() + "\n"
	}
	return out + "</gno-columns>\n"
}

// String is a guest's short address and line, as plain text.
func (g *guest) String() string {
	addr := g.addr.String()
	out := addr[:8] + "…" + addr[len(addr)-4:]
	if !g.hidden && strings.TrimSpace(g.line) != "" {
		out += ": " + sanitize.InlineText(g.line)
	}
	return out
}
