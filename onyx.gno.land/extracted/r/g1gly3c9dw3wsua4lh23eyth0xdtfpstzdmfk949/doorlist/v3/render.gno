package doorlist

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/agenda"
	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/qrcode"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// DoorScreenURL is the static page hosts open on a tablet at the door. It
// runs in the browser and keeps the door seed there; see web/door.html.
const DoorScreenURL = "https://utkububa.github.io/doorlist/door.html"

const (
	homeScan  = 50  // events listed as coming up, and newest events scanned for "Recently"
	guestRows = 300 // rows on a guest list or a resale desk
)

var (
	router   *mux.Router
	selfPath string // this realm's package path, e.g. gno.land/r/g1.../doorlist/v3
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("event/{id}", renderEvent)
	router.HandleFunc("event/{id}/poster", renderPoster)
	router.HandleFunc("event/{id}/guests", renderGuests)
	router.HandleFunc("event/{id}/agenda", renderAgenda)
	router.HandleFunc("event/{id}/feedback", renderFeedback)
	router.HandleFunc("event/{id}/calendar", renderCalendar)
	router.HandleFunc("ticket/{id}", renderTicket)
	router.HandleFunc("u/{addr}", renderUser)
	router.HandleFunc("host", renderHostGuide)
}

// Render serves the realm's pages in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func tx(fn string) *txlink.TxBuilder { return txlink.Realm(selfPath).NewLink(fn) }

