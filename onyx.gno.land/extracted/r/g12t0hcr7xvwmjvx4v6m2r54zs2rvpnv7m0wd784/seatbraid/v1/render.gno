package seatbraid

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func shortAddress(addr address) string {
	s := addr.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}

func exchangePhase(ex exchange, now int64) string {
	if ex.Settled {
		return "settled"
	}
	if now >= ex.CloseHeight {
		return "ready to settle"
	}
	return "open"
}

func movedSummary(moved, kept int) string {
	var first string
	if moved == 1 {
		first = "1 person moved."
	} else {
		first = ufmt.Sprintf("%d people moved.", moved)
	}
	var second string
	if kept == 1 {
		second = "1 kept their seat."
	} else {
		second = ufmt.Sprintf("%d kept their seats.", kept)
	}
	return first + " " + second
}

func seatRef(ex exchange, id uint8) string {
	if id < 1 || id > ex.SeatCount {
		return "-"
	}
	return ufmt.Sprintf("#%d %s", id, ex.Seats[int(id)-1].Label)
}

func choiceLabels(ex exchange, s seat) string {
	if s.ChoiceCount == 0 {
		return "keeps seat"
	}
	var out string
	for i := 0; i < int(s.ChoiceCount); i++ {
		if i > 0 {
			out += ", "
		}
		out += seatRef(ex, s.Choices[i])
	}
	return out
}

func renderCycle(ex exchange, cyc cycle) string {
	if cyc.Count < 1 {
		return "-"
	}
	if cyc.Count == 1 {
		id := cyc.Seats[0]
		return ufmt.Sprintf("#%d %s (kept)", id, ex.Seats[int(id)-1].Label)
	}
	var out string
	for k := 0; k < int(cyc.Count); k++ {
		if k > 0 {
			out += " → "
		}
		id := cyc.Seats[k]
		out += ufmt.Sprintf("#%d %s", id, ex.Seats[int(id)-1].Label)
	}
	out += " → " + seatRef(ex, cyc.Seats[0])
	return out
}

func renderHelp(reason string) string {
	var b string
	b += "# Seatbraid\n\n"
	if reason != "" {
		b += reason + "\n\n"
	}
	b += "Seatbraid helps a workshop exchange reservations when no two-way trade exists. "
	b += "Each attendee keeps their original seat unless they explicitly ranked the seat they receive.\n\n"
	b += "## Routes\n\n"
	b += "- `/r/" + RealmURLPath + "` — exchange directory\n"
	b += "- `/r/" + RealmURLPath + ":b/<host>/<slug>` — one exchange, its phase, and its seat table\n"
	b += "- `/r/" + RealmURLPath + ":b/<host>/<slug>/receipt` — cycles and the final door list\n\n"
	b += "## Companion CLI\n\n"
	b += "```text\n"
	b += "seatbraid open roster.csv --slug print-fair --title \"Print Fair\" --close-height <height>\n"
	b += "seatbraid rank <exchange-link>\n"
	b += "seatbraid settle <exchange-link>\n"
	b += "seatbraid verify <exchange-link>\n"
	b += "seatbraid export <exchange-link>\n"
	b += "```\n\n"
	b += "`verify` and `export` need no signing key.\n"
	return b
}

