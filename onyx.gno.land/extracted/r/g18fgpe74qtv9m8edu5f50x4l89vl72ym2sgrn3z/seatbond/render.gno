package seatbond

import (
	"strconv"
	"strings"
	"time"
)

func money(n int64) string {
	f := strconv.FormatInt(n%1000000+1000000, 10)[1:]
	return strconv.FormatInt(n/1000000, 10) + "." + f + " GNOT"
}
func date(n int64) string { return time.Unix(n, 0).UTC().Format("02 Jan 2006 15:04:05 UTC") }
func text(s string) string {
	for _, c := range []string{"\\", "`", "*", "_", "[", "]", "(", ")", "#", "|", "!"} {
		s = strings.ReplaceAll(s, c, "\\"+c)
	}
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	return strings.ReplaceAll(strings.ReplaceAll(s, "\n", " "), "\r", " ")
}
func phase(e *Event) string {
	if e.Status != "open" {
		return e.Status
	}
	if now() >= e.End {
		if now() >= e.RevealDeadline {
			return "refund available"
		}
		return "awaiting reveal"
	}
	if now() >= e.Start {
		return "check-in live"
	}
	if now() >= e.Deadline {
		return "registration closed"
	}
	return "upcoming"
}
func action(label, fn string, id int) string {
	return "[" + label + "]($help&func=" + fn + "&id=" + strconv.Itoa(id) + ")"
}
func Render(path string) string {
	path = strings.Trim(path, "/")
	out := "# SeatBond\n\n### A small promise. A real seat.\n\nReserve with GNOT. Show up. Get your deposit back.\n\n[All events](:) · [Host an event]($help&func=Create)\n\n---\n\n"
	if strings.HasPrefix(path, "event/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "event/"))
		if err != nil || id < 1 || id > len(events) {
			return out + "Event not found."
		}
		e := event(id)
		out += "## " + text(e.Title) + "\n\n**" + phase(e) + "** · " + strconv.Itoa(seats(e)) + " / " + strconv.Itoa(e.Capacity) + " seats\n\n" + text(e.Description) + "\n\n**Where:** " + text(e.Location) + "\n\n**Deposit:** " + money(e.Deposit) + "\n\n**Registration closes:** " + date(e.Deadline) + "\n\n**Check-in:** " + date(e.Start) + " → " + date(e.End) + "\n\n**Organizer:** [" + string(e.Organizer) + "](:person/" + string(e.Organizer) + ")\n\n"
		out += "### Your deposit, explained\n\nSubmit an address-bound commitment during check-in. Deposits stay locked until the organizer reveals after check-in closes. Waitlisted guests who never get a seat receive a full refund at settlement. Withdraw before registration closes for a full refund.\n\n**No-show policy: " + e.Rule + ".** "
		if e.Rule == "split" {
			out += "No-show deposits are divided equally among attendees; the last attendee in registration order gets rounding dust. Only a valid organizer reveal can send a zero-attendance pool to the organizer."
		} else {
			out += "All no-show deposits go to the organizer."
		}
		out += "\n\nCheck-ins are bound to your address, so a copied commitment is useless. If the host never reveals, everyone is refunded. Use a random code of at least 16 characters; keep it private until check-in closes.\n\n"
		if e.Status == "open" {
			if now() < e.Deadline {
				out += action("Reserve / join waitlist", "Join", id) + " (attach exactly " + money(e.Deposit) + ") · " + action("Withdraw", "Withdraw", id) + "\n\n"
			}
			if now() >= e.Start && now() < e.End {
				out += action("Commit check-in", "CheckIn", id) + "\n\n"
			}
			if now() >= e.End && now() < e.RevealDeadline {
				out += action("Reveal & settle (organizer)", "Reveal", id) + "\n\n"
			}
			if now() >= e.RevealDeadline {
				out += action("Refund everyone", "Refund", id) + "\n\n"
			}
			if now() < e.Start {
				out += action("Cancel (organizer)", "Cancel", id) + "\n\n"
			}
		}
		submitted := 0
		for _, x := range e.Entries {
			if x.Commit != "" {
				submitted++
			}
		}
		out += "**Reveal deadline:** " + date(e.RevealDeadline) + "\n\n**Check-ins submitted: " + strconv.Itoa(submitted) + "**\n\n"
		out += "### Guest list\n\n| Guest | Status |\n| --- | --- |\n"
		for _, x := range e.Entries {
			out += "| [" + string(x.Who) + "](:person/" + string(x.Who) + ") | " + x.State + " |\n"
		}
		return out
	}
	if strings.HasPrefix(path, "person/") {
		who := strings.TrimPrefix(path, "person/")
		r := reputations[who]
		rate := 0
		if r.Attended+r.Missed > 0 {
			rate = 100 * r.Attended / (r.Attended + r.Missed)
		}
		avg := 0
		if r.Finished > 0 {
			avg = r.RateSum / r.Finished
		}
		out += "## Guest passport\n\n" + text(who) + "\n\n**Attendance rate:** " + strconv.Itoa(rate) + "% · Attended: " + strconv.Itoa(r.Attended) + " · No-shows: " + strconv.Itoa(r.Missed) + "\n\n**Events hosted:** " + strconv.Itoa(r.Hosted) + " · Completed: " + strconv.Itoa(r.Finished) + " · Average turnout: " + strconv.Itoa(avg) + "% ? Unrevealed: " + strconv.Itoa(r.Unrevealed) + "\n\n### Event history\n\n"
		for _, e := range events {
			for _, x := range e.Entries {
				if string(x.Who) == who {
					out += "- [" + text(e.Title) + "](:event/" + strconv.Itoa(e.ID) + ") · " + x.State + "\n"
				}
			}
		}
		return out
	}
	if path != "" {
		return out + "Page not found."
	}
	for _, group := range []string{"Upcoming", "Live", "Ended"} {
		out += "## " + group + "\n\n"
		count := 0
		for i := len(events) - 1; i >= 0; i-- {
			e := &events[i]
			g := "Upcoming"
			if e.Status != "open" || now() >= e.End {
				g = "Ended"
			} else if now() >= e.Start {
				g = "Live"
			}
			if g != group {
				continue
			}
			count++
			out += "### [" + text(e.Title) + "](:event/" + strconv.Itoa(e.ID) + ")\n\n**" + phase(e) + "** · " + money(e.Deposit) + " · " + strconv.Itoa(seats(e)) + "/" + strconv.Itoa(e.Capacity) + " seats\n\n" + date(e.Start) + " · " + text(e.Location) + " · No-show policy: **" + e.Rule + "**\n\n"
		}
		if count == 0 {
			out += "No events here yet.\n\n"
		}
	}
	return out + "---\n\nTestnet prototype · 1 GNOT = 1,000,000 ugnot. Gas and storage fees are separate from refundable deposits.\n"
}
