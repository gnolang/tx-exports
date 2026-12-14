package hadirpool

import "strconv"

// Render is the gnoweb page for this realm: a public board of every event,
// readable by anyone without a wallet. Path "" or "/" lists events;
// "/event/<id>" shows one event with its attendee list.
func Render(path string) string {
	out := "# HadirPool — show up, get paid back\n\n"
	out += "Anti-no-show RSVP deposits for meetups. RSVP locks a small deposit; " +
		"check in at the door and you get it back **plus** an equal share of the " +
		"no-show deposits. Nobody checked in? Everyone is refunded.\n\n"
	out += "Locked right now: **" + strconv.FormatInt(totalHeld, 10) + " ugnot** across " +
		strconv.Itoa(len(events)) + " event(s). Current height: " +
		strconv.FormatInt(height(), 10) + ".\n\n"

	if len(path) > 7 && path[:7] == "/event/" {
		id, err := strconv.Atoi(path[7:])
		if err == nil {
			for _, e := range events {
				if e.id == id {
					return out + renderEvent(e)
				}
			}
		}
		return out + "No such event.\n"
	}

	if len(events) == 0 {
		out += "_No events yet. Create the first one from the Actions tab: `CreateEvent`._\n"
		return out
	}
	out += "| # | Event | Status | Deposit (ugnot) | RSVPs | Checked in |\n"
	out += "|---|-------|--------|-----------------|-------|------------|\n"
	for _, e := range events {
		checked := 0
		for _, a := range e.attendees {
			if !a.refunded && a.checkedIn {
				checked++
			}
		}
		out += "| " + strconv.Itoa(e.id) + " | " + e.title + " | " + status(e) +
			" | " + strconv.FormatInt(e.deposit, 10) +
			" | " + strconv.Itoa(e.activeCount()) + "/" + strconv.Itoa(e.capacity) +
			" | " + strconv.Itoa(checked) + " |\n"
	}
	out += "\nOpen `/event/<id>` for the attendee list of one event.\n"
	out += "\n## How to use\n\n" +
		"1. Organizer: `CreateEvent(title, depositUgnot, capacity, rsvpBlocks, checkinBlocks)`\n" +
		"2. Attendee: `RSVP(eventID, name)` with exactly the deposit attached (`-send <deposit>ugnot`)\n" +
		"3. Changed your mind before the deadline? `CancelRSVP(eventID)` refunds you in full.\n" +
		"4. At the door, organizer: `CheckIn(eventID, attendeeAddress)`\n" +
		"5. After the check-in window, anyone: `Settle(eventID)` — checked-in attendees " +
		"are paid deposit + share of no-show deposits automatically.\n"
	return out
}

func renderEvent(e *event) string {
	out := "## Event " + strconv.Itoa(e.id) + ": " + e.title + "\n\n"
	out += "- Status: **" + status(e) + "**\n"
	out += "- Organizer: `" + e.organizer.String() + "`\n"
	out += "- Deposit: " + strconv.FormatInt(e.deposit, 10) + " ugnot\n"
	out += "- RSVP until height " + strconv.FormatInt(e.rsvpUntil, 10) +
		", settle after height " + strconv.FormatInt(e.settleAfter, 10) + "\n\n"
	if len(e.attendees) == 0 {
		return out + "_No RSVPs yet._\n"
	}
	out += "| Attendee | Name | Checked in | Refunded |\n|----------|------|------------|----------|\n"
	for _, a := range e.attendees {
		ci, rf := "no", "no"
		if a.checkedIn {
			ci = "yes"
		}
		if a.refunded {
			rf = "yes"
		}
		out += "| `" + a.who.String() + "` | " + a.name + " | " + ci + " | " + rf + " |\n"
	}
	return out
}
