package stool

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"
)

const selfPath = "gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stool"
const namePath = "gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"

const timeLayout = "2006-01-02 15:04 UTC"

// Render draws the board.
// An empty path is the board. "table/<id>" is one table.
// "who/<address>" is one account's tables.
func Render(path string) string {
	now := time.Now().Unix()
	path = stoolrules.CleanPath(path)
	switch {
	case path == "":
		return renderHome(now)
	case strings.HasPrefix(path, "table/"):
		return renderTable(path[len("table/"):], now)
	case strings.HasPrefix(path, "who/"):
		return renderWho(path[len("who/"):], now)
	default:
		return "# Stool\n\nThat path is not a table or a person.\n\n[All tables](" + web(selfPath) + ")\n"
	}
}

func renderHome(now int64) string {
	var b strings.Builder
	b.WriteString("# Stool\n\n")
	b.WriteString("Pull up a stool. A table is a short public conversation with a fixed number of seats and a deadline. ")
	b.WriteString("When the deadline passes, or the host closes it, the table stops taking seats and notes.\n\n")
	b.WriteString("You sit as the account that signs the call. ")
	b.WriteString("Set a display name on [nametag](" + web(namePath) + ") if you want one; Stool reads it from that realm.\n\n")

	b.WriteString("## Open tables\n\n")
	open := sortedIDs(true, now)
	if len(open) == 0 {
		b.WriteString("No open tables.\n\n")
	} else {
		b.WriteString("| Table | Topic | Seats | Closes |\n| --- | --- | --- | --- |\n")
		limit := len(open)
		if limit > 20 {
			limit = 20
		}
		for i := 0; i < limit; i++ {
			t := find(open[i])
			b.WriteString("| [" + strconv.Itoa(t.id) + "](" + page("table/"+strconv.Itoa(t.id)) + ") | ")
			b.WriteString(t.topic + " | ")
			b.WriteString(strconv.Itoa(len(t.seats)) + "/" + strconv.Itoa(t.capacity) + " | ")
			b.WriteString(fmtTime(t.deadline) + " |\n")
		}
		if len(open) > limit {
			b.WriteString("\nShowing " + strconv.Itoa(limit) + " of " + strconv.Itoa(len(open)) + " open tables.\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Open a table](" + help("Open", "") + ")\n\n")

	b.WriteString("## Recently cooled\n\n")
	cooled := sortedIDs(false, now)
	if len(cooled) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		b.WriteString("| Table | Topic | Ended |\n| --- | --- | --- |\n")
		limit := len(cooled)
		if limit > 8 {
			limit = 8
		}
		for i := 0; i < limit; i++ {
			t := find(cooled[i])
			b.WriteString("| [" + strconv.Itoa(t.id) + "](" + page("table/"+strconv.Itoa(t.id)) + ") | ")
			b.WriteString(t.topic + " | " + fmtTime(ended(t)) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How to sit\n\n")
	b.WriteString("1. [Set a name](" + web(namePath) + "$help&func=Set) on nametag, if you want one.\n")
	b.WriteString("2. [Open](" + help("Open", "") + ") a table. You take the first seat.\n")
	b.WriteString("3. Share the table link. Someone else [joins](" + help("Join", "") + ") with the table id.\n")
	b.WriteString("4. Seated people [write](" + help("Write", "") + "). The host can [extend](" + help("Extend", "") + "), [kick](" + help("Kick", "") + "), or [close](" + help("Close", "") + ").\n\n")

	b.WriteString("## Rules\n\n")
	b.WriteString("- Seats: " + strconv.Itoa(stoolrules.MinSeats) + " to " + strconv.Itoa(stoolrules.MaxSeats) + ", including the host.\n")
	b.WriteString("- Duration: " + strconv.Itoa(stoolrules.MinMinutes) + " to " + strconv.Itoa(stoolrules.MaxMinutes) + " minutes. ")
	b.WriteString("An extension cannot push the deadline past " + strconv.Itoa(stoolrules.MaxLifeMinutes) + " minutes after the table opened.\n")
	b.WriteString("- A host can keep " + strconv.Itoa(stoolrules.MaxOpenPerHost) + " open tables.\n")
	b.WriteString("- The board stores " + strconv.Itoa(stoolrules.MaxTables) + " tables, then refuses new ones. ")
	b.WriteString("Each table holds " + strconv.Itoa(stoolrules.MaxNotes) + " notes.\n")
	b.WriteString("- Topics and notes use letters, digits, spaces, and `. , ' ! ? - : # &`.\n")
	b.WriteString("- A call has to come from an account. Another realm cannot sit as you.\n")
	return b.String()
}

func renderTable(id string, now int64) string {
	t, err := lookup(id)
	if err != "" {
		var b strings.Builder
		b.WriteString("# Stool\n\n")
		if err == errBadID {
			b.WriteString("That is not a table id.\n\n")
		} else {
			b.WriteString("No table with that id.\n\n")
		}
		b.WriteString("[All tables](" + web(selfPath) + ")\n")
		return b.String()
	}
	word := statusWord(t, now)
	var b strings.Builder
	b.WriteString("# " + t.topic + "\n\n")
	b.WriteString("**" + word + "** · table " + strconv.Itoa(t.id) + " · host " + whoLink(t.host))
	b.WriteString(" · " + strconv.Itoa(len(t.seats)) + "/" + strconv.Itoa(t.capacity) + " seats\n\n")
	b.WriteString("Opened " + fmtTime(t.opened) + " · ")
	if t.closed {
		b.WriteString("closed " + fmtTime(t.closedAt) + "\n\n")
	} else if word == "Cooled" {
		b.WriteString("cooled at " + fmtTime(t.deadline) + "\n\n")
	} else {
		b.WriteString("closes " + fmtTime(t.deadline) + "\n\n")
	}
	if word == "Open" {
		q := "id=" + strconv.Itoa(t.id)
		b.WriteString("[Join](" + help("Join", q) + ") · ")
		b.WriteString("[Leave](" + help("Leave", q) + ") · ")
		b.WriteString("[Write](" + help("Write", q) + ") · ")
		b.WriteString("[Extend](" + help("Extend", q) + ") · ")
		b.WriteString("[Kick](" + help("Kick", q) + ") · ")
		b.WriteString("[Close](" + help("Close", q) + ")\n\n")
	} else {
		b.WriteString("This table is not open.\n\n")
	}
	b.WriteString("## Seats\n\n")
	for i, s := range t.seats {
		b.WriteString(strconv.Itoa(i+1) + ". " + whoLink(s.addr))
		if s.addr == t.host {
			b.WriteString(" (host)")
		}
		b.WriteString(" · `" + s.addr.String() + "`\n")
	}
	for i := len(t.seats); i < t.capacity; i++ {
		b.WriteString(strconv.Itoa(i+1) + ". *empty*\n")
	}
	b.WriteString("\n## Notes\n\n")
	if len(t.notes) == 0 {
		b.WriteString("No notes yet.\n\n")
	} else {
		for _, n := range t.notes {
			b.WriteString("- " + whoLink(n.author) + " · " + fmtTime(n.at) + " · " + n.body + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[All tables](" + web(selfPath) + ")\n")
	return b.String()
}

func renderWho(raw string, now int64) string {
	addr := address(raw)
	if !addr.IsValid() {
		return "# Stool\n\nThat is not a gno address.\n\n[All tables](" + web(selfPath) + ")\n"
	}
	var b strings.Builder
	name := nametag.Of(addr)
	if name == "" {
		b.WriteString("# " + shortAddr(addr) + "\n\n")
		b.WriteString("No display name. Set one on [nametag](" + web(namePath) + ":" + addr.String() + ").\n\n")
	} else {
		b.WriteString("# " + name + "\n\n")
		b.WriteString("[nametag](" + web(namePath) + ":" + addr.String() + ")\n\n")
	}
	b.WriteString("`" + addr.String() + "`\n\n")
	b.WriteString("## Hosting\n\n")
	wrote := false
	for i := len(tables) - 1; i >= 0; i-- {
		t := &tables[i]
		if t.host != addr {
			continue
		}
		wrote = true
		b.WriteString("- [" + t.topic + "](" + page("table/"+strconv.Itoa(t.id)) + ") · " + statusWord(t, now) + "\n")
	}
	if !wrote {
		b.WriteString("No tables hosted.\n")
	}
	b.WriteString("\n## Sitting\n\n")
	wrote = false
	for i := len(tables) - 1; i >= 0; i-- {
		t := &tables[i]
		if t.host == addr || !seated(t, addr) {
			continue
		}
		wrote = true
		b.WriteString("- [" + t.topic + "](" + page("table/"+strconv.Itoa(t.id)) + ") · " + statusWord(t, now) + "\n")
	}
	if !wrote {
		b.WriteString("Not sitting anywhere as a guest.\n")
	}
	b.WriteString("\n[All tables](" + web(selfPath) + ")\n")
	return b.String()
}

func statusWord(t *table, now int64) string {
	if t.closed {
		return "Closed"
	}
	if now >= t.deadline {
		return "Cooled"
	}
	return "Open"
}

func ended(t *table) int64 {
	if t.closed {
		return t.closedAt
	}
	return t.deadline
}

func sortedIDs(open bool, now int64) []int {
	ids := make([]int, 0)
	for i := range tables {
		cool := isCooled(&tables[i], now)
		if open == cool {
			continue
		}
		ids = append(ids, tables[i].id)
	}
	for i := 0; i < len(ids); i++ {
		for j := i + 1; j < len(ids); j++ {
			if before(ids[j], ids[i], open) {
				ids[i], ids[j] = ids[j], ids[i]
			}
		}
	}
	return ids
}

func before(a, b int, open bool) bool {
	ta := find(a)
	tb := find(b)
	if open {
		if ta.deadline != tb.deadline {
			return ta.deadline < tb.deadline
		}
		return ta.id < tb.id
	}
	ea := ended(ta)
	eb := ended(tb)
	if ea != eb {
		return ea > eb
	}
	return ta.id > tb.id
}

func find(id int) *table {
	for i := range tables {
		if tables[i].id == id {
			return &tables[i]
		}
	}
	return nil
}

func whoLink(addr address) string {
	return "[" + label(addr) + "](" + page("who/"+addr.String()) + ")"
}

func label(addr address) string {
	name := nametag.Of(addr)
	if name == "" {
		return shortAddr(addr)
	}
	return name
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).Format(timeLayout)
}

func web(pkg string) string {
	const prefix = "gno.land"
	if len(pkg) >= len(prefix) && pkg[:len(prefix)] == prefix {
		return pkg[len(prefix):]
	}
	return pkg
}

func page(suffix string) string {
	if suffix == "" {
		return web(selfPath)
	}
	return web(selfPath) + ":" + suffix
}

func help(fn, query string) string {
	u := web(selfPath) + "$help&func=" + fn
	if query != "" {
		u += "&" + query
	}
	return u
}
