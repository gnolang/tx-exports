package doorlist

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"
	"time"
)

// badgeMarkdown draws an attendance badge for an event: a gnome hat in a
// colour of its own, the event's initials and its date. It is a base64 SVG
// data URI, so gnoweb shows it without any server.
func badgeMarkdown(e *Event) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(e.ID) + "|" + e.Title))
	hue := (int(sum[0])<<8 | int(sum[1])) % 360
	h := strconv.Itoa(hue)
	h2 := strconv.Itoa((hue + 40) % 360)

	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="120" height="140" viewBox="0 0 120 140">` +
		`<circle cx="60" cy="78" r="54" fill="hsl(` + h + `,55%,92%)" stroke="hsl(` + h + `,45%,40%)" stroke-width="4"/>` +
		`<polygon points="60,8 30,62 90,62" fill="hsl(` + h + `,65%,48%)"/>` +
		`<rect x="24" y="58" width="72" height="10" rx="5" fill="hsl(` + h2 + `,50%,35%)"/>` +
		`<circle cx="60" cy="8" r="6" fill="hsl(` + h2 + `,70%,85%)"/>` +
		`<text x="60" y="100" font-family="Georgia,serif" font-size="26" font-weight="bold" text-anchor="middle" fill="hsl(` + h + `,45%,25%)">` +
		initials(e.Title) + `</text>` +
		`<text x="60" y="120" font-family="Verdana,sans-serif" font-size="10" text-anchor="middle" fill="hsl(` + h + `,30%,30%)">` +
		strings.ToUpper(e.Start.Format("2 Jan 2006")) + `</text></svg>`
	return "![" + inline(e.Title) + " badge](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

// initials keeps up to three letters or digits, one per word.
func initials(title string) string {
	out := ""
	for _, w := range strings.Fields(title) {
		for _, r := range w {
			if (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
				out += strings.ToUpper(string(r))
				break
			}
		}
		if len(out) == 3 {
			break
		}
	}
	if out == "" {
		return "*"
	}
	return out
}

// ticketMarkdown draws a ticket as gnoweb shows it on the ticket's page:
// event, number, holder, and a stamp for its state. Whoever checks a door
// by hand reads the stamp.
func ticketMarkdown(e *Event, t *Ticket) string {
	stamp, colour := "VALID", "#2f7a3a"
	switch {
	case e.Cancelled:
		stamp, colour = "CANCELLED", "#8a2b1f"
	case t.Status == Admitted:
		stamp, colour = "ADMITTED", "#1f5f8a"
	case t.Status == Waitlisted:
		stamp, colour = "WAITLIST", "#9a6a12"
	case t.Listed && time.Now().Before(e.Start):
		stamp, colour = "FOR RESALE", "#9a6a12"
	}
	h := strconv.Itoa(hueOf(e))
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="520" height="200" viewBox="0 0 520 200">` +
		`<rect x="2" y="2" width="516" height="196" rx="18" fill="#f6ecd9" stroke="hsl(` + h + `,45%,40%)" stroke-width="4"/>` +
		`<rect x="2" y="2" width="120" height="196" rx="18" fill="hsl(` + h + `,55%,45%)"/>` +
		`<line x1="122" y1="14" x2="122" y2="186" stroke="#f6ecd9" stroke-width="3" stroke-dasharray="6 6"/>` +
		`<polygon points="62,34 38,80 86,80" fill="#f6ecd9"/><rect x="32" y="78" width="60" height="8" rx="4" fill="#2b2118"/>` +
		`<text x="62" y="130" font-family="Georgia,serif" font-size="30" font-weight="bold" text-anchor="middle" fill="#f6ecd9">#` +
		strconv.Itoa(t.Number) + `</text>` +
		`<text x="62" y="160" font-family="Verdana,sans-serif" font-size="11" text-anchor="middle" fill="#f6ecd9">DOORLIST</text>` +
		`<text x="146" y="52" font-family="Georgia,serif" font-size="22" font-weight="bold" fill="#2b2118">` + xmlText(e.Title, 34) + `</text>` +
		`<text x="146" y="80" font-family="Verdana,sans-serif" font-size="13" fill="#5a4636">` + xmlText(e.Start.Format("Mon 2 Jan 2006, 15:04"), 40) + `</text>` +
		`<text x="146" y="102" font-family="Verdana,sans-serif" font-size="13" fill="#5a4636">` + xmlText(e.Venue, 44) + `</text>` +
		`<text x="146" y="128" font-family="Menlo,monospace" font-size="12" fill="#5a4636">holder ` + xmlText(short(t.Holder), 30) + `</text>` +
		`<g transform="rotate(-8 400 160)"><rect x="300" y="138" width="200" height="44" rx="8" fill="none" stroke="` + colour + `" stroke-width="4"/>` +
		`<text x="400" y="168" font-family="Verdana,sans-serif" font-size="20" font-weight="bold" text-anchor="middle" fill="` + colour + `">` + stamp + `</text></g>` +
		`</svg>`
	return "![ticket " + t.ID + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func hueOf(e *Event) int {
	sum := sha256.Sum256([]byte(strconv.Itoa(e.ID) + "|" + e.Title))
	return (int(sum[0])<<8 | int(sum[1])) % 360
}

// xmlText escapes s for SVG text and cuts it to max runes.
func xmlText(s string, max int) string {
	var b strings.Builder
	n := 0
	for _, r := range s {
		if n == max {
			b.WriteString("…")
			break
		}
		n++
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		case '"':
			b.WriteString("&quot;")
		case '\'':
			b.WriteString("&#39;")
		default:
			if r < 0x20 {
				continue
			}
			b.WriteRune(r)
		}
	}
	return b.String()
}