// renderHome renders the exchange directory. The cursor is the last key shown
// on the previous page; the tree is walked from cursor+"\x00" and at most 11
// entries are visited to display 10 and decide whether another page exists.
func renderHome(cursor string) string {
	var b string
	b += "# Seatbraid\n\n"
	b += "A workshop opens one exchange with a fixed roster. Attendees rank the seats they would "
	b += "accept in place of their own. After the deadline, anyone can settle every move atomically. "
	b += "Skipping the exchange keeps your original seat.\n\n"
	b += "The `print-fair` fixture is a four-seat walkthrough: three people trade in a cycle and one keeps their seat.\n\n"
	b += "## Exchanges\n\n"

	var rows []string
	visited := 0
	hasNext := false
	lastKey := ""
	start := ""
	if cursor != "" {
		start = cursor + "\x00"
	}
	exchanges.Iterate(start, "~", func(key string, value any) bool {
		visited++
		if visited > PageSize {
			hasNext = true
			return true
		}
		ex := value.(exchange)
		rows = append(rows, ufmt.Sprintf("| %s | [%s](/r/%s:b/%s/%s) | %s | %d | %s |",
			shortAddress(ex.Host),
			ex.Slug,
			RealmURLPath,
			ex.Host.String(),
			ex.Slug,
			ex.Title,
			ex.SeatCount,
			exchangePhase(ex, runtime.ChainHeight()),
		))
		lastKey = key
		return false
	})

	if len(rows) == 0 {
		b += "No exchanges yet. Open one with `seatbraid open`.\n"
	} else {
		b += "| Host | Slug | Title | Seats | Phase |\n"
		b += "|---|---|---|---|---|\n"
		for i := 0; i < len(rows); i++ {
			b += rows[i] + "\n"
		}
	}
	if cursor != "" {
		b += "\n[First page](/r/" + RealmURLPath + ")\n"
	}
	if hasNext && lastKey != "" {
		b += "\n[Next page](/r/" + RealmURLPath + ":page/" + lastKey + ")\n"
	}
	return b
}

func renderExchange(host address, slug string) string {
	value := exchanges.Get(exchangeKey(host, slug))
	if value == nil {
		var b string
		b += "# Exchange not found\n\n"
		b += "No exchange is registered for `" + host.String() + "/" + slug + "`.\n\n"
		b += "[Back to the directory](/r/" + RealmURLPath + ")\n"
		return b
	}
	ex := value.(exchange)
	now := runtime.ChainHeight()

	var b string
	b += "# " + ex.Title + "\n\n"
	b += "`" + ex.Host.String() + "/" + ex.Slug + "`\n\n"
	b += "- Phase: **" + exchangePhase(ex, now) + "**\n"
	b += "- Close height: " + ufmt.Sprintf("%d", ex.CloseHeight) + "\n"
	b += "- Current height: " + ufmt.Sprintf("%d", now) + "\n"
	b += "- Seats: " + ufmt.Sprintf("%d", ex.SeatCount) + "\n\n"

	if ex.Settled {
		moved := 0
		for i := 0; i < int(ex.SeatCount); i++ {
			if ex.Seats[i].Assigned != uint8(i+1) {
				moved++
			}
		}
		b += "**" + movedSummary(moved, int(ex.SeatCount)-moved) + "**\n\n"
		b += "[Open the receipt](/r/" + RealmURLPath + ":b/" + ex.Host.String() + "/" + ex.Slug + "/receipt)\n\n"
	} else if now >= ex.CloseHeight {
		b += "The exchange is ready. Any user can call `Settle` to commit the allocation.\n\n"
	} else {
		b += "Holders may rank until block " + ufmt.Sprintf("%d", ex.CloseHeight) + ". "
		b += "Any user can settle at or after that height.\n\n"
	}

	b += "## Seats\n\n"
	b += "| Seat | Holder | Label | Choices | Final | Round | Reason |\n"
	b += "|---|---|---|---|---|---|---|\n"
	for i := 0; i < int(ex.SeatCount); i++ {
		s := ex.Seats[i]
		final := "-"
		round := "-"
		reason := "-"
		if ex.Settled {
			final = seatRef(ex, s.Assigned)
			round = ufmt.Sprintf("%d", s.Round)
			if s.Assigned == uint8(i+1) {
				reason = "kept seat"
			} else {
				reason = "moved"
			}
		}
		b += ufmt.Sprintf("| %d | %s | %s | %s | %s | %s | %s |\n",
			i+1,
			shortAddress(s.Holder),
			s.Label,
			choiceLabels(ex, s),
			final,
			round,
			reason,
		)
	}
	b += "\nSeat IDs follow roster order. The organizer cannot change the roster after opening.\n"
	return b
}

