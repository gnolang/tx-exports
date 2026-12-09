package doorlist

import (
	"crypto/sha256"
	"encoding/base64"
	"strconv"
	"strings"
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
