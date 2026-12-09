package doorlist

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gly3c9dw3wsua4lh23eyth0xdtfpstzdmfk949/qrcode"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// DoorScreenURL is the static page hosts open on a tablet at the door. It
// runs in the browser and keeps the door seed there; see web/door.html.
const DoorScreenURL = "https://utkububa.github.io/doorlist/door.html"

var router *mux.Router

const (
	homeScan  = 50  // events listed as coming up, and newest events scanned for "Recently"
	guestRows = 300 // rows on a guest list page
)

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("event/{id}", renderEvent)
	router.HandleFunc("event/{id}/poster", renderPoster)
	router.HandleFunc("event/{id}/guests", renderGuests)
	router.HandleFunc("u/{addr}", renderUser)
	router.HandleFunc("host", renderHostGuide)
}

// Render serves the realm's pages in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

// ---- pages ----

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	var b strings.Builder
	b.WriteString("# Doorlist\n\n")
	b.WriteString("*Events on gno.land with a door that knows who came.*\n\n")
	b.WriteString("Take a ticket here. At the venue, scan the QR code on the door screen: it changes every minute, ")
	b.WriteString("so only people who are really there can check in. Everyone who walks in gets a badge ")
	b.WriteString("that other realms can read.\n\n")
	b.WriteString("[Host an event](" + link(":host") + ") · [Your badges](" + link(":u/YOUR_ADDRESS") + ") (put your address in the URL)\n\n")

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
	sortByStart(upcoming) // soonest first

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
	b.WriteString("---\n\nFor builders: `import \"" + realmPath() + "\"` and call `HasAttended(eventID, addr)` or `AttendedHostedBy(addr, host)` ")
	b.WriteString("to open doors in your own realm (anyone can host, so count the hosts you trust). The QR codes on these pages are drawn on chain by [`qrcode`](" + pkgLink("qrcode") + ").\n")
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
		b.WriteString("> **Cancelled.** " + inline(e.CancelNote) + "\n> Guests can take their payment back: [claim refund](" + txlink.Realm(selfPath).NewLink("ClaimRefund").AddArgs("eventID", id).URL() + ").\n\n")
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
	b.WriteString("  \n**Ticket** " + priceText(e.Price) + "\n\n")

	if !e.Cancelled && now.Before(e.Start) {
		get := txlink.Realm(selfPath).NewLink("GetTicket").AddArgs("eventID", id)
		label := "Get a ticket"
		if e.seats >= e.Capacity {
			label = "Join the waitlist"
		}
		if e.Price > 0 {
			get = get.SetSend(strconv.FormatInt(e.Price, 10) + denom)
			label += " (" + priceText(e.Price) + ")"
		}
		b.WriteString("**[" + label + "](" + get.URL() + ")** · [Give my ticket back](" + txlink.Realm(selfPath).NewLink("ReturnTicket").AddArgs("eventID", id).URL() + ")")
	} else if !e.Cancelled && now.Before(e.End) {
		b.WriteString("Happening now. At the door, scan the code on the screen.")
	}
	b.WriteString(" · [Poster](" + link(":event/"+id+"/poster") + ") · [Guest list](" + link(":event/"+id+"/guests") + ")\n\n")

	if e.Description != "" {
		b.WriteString(sanitize.Block(e.Description) + "\n\n")
	}
	if len(e.Speakers) > 0 {
		b.WriteString("## Programme\n\n")
		for i, s := range e.Speakers {
			b.WriteString(strconv.Itoa(i+1) + ". **" + inline(s.Name) + "**")
			if s.Talk != "" {
				b.WriteString(": " + inline(s.Talk))
			}
			if s.Addr != "" {
				b.WriteString(" · [" + short(s.Addr) + "](" + link(":u/"+s.Addr.String()) + ")")
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Door\n\n")
	switch {
	case e.Cancelled:
		b.WriteString("Closed.\n\n")
	case e.door != nil && e.door.IsOpen(now):
		b.WriteString("**Open** until " + e.door.Closes().In(e.Start.Location()).Format("15:04") + ". Scan the QR code on the door screen to check in.\n\n")
	case e.door != nil && now.Before(e.door.Opens()):
		b.WriteString("Opens at " + e.door.Opens().In(e.Start.Location()).Format("15:04") + ".\n\n")
	default:
		b.WriteString("Closed. The hosts open it with the door screen when guests arrive.\n\n")
	}
	b.WriteString("Hosted by [" + short(e.Owner) + "](" + link(":u/"+e.Owner.String()) + ")")
	for _, h := range e.CoHosts {
		b.WriteString(", [" + short(h) + "](" + link(":u/"+h.String()) + ")")
	}
	b.WriteString(". Hosts: [door screen](" + doorScreenFor(e) + ") · [admit by hand](" +
		txlink.Realm(selfPath).NewLink("Admit").AddArgs("eventID", id).URL() + ") · [add a speaker](" +
		txlink.Realm(selfPath).NewLink("AddSpeaker").AddArgs("eventID", id).URL() + ")")
	if w := e.Withdrawable(now); w > 0 {
		b.WriteString(" · [withdraw " + priceText(w) + "](" + txlink.Realm(selfPath).NewLink("Withdraw").AddArgs("eventID", id).URL() + ")")
	}
	b.WriteString("\n")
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
	b.WriteString(strconv.Itoa(e.seats) + " seats taken, " + strconv.Itoa(e.admitted) + " checked in, " +
		strconv.Itoa(len(e.waitlist)) + " waiting.\n\n")
	if len(e.order) == 0 {
		b.WriteString("No guests yet.\n")
	} else {
		b.WriteString("| # | Guest | Status | Checked in |\n|---|---|---|---|\n")
		for i, a := range e.order {
			if i == guestRows {
				b.WriteString("\n…and " + strconv.Itoa(len(e.order)-guestRows) + " more.\n")
				break
			}
			t := e.ticket(a)
			when := ""
			if t.Status == Admitted {
				when = t.AdmittedAt.In(e.Start.Location()).Format("15:04")
				if t.AdmittedBy != "door" {
					when += " (by host)"
				}
			}
			b.WriteString("| " + strconv.Itoa(t.Number) + " | [" + short(a) + "](" + link(":u/"+a.String()) + ") | " +
				t.Status.String() + " | " + when + " |\n")
		}
	}
	b.WriteString("\n[Back to the event](" + link(":event/"+strconv.Itoa(e.ID)) + ")\n")
	res.Write(b.String())
}

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write("# Your badges\n\nPut your address after `:u/` in the URL, for example `:u/g1...`.\n")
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
	if len(held) > 0 {
		b.WriteString("## Tickets\n\n| Event | When | Status |\n|---|---|---|\n")
		for i := len(held) - 1; i >= 0; i-- {
			e := getEvent(held[i])
			if e == nil {
				continue
			}
			t := e.ticket(addr)
			status := t.Status.String()
			if t.Status == Waitlisted {
				status += " #" + strconv.Itoa(waitPosition(e, addr))
			}
			if e.Cancelled && t.Status != Refunded && t.Status != Returned {
				status += " · event cancelled"
			}
			b.WriteString("| [" + cell(e.Title) + "](" + link(":event/"+strconv.Itoa(e.ID)) + ") | " + shortWhen(e.Start) + " | " + status + " |\n")
		}
	}
	res.Write(b.String())
}

func renderHostGuide(res *mux.ResponseWriter, req *mux.Request) {
	in7 := time.Now().Add(7*24*time.Hour).UTC().Format("2006-01-02") + "T18:30:00+01:00"
	create := txlink.Realm(selfPath).NewLink("CreateEvent").AddArgs(
		"title", "", "venue", "", "start", in7, "durationMinutes", "120",
		"capacity", "40", "price", "0", "description", "").URL()
	var b strings.Builder
	b.WriteString("# Host an event\n\n")
	b.WriteString("1. **[Create it](" + create + ").** `start` is your local time with its offset, ")
	b.WriteString("for example `" + in7 + "`. `price` is in ugnot (1 GNOT = 1000000), 0 for free.\n")
	b.WriteString("2. Add speakers and co-hosts from the event page. Print the poster: its QR code leads to the event page.\n")
	b.WriteString("3. **On the day,** open the door screen on a tablet or laptop at the entrance. It makes a secret seed that ")
	b.WriteString("never leaves the device and asks you to sign one `OpenDoor` transaction with the chain's anchor.\n")
	b.WriteString("4. Guests scan the screen with their phone and confirm `CheckIn` in their wallet. ")
	b.WriteString("Someone without a phone? Use *admit by hand* on the event page.\n")
	b.WriteString("5. Paid tickets: what admitted guests paid is yours at once; seats of people who did not come are yours ")
	b.WriteString("after the end. Guests can give tickets back for a full refund until the start.\n\n")
	b.WriteString("## Why the door code works\n\n")
	b.WriteString("The screen shows code *L(n-1-i)* of a hash chain *L(k+1) = SHA-256(L(k))[:16]* during minute *i*; the realm ")
	b.WriteString("only stores the end of the chain. Each code hashes to the previous one, so the realm can check it, but no ")
	b.WriteString("one can compute the next code from what has been shown. A photo of the screen sent to a friend works for ")
	b.WriteString("a minute or two at most. See [`doorcode`](" + pkgLink("doorcode") + ").\n")
	res.Write(b.String())
}

// ---- helpers ----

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
	q.Set("realm", realmPath())
	q.Set("event", strconv.Itoa(e.ID))
	q.Set("web", webHost())
	q.Set("chain", runtime.ChainID())
	q.Set("title", e.Title)
	q.Set("start", strconv.FormatInt(e.Start.Unix(), 10))
	return DoorScreenURL + "?" + q.Encode()
}

// selfPath is this realm's package path, e.g. gno.land/r/g1.../doorlist,
// read once while the package initializes.
var selfPath = unsafe.CurrentRealm().PkgPath()

func realmPath() string { return selfPath }

// link turns ":event/1" into this realm's gnoweb path.
func link(sub string) string {
	return strings.TrimPrefix(realmPath(), runtime.ChainDomain()) + sub
}

func pkgLink(name string) string {
	p := strings.TrimPrefix(realmPath(), runtime.ChainDomain())
	p = strings.Replace(p, "/r/", "/p/", 1)
	return p[:strings.LastIndex(p, "/")+1] + name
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
		return strconv.FormatInt(whole, 10) + "\u00a0GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + "\u00a0GNOT"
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

func longWhen(e *Event) string {
	end := e.End.In(e.Start.Location())
	s := e.Start.Format("Monday 2 January 2006, 15:04") + "–"
	if end.YearDay() == e.Start.YearDay() && end.Year() == e.Start.Year() {
		s += end.Format("15:04")
	} else {
		s += end.Format("2 Jan 15:04")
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

func waitPosition(e *Event, addr address) int {
	for i, a := range e.waitlist {
		if a == addr {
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