// ---- pages ----

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	var b strings.Builder
	b.WriteString("# Doorlist\n\n")
	b.WriteString("*Events on gno.land with a door that knows who came.*\n\n")
	b.WriteString("Take a ticket here; every ticket is a GRC721 token. At the venue, scan the QR code on the door screen: ")
	b.WriteString("it changes every few seconds, so a check-in means you were seen at the door. Everyone who walks in gets a ")
	b.WriteString("badge that other realms can read.\n\n")
	b.WriteString("[Host an event](" + link(":host") + ") · [Your tickets and badges](" + link(":u/YOUR_ADDRESS") + ") (put your address in the URL)\n\n")

	// Events that have not ended, soonest end first, from an index kept by
	// end time; and the ten newest events that are over.
	var upcoming, past []*Event
	byEnd.Iterate(key(int(now.Unix())), "", func(_ string, v any) bool {
		upcoming = append(upcoming, v.(*Event))
		return len(upcoming) >= homeScan
	})
	seen := 0
	events.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*Event)
		if !now.Before(e.End) || e.Cancelled {
			past = append(past, e)
		}
		seen++
		return len(past) >= 10 || seen >= homeScan
	})
	sortByStart(upcoming)

	b.WriteString("## Coming up\n\n")
	if len(upcoming) == 0 {
		b.WriteString("Nothing yet. [Host the first one](" + link(":host") + ").\n\n")
	} else {
		b.WriteString("| When | Event | Where | Seats | Ticket |\n|---|---|---|---|---|\n")
		for _, e := range upcoming {
			b.WriteString("| " + shortWhen(e.Start) + " | [" + cell(e.Title) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ") | " +
				cell(e.Venue) + " | " + seatsLeft(e) + " | " + priceText(e.Price) + " |\n")
		}
		b.WriteString("\n")
	}
	if len(past) > 0 {
		b.WriteString("## Recently\n\n")
		for _, e := range past {
			state := strconv.Itoa(e.admitted) + " came"
			if e.Cancelled {
				state = "cancelled"
			}
			b.WriteString("- [" + inline(e.Title) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ") · " + shortWhen(e.Start) + " · " + state + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\nFor builders: `import \"" + selfPath + "\"` and call `HasAttended(eventID, addr)` or `AttendedHostedBy(addr, host)` ")
	b.WriteString("to open doors in your own realm (anyone can host, so count the hosts you trust). `Token()` is a read-only GRC721 view of every ticket. ")
	b.WriteString("The QR codes on these pages are drawn on chain by [`qrcode`](" + pkgLink("qrcode") + ").\n")
	res.Write(b.String())
}

func renderEvent(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	now := time.Now()
	id := strconv.Itoa(e.ID)
	var b strings.Builder
	b.WriteString("# " + inline(e.Title) + "\n\n")
	if e.Cancelled {
		b.WriteString("> **Cancelled.** " + inline(e.CancelNote) + "\n> Every ticket is refunded in full: open it from [your page](" +
			link(":u/YOUR_ADDRESS") + ") and use *Refund*.\n\n")
	}
	b.WriteString("**When** " + longWhen(e) + " · " + relative(e, now) + "  \n")
	if e.Venue != "" {
		b.WriteString("**Where** " + inline(e.Venue) + "  \n")
	}
	b.WriteString("**Seats** " + strconv.Itoa(e.seats) + " of " + strconv.Itoa(e.Capacity) + " taken")
	if len(e.waitlist) > 0 {
		b.WriteString(" · " + strconv.Itoa(len(e.waitlist)) + " on the waitlist")
	}
	if e.admitted > 0 {
		b.WriteString(" · " + strconv.Itoa(e.admitted) + " checked in")
		if e.byHand > 0 {
			b.WriteString(" (" + strconv.Itoa(e.byHand) + " by hand)")
		}
	}
	b.WriteString("  \n**Ticket** " + priceText(e.Price) + "  \n")
	b.WriteString("**Rules** up to " + strconv.Itoa(e.MaxPerAddr) + " ticket(s) per address, resales included · on sale until the end")
	if e.Price > 0 {
		b.WriteString(" · resale at most " + priceText(e.ResaleCap()) + " (+" + bpsText(e.MarkupBps) + ")")
		b.WriteString(" · full refund until the start · a ticket never used gets " + priceText(e.Price-e.noShowFee()) +
			" back after the end (no-show fee " + bpsText(e.NoShowBps) + ")")
	}
	b.WriteString("\n\n")

	if !e.Cancelled && now.Before(e.End) {
		started := !now.Before(e.Start)
		if !started || e.seats < e.Capacity {
			get := tx("GetTicket").AddArgs("eventID", id)
			label := "Get a ticket"
			if e.seats >= e.Capacity {
				label = "Join the waitlist"
			}
			if e.Price > 0 {
				get = get.SetSend(strconv.FormatInt(e.Price, 10) + denom)
				label += " (" + priceText(e.Price) + ")"
			}
			b.WriteString("**[" + label + "](" + get.URL() + ")** · ")
		}
		if started {
			b.WriteString("Happening now. At the door, scan the code on the screen. · ")
		}
	}
	b.WriteString("[Your tickets](" + link(":u/YOUR_ADDRESS") + ") · [Programme](" + link(":event/"+id+"/agenda") + ") · [Feedback](" +
		link(":event/"+id+"/feedback") + ") · [Poster](" + link(":event/"+id+"/poster") + ") · [Guest list](" +
		link(":event/"+id+"/guests") + ") · [Calendar](" + link(":event/"+id+"/calendar") + ")\n\n")

	if e.Description != "" {
		b.WriteString(sanitize.Block(e.Description) + "\n\n")
	}
	if md := e.agenda.Markdown(e.Start.Location()); md != "" {
		b.WriteString("## Programme\n" + md + "\n")
	}

	if !e.Cancelled && now.Before(e.Start) {
		desk := e.desk()
		if len(desk) > 0 {
			b.WriteString("## Resale desk\n\nFirst come, first served; a listing opens a minute after it is posted.\n\n")
			b.WriteString("| Ticket | Price | |\n|---|---|---|\n")
			for _, t := range desk {
				action := "[Buy](" + tx("BuyListed").AddArgs("ticketID", t.ID).SetSend(sendOf(t.ListPrice)).URL() + ")"
				if wait := t.ListedAt.Add(ListDelay).Sub(now); wait > 0 {
					action = "opens in " + strconv.Itoa(int(wait.Seconds())+1) + " s"
				}
				b.WriteString("| [#" + strconv.Itoa(t.Number) + "](" + link(":ticket/"+t.ID) + ") | " + priceText(t.ListPrice) + " | " + action + " |\n")
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("## Door\n\n")
	switch {
	case e.Cancelled:
		b.WriteString("Closed.\n\n")
	case !now.Before(e.End):
		b.WriteString("Closed: the event is over.\n\n")
	case e.door != nil && e.door.IsOpen(now):
		b.WriteString("**Open** until " + doorTime(e, e.door.Closes()) + ". Scan the QR code on the door screen to check in.\n\n")
	case e.door != nil && now.Before(e.door.Opens()):
		b.WriteString("Opens at " + doorTime(e, e.door.Opens()) + ".\n\n")
	default:
		b.WriteString("Closed. The hosts open it with the door screen when guests arrive.\n\n")
	}
	b.WriteString("Hosted by [" + short(e.Owner) + "](" + link(":u/"+e.Owner.String()) + ")")
	for _, h := range e.CoHosts {
		b.WriteString(", [" + short(h) + "](" + link(":u/"+h.String()) + ")")
	}
	b.WriteString(". Hosts: [door screen](" + doorScreenFor(e) + ") · [admit by hand](" +
		tx("Admit").AddArgs("eventID", id).URL() + ") · [add a session](" +
		tx("AddSession").AddArgs("eventID", id, "start", e.Start.Format(time.RFC3339), "minutes", "30").URL() + ") · [ask a poll](" +
		tx("CreatePoll").AddArgs("eventID", id, "hours", "48").URL() + ")")
	if w := e.Withdrawable(now); w > 0 {
		b.WriteString(" · [withdraw " + priceText(w) + "](" + tx("Withdraw").AddArgs("eventID", id).URL() + ")")
	}
	b.WriteString("\n")
	res.Write(b.String())
}

func renderTicket(res *mux.ResponseWriter, req *mux.Request) {
	e, t := findTicket(req.GetVar("id"))
	if e == nil || t == nil {
		res.Write("# No such ticket\n\nIt was never issued, or it has been refunded, returned or discarded.\n")
		return
	}
	now := time.Now()
	var b strings.Builder
	b.WriteString("# Ticket " + t.ID + "\n\n")
	b.WriteString(ticketMarkdown(e, t) + "\n\n")
	b.WriteString("**Event** [" + inline(e.Title) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ")  \n")
	b.WriteString("**Holder** [" + short(t.Holder) + "](" + link(":u/"+t.Holder.String()) + ")  \n")
	b.WriteString("**Paid** " + priceText(t.Paid) + ", held by the realm  \n")
	b.WriteString("**State** " + t.Status.String())
	if t.Status == Waitlisted {
		b.WriteString(" #" + strconv.Itoa(waitPosition(e, t.Number)))
	}
	if t.Status == Admitted {
		b.WriteString(" at " + doorTime(e, t.AdmittedAt))
		switch {
		case t.AdmittedBy == "door":
			b.WriteString(" (door code)")
		case t.Confirmed:
			b.WriteString(" (by a host, confirmed by the guest)")
		default:
			b.WriteString(" (by a host, not yet confirmed by the guest)")
		}
	}
	if t.Listed {
		b.WriteString(" · on the resale desk for " + priceText(t.ListPrice))
	}
	b.WriteString("\n\n")

	id := t.ID
	var acts []string
	switch {
	case e.Cancelled:
		acts = append(acts, "[Refund in full]("+tx("Refund").AddArgs("ticketID", id).URL()+")")
	case t.Status == Admitted && !t.Confirmed && now.Before(e.End):
		acts = append(acts, "[Confirm I was let in]("+tx("Confirm").AddArgs("ticketID", id).URL()+")")
	case t.Status == Admitted && now.Before(e.End):
		// used: nothing to do until the end
	case now.Before(e.Start):
		acts = append(acts, "[Give back for a full refund]("+tx("ReturnTicket").AddArgs("ticketID", id).URL()+")")
		if t.Status == Active && !t.Listed {
			acts = append(acts, "[Put on the resale desk]("+tx("List").AddArgs("ticketID", id, "price", strconv.FormatInt(e.Price, 10)).URL()+") (at most "+priceText(e.ResaleCap())+")")
		}
		if t.Listed {
			acts = append(acts, "[Take off the desk]("+tx("Unlist").AddArgs("ticketID", id).URL()+")")
			if wait := t.ListedAt.Add(ListDelay).Sub(now); wait <= 0 {
				acts = append(acts, "[Buy it]("+tx("BuyListed").AddArgs("ticketID", id).SetSend(sendOf(t.ListPrice)).URL()+")")
			}
		}
	case t.Status == Waitlisted:
		acts = append(acts, "[Refund the waitlist place]("+tx("Refund").AddArgs("ticketID", id).URL()+")")
	case !now.Before(e.End) && t.Status == Active:
		acts = append(acts, "[Refund "+priceText(t.Paid-e.noShowFee())+"]("+tx("Refund").AddArgs("ticketID", id).URL()+") (not used)")
	case !now.Before(e.End) && t.Status == Admitted && !t.Confirmed:
		acts = append(acts, "[Confirm I was let in]("+tx("Confirm").AddArgs("ticketID", id).URL()+") · [Refund "+priceText(t.Paid-e.noShowFee())+"]("+tx("Refund").AddArgs("ticketID", id).URL()+") (a host's word only)")
	case !now.Before(e.End) && t.Status == Admitted:
		acts = append(acts, "[Discard and take back its storage deposit]("+tx("Discard").AddArgs("ticketID", id).URL()+") (the badge stays)")
	}
	if len(acts) > 0 {
		b.WriteString(strings.Join(acts, " · ") + "\n")
	}
	res.Write(b.String())
}

func renderAgenda(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	id := strconv.Itoa(e.ID)
	var b strings.Builder
	b.WriteString("# Programme of " + inline(e.Title) + "\n\n")
	b.WriteString(longWhen(e) + "\n")
	if md := e.agenda.Markdown(e.Start.Location()); md != "" {
		b.WriteString(md + "\n")
	} else {
		b.WriteString("\nNo sessions yet.\n\n")
	}
	b.WriteString("## Talk proposals\n\nAnyone can offer a talk; the hosts put accepted ones on the programme. ")
	b.WriteString("[Propose a talk](" + tx("ProposeSession").AddArgs("eventID", id, "minutes", "20").URL() + ")\n\n")
	pending := e.agenda.Proposals(agenda.Pending)
	if len(pending) > 0 {
		b.WriteString("| # | Talk | Speaker | Length | Hosts |\n|---|---|---|---|---|\n")
		for _, p := range pending {
			pid := strconv.Itoa(p.ID)
			b.WriteString("| " + pid + " | " + cell(p.Title) + " | " + cell(p.Speaker) + " | " + strconv.Itoa(p.Minutes) + " min | [accept](" +
				tx("AcceptProposal").AddArgs("eventID", id, "proposalID", pid, "start", e.Start.Format(time.RFC3339)).URL() + ") · [reject](" +
				tx("RejectProposal").AddArgs("eventID", id, "proposalID", pid).URL() + ") |\n")
		}
		b.WriteString("\n")
	}
	if n := len(e.agenda.Proposals(agenda.Accepted)); n > 0 {
		b.WriteString(strconv.Itoa(n) + " proposal(s) accepted into the programme.")
	}
	if n := len(e.agenda.Proposals(agenda.Rejected)); n > 0 {
		b.WriteString(" " + strconv.Itoa(n) + " declined.")
	}
	b.WriteString("\n\n[Back to the event](" + link(":event/"+id) + ")\n")
	res.Write(b.String())
}

func renderFeedback(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	now := time.Now()
	id := strconv.Itoa(e.ID)
	var b strings.Builder
	b.WriteString("# Feedback on " + inline(e.Title) + "\n\n")
	b.WriteString("> Only guests **checked in at the door with a door code** can rate sessions and vote, once each. ")
	b.WriteString("A door code is shown only on the screen at the entrance, so these results come from people who were in the room.\n\n")
	sessions := e.agenda.Sessions()
	if len(sessions) > 0 {
		b.WriteString("## Sessions\n\n| Session | Speaker | Rating | Rate |\n|---|---|---|---|\n")
		for _, ss := range sessions {
			sid := strconv.Itoa(ss.ID)
			rate := "after it starts"
			if !now.Before(ss.Start) && now.Before(e.End.Add(feedbackWindow)) {
				var stars []string
				for n := 1; n <= 5; n++ {
					stars = append(stars, "["+strconv.Itoa(n)+"]("+tx("RateSession").AddArgs("eventID", id, "sessionID", sid, "stars", strconv.Itoa(n)).URL()+")")
				}
				rate = strings.Join(stars, " ")
			} else if !now.Before(e.End.Add(feedbackWindow)) {
				rate = "closed"
			}
			b.WriteString("| " + cell(ss.Title) + " | " + cell(ss.Speaker) + " | " + e.ratings.Stars(sid) + " | " + rate + " |\n")
		}
		b.WriteString("\n")
	}
	polls := e.polls.All()
	if len(polls) > 0 {
		b.WriteString("## Polls\n\n")
		for _, p := range polls {
			pid := strconv.Itoa(p.ID)
			b.WriteString(p.Markdown(now, func(o int) string {
				return tx("Vote").AddArgs("eventID", id, "pollID", pid, "option", strconv.Itoa(o)).URL()
			}) + "\n")
		}
	}
	if len(sessions) == 0 && len(polls) == 0 {
		b.WriteString("Nothing to rate yet.\n\n")
	}
	b.WriteString("[Back to the event](" + link(":event/"+id) + ")\n")
	res.Write(b.String())
}

func renderCalendar(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	var b strings.Builder
	b.WriteString("# Add " + inline(e.Title) + " to your calendar\n\n")
	b.WriteString("Save this as `event.ics` and open it, or use the download button on the [door screen page](" + doorScreenFor(e) + "&tools=1).\n\n")
	b.WriteString("```\n" + EventICS(e.ID) + "```\n\n")
	b.WriteString("Organisers: `GuestsCSV(" + strconv.Itoa(e.ID) + ")` returns the guest list as CSV for a spreadsheet.\n\n")
	b.WriteString("[Back to the event](" + link(":event/"+strconv.Itoa(e.ID)) + ")\n")
	res.Write(b.String())
}

func renderPoster(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	target := webHost() + link(":event/"+strconv.Itoa(e.ID))
	// A fixed mask keeps the on-chain QR cheap; every mask is valid.
	q, err := qrcode.EncodeWithMask(target, qrcode.Medium, 3)
	if err != nil {
		res.Write("# " + inline(e.Title) + "\n\nThe link is too long for a QR code.")
		return
	}
	var b strings.Builder
	b.WriteString("# " + inline(e.Title) + "\n\n")
	b.WriteString("### " + longWhen(e))
	if e.Venue != "" {
		b.WriteString(" · " + inline(e.Venue))
	}
	b.WriteString("\n\n" + q.Markdown("QR code to the event page") + "\n\n")
	b.WriteString("**Scan to get your ticket.** " + priceText(e.Price) + " · " + seatsLeft(e) + "\n\n")
	b.WriteString("`" + target + "`\n\n[Back to the event](" + link(":event/"+strconv.Itoa(e.ID)) + ")\n")
	res.Write(b.String())
}

func renderGuests(res *mux.ResponseWriter, req *mux.Request) {
	e := eventFromReq(res, req)
	if e == nil {
		return
	}
	var b strings.Builder
	b.WriteString("# Guests of " + inline(e.Title) + "\n\n")
	b.WriteString(count(e.seats, "seat") + " taken, " + strconv.Itoa(e.admitted) + " checked in, " +
		strconv.Itoa(len(e.waitlist)) + " waiting. Returned, refunded and discarded tickets are gone from the list.\n\n")
	if e.tickets.Size() == 0 {
		b.WriteString("No guests yet.\n")
	} else {
		b.WriteString("| Ticket | Holder | State | Checked in |\n|---|---|---|---|\n")
		n := 0
		e.tickets.Iterate("", "", func(_ string, v any) bool {
			t := v.(*Ticket)
			when := ""
			if t.Status == Admitted {
				when = doorTime(e, t.AdmittedAt)
				if t.AdmittedBy != "door" {
					when += " (by host)"
				}
			}
			state := t.Status.String()
			if t.Listed {
				state += ", for resale"
			}
			b.WriteString("| [#" + strconv.Itoa(t.Number) + "](" + link(":ticket/"+t.ID) + ") | [" + short(t.Holder) + "](" +
				link(":u/"+t.Holder.String()) + ") | " + state + " | " + when + " |\n")
			n++
			return n >= guestRows
		})
		if e.tickets.Size() > guestRows {
			b.WriteString("\n…and " + strconv.Itoa(e.tickets.Size()-guestRows) + " more.\n")
		}
	}
	b.WriteString("\n[Back to the event](" + link(":event/"+strconv.Itoa(e.ID)) + ")\n")
	res.Write(b.String())
}

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write("# Your tickets and badges\n\nPut your address after `:u/` in the URL, for example `:u/g1...`.\n")
		return
	}
	var b strings.Builder
	b.WriteString("# " + short(addr) + "\n\n")
	attended := listOf(&badges, addr)
	b.WriteString("## Badges (" + strconv.Itoa(len(attended)) + ")\n\n")
	if len(attended) == 0 {
		b.WriteString("No badges yet. Check in at an event to earn one.\n\n")
	} else {
		for i := len(attended) - 1; i >= 0; i-- {
			e := getEvent(attended[i])
			if e == nil {
				continue
			}
			b.WriteString("[" + badgeMarkdown(e) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ") ")
		}
		b.WriteString("\n\n")
	}
	held := listOf(&holdings, addr)
	rows := 0
	for i := len(held) - 1; i >= 0 && rows < guestRows; i-- {
		e := getEvent(held[i])
		if e == nil {
			continue
		}
		for _, n := range e.heldBy(addr) {
			t := e.ticket(n)
			if t == nil {
				continue
			}
			if rows == 0 {
				b.WriteString("## Tickets\n\n| Ticket | Event | When | State |\n|---|---|---|---|\n")
			}
			state := t.Status.String()
			if t.Listed {
				state += ", for resale"
			}
			if e.Cancelled {
				state += " · event cancelled"
			}
			b.WriteString("| [" + t.ID + "](" + link(":ticket/"+t.ID) + ") | [" + cell(e.Title) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ") | " +
				shortWhen(e.Start) + " | " + state + " |\n")
			rows++
		}
	}
	res.Write(b.String())
}

func renderHostGuide(res *mux.ResponseWriter, req *mux.Request) {
	in7 := time.Now().Add(7*24*time.Hour).UTC().Format("2006-01-02") + "T18:30:00+01:00"
	create := tx("CreateEvent").AddArgs(
		"title", "", "venue", "", "start", in7, "durationMinutes", "120",
		"capacity", "40", "price", "0", "maxPerAddr", "1", "markupBps", "1000", "noShowBps", "2000", "description", "").URL()
	var b strings.Builder
	b.WriteString("# Host an event\n\n")
	b.WriteString("1. **[Create it](" + create + ").** `start` is your local time with its offset, ")
	b.WriteString("for example `" + in7 + "`. `price` is in ugnot (1 GNOT = 1000000), 0 for free. ")
	b.WriteString("`maxPerAddr` caps tickets per address (resales count). `markupBps` caps resale over face value ")
	b.WriteString("(1000 = 10%, at most 5000). `noShowBps` is the share of the price you keep from a ticket that is never used ")
	b.WriteString("(2000 = 20%); its holder gets the rest back after the end.\n")
	b.WriteString("2. Add speakers and co-hosts from the event page. Print the poster: its QR code leads to the event page, where tickets stay on sale until the end, so people can still buy one at the door.\n")
	b.WriteString("3. **On the day,** open the door screen on a tablet or laptop at the entrance. It makes a secret seed that ")
	b.WriteString("never leaves the device and asks you to sign one `OpenDoor` transaction with the chain's anchor.\n")
	b.WriteString("4. Guests scan the screen with their phone and confirm `CheckIn` in their wallet. ")
	b.WriteString("Someone without a phone? Use *admit by hand* on the event page.\n")
	b.WriteString("5. **Getting paid:** ticket money stays in the realm until the event is over. Then `Withdraw` sends you the price ")
	b.WriteString("of every admitted ticket and the no-show fee of every unused one. Guests can give tickets back for a full ")
	b.WriteString("refund until the start; if you cancel, every ticket is refunded in full.\n\n")
	b.WriteString("## Why the door code works\n\n")
	b.WriteString("The screen shows code *L(n-1-i)* of a hash chain *L(k+1) = SHA-256(L(k))[:16]* during slot *i*; the realm ")
	b.WriteString("only stores the end of the chain. Each code hashes to the previous one, so the realm can check it, but no ")
	b.WriteString("one can compute the next code from what has been shown. A photo of the screen sent to a friend goes stale ")
	b.WriteString("within a slot or two. See [`doorcode`](" + pkgLink("doorcode/v2") + ").\n")
	res.Write(b.String())
}

// ---- helpers ----

// desk lists the tickets on the resale desk, oldest listing first.
func (e *Event) desk() []*Ticket {
	var out []*Ticket
	e.listed.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Ticket))
		return len(out) >= guestRows
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].ListedAt.Before(out[j-1].ListedAt); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func sendOf(ugnot int64) string {
	if ugnot == 0 {
		return ""
	}
	return strconv.FormatInt(ugnot, 10) + denom
}

func eventFromReq(res *mux.ResponseWriter, req *mux.Request) *Event {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil {
		res.Write("# Not found\n\nThat is not an event number.\n")
		return nil
	}
	e := getEvent(id)
	if e == nil {
		res.Write("# Not found\n\nThere is no event " + strconv.Itoa(id) + ".\n")
	}
	return e
}

func doorScreenFor(e *Event) string {
	q := url.Values{}
	q.Set("realm", selfPath)
	q.Set("event", strconv.Itoa(e.ID))
	q.Set("web", webHost())
	q.Set("chain", runtime.ChainID())
	q.Set("title", e.Title)
	q.Set("start", strconv.FormatInt(e.Start.Unix(), 10))
	return DoorScreenURL + "?" + q.Encode()
}

// link turns ":event/1" into this realm's gnoweb path.
func link(sub string) string {
	return strings.TrimPrefix(selfPath, runtime.ChainDomain()) + sub
}

// pkgLink is the gnoweb path of a package in this realm's namespace.
func pkgLink(name string) string {
	p := strings.TrimPrefix(selfPath, runtime.ChainDomain()) // /r/<ns>/doorlist/v3
	parts := strings.Split(p, "/")
	if len(parts) < 3 {
		return p
	}
	return "/p/" + parts[2] + "/" + name
}

// webHost is the gnoweb origin of the chain this realm runs on.
func webHost() string {
	switch runtime.ChainID() {
	case "gnoland-1":
		return "https://gno.land"
	case "onyx-1":
		return "https://onyx.testnets.gno.land"
	}
	return "http://127.0.0.1:8888" // gnodev
}

func inline(s string) string { return sanitize.InlineText(s) }

func cell(s string) string { return sanitize.TableCell(s) }

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func priceText(ugnot int64) string {
	if ugnot == 0 {
		return "free"
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + " GNOT"
}

func seatsLeft(e *Event) string {
	left := e.Capacity - e.seats
	if left <= 0 {
		return "full, waitlist open"
	}
	return strconv.Itoa(left) + " of " + strconv.Itoa(e.Capacity) + " left"
}

func shortWhen(t time.Time) string {
	return t.Format("Mon 2 Jan 15:04")
}

// doorTime shows a time in the event's zone, with the date when it is not
// the start day.
func doorTime(e *Event, t time.Time) string {
	t = t.In(e.Start.Location())
	if t.YearDay() == e.Start.YearDay() && t.Year() == e.Start.Year() {
		return t.Format("15:04")
	}
	return t.Format("2 Jan 15:04")
}

func longWhen(e *Event) string {
	end := e.End.In(e.Start.Location())
	s := e.Start.Format("Monday 2 January 2006, 15:04") + "–"
	if end.YearDay() == e.Start.YearDay() && end.Year() == e.Start.Year() {
		s += end.Format("15:04")
	} else {
		s += end.Format("2 Jan 2006 15:04")
	}
	return s + " (UTC" + e.Start.Format("-07:00") + ")"
}

func relative(e *Event, now time.Time) string {
	switch {
	case e.Cancelled:
		return "cancelled"
	case now.Before(e.Start):
		return "in " + humanDuration(e.Start.Sub(now))
	case now.Before(e.End):
		return "happening now"
	}
	return "ended " + humanDuration(now.Sub(e.End)) + " ago"
}

func humanDuration(d time.Duration) string {
	switch {
	case d >= 48*time.Hour:
		return ufmt.Sprintf("%d days", int(d.Hours()/24))
	case d >= 2*time.Hour:
		return ufmt.Sprintf("%d hours", int(d.Hours()))
	case d >= 2*time.Minute:
		return ufmt.Sprintf("%d minutes", int(d.Minutes()))
	}
	return "a moment"
}

func waitPosition(e *Event, n int) int {
	for i, x := range e.waitlist {
		if x == n {
			return i + 1
		}
	}
	return 0
}

// sortByStart is an insertion sort; the list holds at most 50 events.
func sortByStart(list []*Event) {
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && list[j].Start.Before(list[j-1].Start); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
}

// count writes n with its noun: "1 seat", "2 seats".
func count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}
