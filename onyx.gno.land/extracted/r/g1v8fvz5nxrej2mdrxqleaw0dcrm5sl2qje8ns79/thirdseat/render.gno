package thirdseat

import (
	"strconv"
	"strings"
)

const boardRealm = "gno.land/r/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/thirdseat"
const doorRealm = "gno.land/r/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/seatdoor"

func web(pkg string) string { return strings.TrimPrefix(pkg, "gno.land") }

// Snapshot is a JSON view for clients using vm/qeval.
func Snapshot(board uint64) string {
	b := lookup(board)
	out := "{\"id\":" + strconv.FormatUint(board, 10) +
		",\"title\":" + strconv.Quote(b.title) +
		",\"organizer\":" + strconv.Quote(string(b.organizer)) +
		",\"status\":" + strconv.Quote(b.status) +
		",\"settlements\":" + strconv.FormatUint(b.settlements, 10) +
		",\"lastRoute\":" + strconv.Quote(b.lastRoute) + ",\"seats\":["
	for i, s := range b.seats {
		if i > 0 { out += "," }
		out += "{\"id\":" + strconv.Itoa(i+1) + ",\"label\":" + strconv.Quote(s.label) +
			",\"owner\":" + strconv.Quote(string(s.holder)) + ",\"wanted\":" + strconv.Itoa(s.want) +
			",\"revision\":" + strconv.FormatUint(s.revision, 10) +
			",\"redeemed\":" + strconv.FormatBool(s.redeemed) + "}"
	}
	return out + "]}"
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		out := "# Third Seat\n\nExchange workshop seats when a pairwise trade is impossible. Each holder approves the exact seat they want. The seats move together when the ring closes.\n\n"
		if count == 0 {
			return out + "Create a board with `CreateBoard`, add holders with `AddSeat`, then call `OpenBoard`. The Functions tab lists the arguments."
		}
		out += "## Recent workshop boards\n\n"
		for i := count; i > 0 && count-i < 12; i-- {
			id := strconv.FormatUint(i, 10)
			b := lookup(i)
			out += "- [Board " + id + " · " + b.title + "](" + web(boardRealm) + ":" + id + ") — " + b.status + "\n"
		}
		return out
	}
	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil || id < 1 || id > count {
		return "# Board unavailable\n\n[Browse workshop boards](" + web(boardRealm) + ")"
	}
	b := lookup(id)
	out := "# " + b.title + "\n\nBoard " + path + " · " + b.status + " · " + strconv.FormatUint(b.settlements, 10) + " completed exchanges\n\n"
	if b.lastRoute != "" {
		out += "Last settled ring: `" + b.lastRoute + "`.\n\n"
	}
	out += "| Seat | Workshop | Current holder | Wants | Revision | Check-in |\n|---|---|---|---|---|---|\n"
	for i, s := range b.seats {
		want := "—"
		if s.want != 0 { want = strconv.Itoa(s.want) }
		check := "Unused"
		if s.redeemed { check = "Checked in" }
		out += "| " + strconv.Itoa(i+1) + " | " + s.label + " | `" + string(s.holder) +
			"` | " + want + " | " + strconv.FormatUint(s.revision, 10) + " | " + check + " |\n"
	}
	return out + "\nA holder calls `Offer` with their seat and the seat they want. Anyone can call `Settle` with a ring and its current revisions. Holders may call `Withdraw` before settlement or `Redeem` at the door.\n\n[Open the independent door register](" + web(doorRealm) + ":" + path + ")"
}
