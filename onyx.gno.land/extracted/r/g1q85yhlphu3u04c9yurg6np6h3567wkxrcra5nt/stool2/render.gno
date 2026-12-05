package stool2

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// webPath is the gnoweb path of this realm, the part after /r/.
var webPath = strings.TrimPrefix(pkgPath, "gno.land/r/")

// maxListed caps each board section: the newest open and newest closed tables.
const maxListed = 50

// Render shows the board. "/t/<id>" is one table, "/b/<id>" one booking,
// "/round/<table>/<round>" one round's escrow; anything else is the board.
func Render(path string) string {
	path, _, _ = strings.Cut(path, "?")
	switch {
	case strings.HasPrefix(path, "book/"):
		return renderBook(path[len("book/"):])
	case strings.HasPrefix(path, "t/"):
		return renderTable(path[len("t/"):])
	case strings.HasPrefix(path, "b/"):
		return renderBooking(path[len("b/"):])
	case strings.HasPrefix(path, "receipt/"):
		return "Booking #" + strings.TrimPrefix(path, "receipt/")
	case strings.HasPrefix(path, "round/"):
		return renderRound(path[len("round/"):], false)
	case strings.HasPrefix(path, "clock/"):
		return renderRound(path[len("clock/"):], true)
	case strings.HasPrefix(path, "status/"):
		return renderBookingPage(strings.TrimPrefix(path, "status/"), true)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Stool Tavern\n\nFind a seat for the next sitting. Book with a deposit, then check in during your round. At settlement, guests who checked in share the no-show deposits. If every seat is a no-show, the host takes the pot.\n\n")
	b.WriteString("## Open tables\n\n")
	open := 0
	openTbls.ReverseIterate("", "", func(key string, value any) bool {
		t := mustTable(keyInt(key))
		if open == 0 {
			b.WriteString("| # | Table | Seats | Deposit | Next round |\n|---|---|---|---:|---|\n")
		}
		id := keyInt(key)
		round := CurrentRound(t.Window) + 1
		left := t.Seats - occupancyAt(id, round)
		if left < 0 {
			left = 0
		}
		b.WriteString("| " + strconv.Itoa(id) +
			" | [" + sanitize.TableCell(t.Name) + "](/r/" + webPath + ":t/" + strconv.Itoa(id) + ")" +
			" | " + strconv.Itoa(left) + "/" + strconv.Itoa(t.Seats) +
			" | " + gnot(t.Deposit) +
			" | " + strconv.FormatInt(round, 10) + ", check-in closes at block " + strconv.FormatInt(RoundDeadline(round, t.Window), 10) +
			" |\n")
		open++
		return open == maxListed
	})
	if open == 0 {
		b.WriteString("No open tables on this board.\n")
	}
	b.WriteString("\n")

	b.WriteString("## Closed tables\n\n")
	closedN := 0
	closedTbls.ReverseIterate("", "", func(key string, value any) bool {
		t := mustTable(keyInt(key))
		if closedN == 0 {
			b.WriteString("| # | Table | Host |\n|---|---|---|\n")
		}
		id := keyInt(key)
		b.WriteString("| " + strconv.Itoa(id) +
			" | [" + sanitize.TableCell(t.Name) + "](/r/" + webPath + ":t/" + strconv.Itoa(id) + ")" +
			" | " + shortAddr(t.Host) + " |\n")
		closedN++
		return closedN == maxListed
	})
	if closedN == 0 {
		b.WriteString("No closed tables on this board.\n")
	}
	b.WriteString("## Open a table\n\n")
	b.WriteString("<gno-form exec=\"OpenTable\">\n")
	b.WriteString("  <gno-input name=\"name\" type=\"text\" placeholder=\"Table name\" value=\"\" required=\"true\" />\n")
	b.WriteString("  <gno-input name=\"seats\" type=\"number\" placeholder=\"Seats (1-50)\" value=\"4\" required=\"true\" />\n")
	b.WriteString("  <gno-input name=\"deposit\" type=\"number\" placeholder=\"Deposit per seat in ugnot (0-1000000000)\" value=\"2000000\" required=\"true\" />\n")
	b.WriteString("  <gno-input name=\"window\" type=\"number\" placeholder=\"Round length in blocks (1-1000000)\" value=\"12\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Seats 1-50, deposit in ugnot per seat, round length in blocks. The form builds\n")
	b.WriteString("the gnokey command; copy it and sign it with your key.\n\n")

	return b.String()
}

func renderTable(raw string) string {
	id, err := strconv.Atoi(raw)
	if err != nil {
		return "404: bad table id\n"
	}
	t, ok := GetTable(id)
	if !ok {
		return "404: no such table\n"
	}
	idText := strconv.Itoa(id)
	height := runtime.ChainHeight()
	running := CurrentRound(t.Window)
	upcoming := running + 1
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(t.Name) + "\n\n")
	if t.Open {
		left := t.Seats - occupancyAt(id, upcoming)
		start := RoundStart(upcoming, t.Window)
		deadline := RoundDeadline(upcoming, t.Window)
		b.WriteString("<gno-frame>\n\n")
		b.WriteString("## Next sitting: round " + strconv.FormatInt(upcoming, 10) + "\n\n")
		b.WriteString("**" + strconv.Itoa(left) + " of " + strconv.Itoa(t.Seats) + " stools free** · " + gnot(t.Deposit) + " per seat\n\n")
		b.WriteString(seatMap(t.Seats, t.Seats-left))
		b.WriteString("Booking closes in **" + blockCount(start-height) + "**. Check in from block " + strconv.FormatInt(start, 10) + " through " + strconv.FormatInt(deadline-1, 10) + ".\n\n")
		if left > 0 {
			b.WriteString("<gno-button href=\"/r/" + webPath + ":book/" + idText + "\" label=\"Reserve a stool for " + gnot(t.Deposit) + "\" />\n\n")
		} else {
			b.WriteString("**This sitting is full.** Try another table or wait for the next round.\n\n")
		}
		b.WriteString("</gno-frame>\n\n")
		b.WriteString("## Guest list for round " + strconv.FormatInt(upcoming, 10) + "\n\n")
		b.WriteString(renderRoundRows(id, upcoming))
		b.WriteString("\n**Escrow address** " + inlineCode(RoundAddress(id, upcoming).String()) + "\n\n")
		b.WriteString("**Escrow balance** " + gnot(EscrowBalance(id, upcoming)) + " · [View round](/r/" + webPath + ":" + roundSubpath(id, upcoming) + ")\n\n")
	} else {
		b.WriteString("This table is closed. Check your booking receipt for a refund or settlement.\n\n")
	}
	if occupancyAt(id, running) > 0 {
		b.WriteString("## Round " + strconv.FormatInt(running, 10) + " is checking in\n\n")
		b.WriteString("Check-in closes in **" + blockCount(RoundDeadline(running, t.Window)-height) + "**. [Refresh round](/r/" + webPath + ":" + roundSubpath(id, running) + ") to read the current block.\n\n")
		b.WriteString(renderRoundRows(id, running))
		b.WriteString("\n")
	}

	b.WriteString("## Unsettled rounds\n\n")
	unsettled := UnsettledRounds(id)
	if len(unsettled) == 0 {
		b.WriteString("No unsettled rounds. Direct round and booking links remain available.\n")
	}
	for i := len(unsettled) - 1; i >= 0; i-- {
		r := unsettled[i]
		label := "reserved"
		if r < running {
			label = "ready to settle"
		} else if r == running {
			label = "checking in"
		}
		b.WriteString("- [Round " + strconv.FormatInt(r, 10) + " (" + label + ")](/r/" + webPath + ":" + roundSubpath(id, r) + ")\n")
	}
	b.WriteString("\n## Settled rounds\n\nLatest 12; earlier rounds remain available by their round links and booking receipts.\n\n")
	shown := 0
	settledRounds.ReverseIterate(pad(int64(id))+"/", pad(int64(id))+"/~", func(key string, _ any) bool {
		r := parseInt(strings.Split(key, "/")[1])
		label := "settled"
		if Cancelled(id, r) {
			label = "cancelled, deposits refunded"
		}
		b.WriteString("- [Round " + strconv.FormatInt(r, 10) + " (" + label + ")](/r/" + webPath + ":" + roundSubpath(id, r) + ")\n")
		shown++
		return shown == 12
	})
	if shown == 0 {
		b.WriteString("No settled rounds yet.\n")
	}

	b.WriteString("\nHost " + shortAddr(t.Host) + " · " + blockCount(t.Window) + " per round.\n\n")
	if t.Open {
		b.WriteString("<gno-details summary=\"Close the table (host only)\">\n\n")
		b.WriteString("Closing refunds bookings for the next round. The running round settles as usual.\n\n")
		b.WriteString("<gno-form exec=\"CloseTable\">\n")
		b.WriteString("  <gno-input name=\"tableID\" type=\"number\" placeholder=\"Table id\" value=\"" + idText + "\" readonly=\"true\" />\n")
		b.WriteString("</gno-form>\n\n</gno-details>\n")
	}
	return b.String()
}