func renderReceipt(host address, slug string) string {
	value := exchanges.Get(exchangeKey(host, slug))
	if value == nil {
		var b string
		b += "# Receipt not found\n\n"
		b += "No exchange is registered for `" + host.String() + "/" + slug + "`.\n\n"
		b += "[Back to the directory](/r/" + RealmURLPath + ")\n"
		return b
	}
	ex := value.(exchange)
	if !ex.Settled {
		var b string
		b += "# Receipt not ready\n\n"
		b += "This exchange has not settled yet.\n\n"
		b += "[Back to the exchange](/r/" + RealmURLPath + ":b/" + ex.Host.String() + "/" + ex.Slug + ")\n"
		return b
	}

	moved := 0
	for i := 0; i < int(ex.SeatCount); i++ {
		if ex.Seats[i].Assigned != uint8(i+1) {
			moved++
		}
	}

	var b string
	b += "# Receipt — " + ex.Title + "\n\n"
	b += "**" + movedSummary(moved, int(ex.SeatCount)-moved) + "**\n\n"
	b += "`" + ex.Host.String() + "/" + ex.Slug + "` · settled in " + ufmt.Sprintf("%d", ex.RoundCount) + " round(s)\n\n"

	b += "## Cycles\n\n"
	for r := 0; r < int(ex.RoundCount); r++ {
		b += "### Round " + ufmt.Sprintf("%d", r+1) + "\n\n"
		for c := 0; c < int(ex.Rounds[r].CycleCount); c++ {
			b += "- " + renderCycle(ex, ex.Rounds[r].Cycles[c]) + "\n"
		}
		b += "\n"
	}

	b += "## Door list\n\n"
	b += "| Seat | Holder | Label | Final | Round | Reason |\n"
	b += "|---|---|---|---|---|---|\n"
	for i := 0; i < int(ex.SeatCount); i++ {
		s := ex.Seats[i]
		reason := "moved"
		if s.Assigned == uint8(i+1) {
			reason = "kept seat"
		}
		b += ufmt.Sprintf("| %d | %s | %s | %s | %d | %s |\n",
			i+1,
			shortAddress(s.Holder),
			s.Label,
			seatRef(ex, s.Assigned),
			s.Round,
			reason,
		)
	}
	b += "\n[Back to the exchange](/r/" + RealmURLPath + ":b/" + ex.Host.String() + "/" + ex.Slug + ")\n"
	return b
}

func parseHost(text string) (address, bool) {
	if len(text) != 40 {
		return address(""), false
	}
	host := address(text)
	if !host.IsValid() {
		return address(""), false
	}
	return host, true
}

// Render is the native gnoweb view. Unknown or malformed routes return a
// short help page; a valid route for a missing exchange has a distinct view.
func Render(path string) string {
	// gnoweb passes the URL argument without the ':' separator. Accept both
	// "b/<host>/<slug>" and ":b/<host>/<slug>" so direct calls and tests can
	// use the documented URL form. The bound applies to the raw route before
	// the optional separator is removed.
	if len(path) > 192 {
		return renderHelp("Route is longer than 192 bytes.")
	}
	if strings.HasPrefix(path, ":") {
		path = path[1:]
	}
	if path == "" {
		return renderHome("")
	}
	if strings.HasPrefix(path, "page/") {
		rest := path[len("page/"):]
		parts := strings.Split(rest, "/")
		if len(parts) != 2 {
			return renderHelp("Malformed directory page route.")
		}
		if _, ok := parseHost(parts[0]); !ok || !slugOK(parts[1]) {
			return renderHelp("Malformed directory page cursor.")
		}
		return renderHome(parts[0] + "/" + parts[1])
	}
	if strings.HasPrefix(path, "b/") {
		rest := path[len("b/"):]
		parts := strings.Split(rest, "/")
		if len(parts) == 2 {
			host, ok := parseHost(parts[0])
			if !ok || !slugOK(parts[1]) {
				return renderHelp("Malformed exchange route.")
			}
			return renderExchange(host, parts[1])
		}
		if len(parts) == 3 && parts[2] == "receipt" {
			host, ok := parseHost(parts[0])
			if !ok || !slugOK(parts[1]) {
				return renderHelp("Malformed receipt route.")
			}
			return renderReceipt(host, parts[1])
		}
		return renderHelp("Malformed exchange route.")
	}
	return renderHelp("Unknown route.")
}