func seatMap(seats, reserved int) string {
	const perBench = 8
	var b strings.Builder
	b.WriteString("```\n")
	for i := 0; i < seats; {
		b.WriteString("  ")
		for end := i + perBench; i < end && i < seats; i++ {
			if i < reserved {
				b.WriteString("● ")
			} else {
				b.WriteString("○ ")
			}
		}
		b.WriteByte('\n')
		if (i-1)/perBench%2 == 0 {
			b.WriteString("+-----------------+\n|                 |\n+-----------------+\n")
		}
	}
	b.WriteString("```\nReserved stools are filled in. Open stools are outlined.\n\n")
	return b.String()
}

func blockCount(n int64) string {
	if n == 1 {
		return "1 block"
	}
	return strconv.FormatInt(n, 10) + " blocks"
}

func renderBook(raw string) string {
	id, err := strconv.Atoi(raw)
	t, ok := GetTable(id)
	if err != nil || !ok {
		return "404: no such table\n"
	}
	if !t.Open || occupancyAt(id, CurrentRound(t.Window)+1) >= t.Seats {
		return "This table is full for the next round. Try again after the round changes.\n"
	}
	send := ""
	if t.Deposit > 0 {
		send = "  -send \"" + strconv.FormatInt(t.Deposit, 10) + "ugnot\" \\\n"
	}
	round := CurrentRound(t.Window) + 1
	return "# Reserve a stool at " + sanitize.InlineText(t.Name) + "\n\n" +
		"Deposit: **" + gnot(t.Deposit) + "** for **round " + strconv.FormatInt(round, 10) + "**. One booking per guest per round. If the round changes before the transaction lands, it is rejected. Refresh this page to book the current sitting.\n\n" +
		"Set `KEY`, `RPC` and `CHAIN_ID` for your node, then sign with your local key.\n\n" +
		"```sh\ngnokey maketx call \\\n" +
		"  -pkgpath \"" + pkgPath + "\" \\\n" +
		"  -func Book -args " + strconv.Itoa(id) + " " + strconv.FormatInt(round, 10) + " \\\n" + send +
		"  -gas-fee ${GAS_FEE:-1000000ugnot} \\\n  -gas-wanted ${GAS_WANTED:-300000000} \\\n" +
		"  -remote \"${RPC:?}\" \\\n  -chainid \"${CHAIN_ID:?}\" \\\n  -broadcast -password-stdin \"${KEY:?}\"\n```\n\n" +
		"[Back to the table](/r/" + webPath + ":t/" + strconv.Itoa(id) + ")\n"
}

func renderRoundRows(tableID int, round int64) string {
	ids := RoundBookings(tableID, round)
	var b strings.Builder
	if len(ids) == 0 {
		b.WriteString("Nobody has booked this round yet.\n")
		return b.String()
	}
	result := roundResultFor(tableID, round)
	b.WriteString("| Booking | Guest |")
	if mustBooking(ids[0]).Deposit > 0 {
		b.WriteString(" Deposit |")
	}
	b.WriteString(" Status |\n|")
	b.WriteString("---|")
	b.WriteString("---|")
	if mustBooking(ids[0]).Deposit > 0 {
		b.WriteString("---:|")
	}
	b.WriteString("---|\n")
	for _, id := range ids {
		bk := mustBooking(id)
		b.WriteString("| [#" + strconv.Itoa(id) + "](/r/" + webPath + ":b/" + strconv.Itoa(id) + ") | " + shortAddr(bk.Guest) + " |")
		if bk.Deposit > 0 {
			b.WriteString(" " + gnot(bk.Deposit) + " |")
		}
		b.WriteString(" " + result.bookingStatus(id, bk) + " |\n")
	}
	return b.String()
}

func renderBooking(raw string) string {
	return renderBookingPage(raw, false)
}

func renderBookingPage(raw string, clockOnly bool) string {
	id, err := strconv.Atoi(raw)
	if err != nil || id < 1 {
		return "404: bad booking id\n"
	}
	v := books.Get(pad(int64(id)))
	if v == nil {
		return "404: no such booking\n"
	}
	bk := v.(*Booking)
	if clockOnly {
		return roundResultFor(bk.Table, bk.Round).bookingStatus(id, bk)
	}
	t := mustTable(bk.Table)
	roundLink := "/r/" + webPath + ":" + roundSubpath(bk.Table, bk.Round)
	start := RoundStart(bk.Round, t.Window)
	deadline := RoundDeadline(bk.Round, t.Window)

	var b strings.Builder
	b.WriteString("# Booking #" + strconv.Itoa(id) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Table | [" + sanitize.TableCell(t.Name) + "](/r/" + webPath + ":t/" + strconv.Itoa(bk.Table) + ") |\n")
	b.WriteString("| Guest | " + shortAddr(bk.Guest) + " |\n")
	b.WriteString("| Round | [" + strconv.FormatInt(bk.Round, 10) + "](" + roundLink + "), check-in blocks " + strconv.FormatInt(start, 10) + " to " + strconv.FormatInt(deadline-1, 10) + " |\n")
	b.WriteString("| Deposit | " + gnot(bk.Deposit) + " |\n")
	b.WriteString("| Status | " + roundResultFor(bk.Table, bk.Round).bookingStatus(id, bk) + " |\n\n")

	if !bk.Settled {
		h := runtime.ChainHeight()
		switch {
		case h >= deadline:
			b.WriteString("Check-in closed at block " + strconv.FormatInt(deadline, 10) + ". [Settle this round](" + roundLink + ") to release its escrow.\n")
		case bk.Checked:
			b.WriteString("You're checked in. Settlement opens at block " + strconv.FormatInt(deadline, 10) + ".\n")
		case h < start:
			b.WriteString("Check-in opens at block " + strconv.FormatInt(start, 10) + ".\n")
		default:
			b.WriteString("## Check in\n\nCheck-in closes in **" + blockCount(deadline-h) + "**. Refresh for the latest height.\n\n")
			b.WriteString("<gno-form exec=\"CheckIn\">\n")
			b.WriteString("  <gno-input name=\"bookingID\" type=\"number\" placeholder=\"Booking id\" value=\"" + strconv.Itoa(id) + "\" readonly=\"true\" />\n")
			b.WriteString("</gno-form>\n")
		}
	}
	return b.String()
}

func renderRound(raw string, clockOnly bool) string {
	parts := strings.Split(raw, "/")
	if len(parts) != 2 {
		return "404: expected round/<table>/<round>\n"
	}
	id, err1 := strconv.Atoi(parts[0])
	round, err2 := strconv.ParseInt(parts[1], 10, 64)
	if err1 != nil || err2 != nil || round < 1 {
		return "404: bad round\n"
	}
	v := tables.Get(pad(int64(id)))
	if v == nil {
		return "404: no such table\n"
	}
	t := v.(*Table)
	if round > CurrentRound(t.Window)+1 {
		return "404: this round is not taking bookings yet\n"
	}
	h := runtime.ChainHeight()
	start := RoundStart(round, t.Window)
	deadline := RoundDeadline(round, t.Window)
	done := closedAt(id, round)
	cancelled := Cancelled(id, round)
	var status string
	switch {
	case cancelled:
		status = "Cancelled. Deposits refunded."
	case done:
		status = "Settled"
	case h >= deadline:
		status = "Check-in closed at block " + strconv.FormatInt(deadline, 10)
	case h >= start:
		status = "Check-in closes in " + blockCount(deadline-h)
	default:
		status = "Check-in opens in " + blockCount(start-h)
	}
	if clockOnly {
		return status
	}
	addr := RoundAddress(id, round)
	bal := EscrowBalance(id, round)
	result := roundResultFor(id, round)

	var b strings.Builder
	b.WriteString("# Round " + strconv.FormatInt(round, 10) + " of " + sanitize.InlineText(t.Name) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Table | [" + sanitize.TableCell(t.Name) + "](/r/" + webPath + ":t/" + strconv.Itoa(id) + ") |\n")
	b.WriteString("| Window | blocks " + strconv.FormatInt(start, 10) + " through " + strconv.FormatInt(deadline-1, 10) + " |\n")
	b.WriteString("| Status | " + status + " |\n")
	b.WriteString("| Escrow address | " + inlineCode(addr.String()) + " |\n")
	b.WriteString("| Escrow balance | " + gnot(bal) + " |\n")
	b.WriteString("| Checked in | " + strconv.Itoa(result.winners) + " |\n")
	if result.ended && !result.cancelled && result.pot > 0 {
		b.WriteString("| Forfeited pot | " + gnot(result.pot) + " |\n")
	}
	if done && result.winners == 0 && result.pot > 0 {
		b.WriteString("| Host payout | " + gnot(result.pot) + " |\n")
	}
	b.WriteString("\nNative Gnoweb status is refresh-based. For the live countdown, run " + inlineCode("stoolctl live -id "+strconv.Itoa(id)+" -round "+strconv.FormatInt(round, 10)) + " with this node’s RPC.\n")
	b.WriteString("\nThe escrow address is " + inlineCode("chain.DerivePkgSubAddr(\""+pkgPath+"\", \""+roundSubpath(id, round)+"\")") + ".\n")
	b.WriteString("Anyone can compute it and read its balance; it is not a number the realm reports about itself.\n\n")
	b.WriteString(renderRoundRows(id, round))

	if result.ended && !result.cancelled && !done && len(RoundBookings(id, round)) > 0 {
		b.WriteString("\n## Settle this round\n\nAnyone can release the escrow. Guests who checked in get their deposits back and share the forfeited pot. If nobody checked in, the host receives the pot.\n\n")
		b.WriteString("<gno-form exec=\"CloseRound\">\n")
		b.WriteString("  <gno-input name=\"tableID\" type=\"number\" placeholder=\"Table id\" value=\"" + strconv.Itoa(id) + "\" readonly=\"true\" />\n")
		b.WriteString("  <gno-input name=\"round\" type=\"number\" placeholder=\"Round\" value=\"" + strconv.FormatInt(round, 10) + "\" readonly=\"true\" />\n")
		b.WriteString("</gno-form>\n")
	}
	return b.String()
}

type roundResult struct {
	cancelled bool
	ended     bool
	winners   int
	pot       int64
	first     int
}

func roundResultFor(tableID int, round int64) roundResult {
	t := mustTable(tableID)
	r := roundResult{
		cancelled: Cancelled(tableID, round),
		ended:     round < CurrentRound(t.Window),
	}
	if r.cancelled {
		return r
	}
	for _, id := range RoundBookings(tableID, round) {
		b := mustBooking(id)
		if b.Checked {
			if r.winners == 0 {
				r.first = id
			}
			r.winners++
		} else {
			r.pot += b.Deposit
		}
	}
	return r
}

func (r roundResult) bookingStatus(id int, b *Booking) string {
	switch {
	case r.cancelled:
		return "refunded " + gnot(b.Deposit)
	case b.Settled && b.Checked:
		payout := b.Deposit + r.pot/int64(r.winners)
		if id == r.first {
			payout += r.pot % int64(r.winners)
		}
		return "won " + gnot(payout)
	case b.Settled:
		return "forfeited"
	case b.Checked:
		return "checked in"
	case r.ended:
		return "no-show, awaiting settlement"
	default:
		return "reserved"
	}
}

func closedAt(tableID int, round int64) bool {
	_, done := closed.Get(roundKey(tableID, round)).(bool)
	return done
}

func occupancyAt(tableID int, round int64) int {
	n, _ := occupancy.Get(roundKey(tableID, round)).(int)
	return n
}

func keyInt(key string) int {
	n, _ := strconv.Atoi(key)
	return n
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return inlineCode(s)
	}
	return inlineCode(s[:6] + "…" + s[len(s)-4:])
}

func inlineCode(s string) string {
	return "`" + s + "`"
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}
