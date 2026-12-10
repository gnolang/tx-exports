package badge

import (
	"strconv"
	"strings"

	"gno.land/p/nym-headcount001/dots"
	"gno.land/r/nym-headcount001/headcount"
)

// self is this realm's own path, kept to link to the board next to it.
var self string

func init(cur realm) {
	self = cur.PkgPath()
}

const (
	domain     = "gno.land"
	maxPathLen = 256
	maxDots    = 20
	height     = 44
	step       = 16 // from one dot to the next
)

// For returns one line of markdown: a small picture of how many people
// have used the realm at path and how many of them came back on another
// day, linked to that realm's page on the board. A realm shows its own
// badge from Render:
//
//	func Render(path string) string {
//		return "# Dice\n\n" + badge.For("gno.land/r/alice/dice") + "\n"
//	}
//
// The numbers are read from Headcount each time the page is drawn.
func For(path string) string {
	full, ok := cleanRealmPath(path)
	if !ok {
		return "*Headcount badge: not a realm path.*"
	}
	if !headcount.Has(full) {
		svg := draw(0, 0, "Not counted yet", "Headcount")
		return "[" + dots.Image(svg, "Headcount: this realm has not been counted yet") + "](" + boardLink("how") + ")"
	}
	users := headcount.Users(full)
	returning := headcount.Returning(full)
	alt := "Headcount: " + people(users) + " " + hasHave(users) + " used this realm, " +
		num(returning) + " came back on another day"
	return "[" + dots.Image(picture(users, returning), alt) + "](" + boardLink(short(full)) + ")"
}

// Render shows the badge of any counted realm, with the line to copy.
//
//	""              what the badge is, with the sample well as an example
//	"r/alice/dice"  the badge of one realm and the code that shows it
func Render(path string) string {
	route := strings.Trim(path, "/")
	if i := strings.IndexByte(route, '?'); i >= 0 {
		route = route[:i]
	}
	if route == "" {
		return renderHome()
	}
	full, ok := cleanRealmPath(route)
	if !ok {
		return "# Not a realm path\n\nA realm path looks like `r/alice/dice`.\n\n[Back](" + strings.TrimPrefix(self, domain) + ")\n"
	}
	// full passed cleanRealmPath, so it is safe to print.
	var b strings.Builder
	b.WriteString("# Badge for " + short(full) + "\n\n")
	b.WriteString(For(full) + "\n\n")
	if !headcount.Has(full) {
		b.WriteString("This realm has not been counted yet. Its badge fills in after its first call to `headcount.Hit`.\n\n")
	}
	b.WriteString("Show it on the realm's own page with one line in `Render`:\n\n")
	b.WriteString(snippet(full))
	b.WriteString("\n[All badges](" + strings.TrimPrefix(self, domain) + ") · [The board](" + boardLink("") + ")\n")
	return b.String()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Headcount badge\n\n")
	b.WriteString("**Show your realm's real users on your realm's own page.**\n\n")
	b.WriteString("The badge draws how many people have used a realm, one dot each, with the people who came back on another day in red. " +
		"It is read from Headcount every time the page is drawn, and it links to the realm's page on the board, where every number can be checked.\n\n")
	well := sibling("well")
	if headcount.Has(well) {
		b.WriteString("For example, the sample well:\n\n" + For(well) + "\n\n")
	}
	b.WriteString("## Add it\n\n")
	b.WriteString("Count your realm with Headcount first ([how](" + boardLink("how") + ")), then add one line to `Render`:\n\n")
	b.WriteString(snippet("gno.land/r/alice/dice"))
	b.WriteString("\nTo see the badge of any counted realm, add its path to this page's address, for example [" +
		short(well) + "](" + strings.TrimPrefix(self, domain) + ":" + short(well) + ").\n\n")
	b.WriteString("Above twenty people one dot stands for a round number of them, and the badge says how many.\n\n")
	b.WriteString("[The board](" + boardLink("") + ")\n")
	return b.String()
}

func snippet(path string) string {
	return "```go\nimport \"" + self + "\"\n\nfunc Render(path string) string {\n\treturn \"# My realm\\n\\n\" + badge.For(\"" +
		path + "\") + \"\\n\"\n}\n```\n"
}

// picture draws the badge of a counted realm.
func picture(users, returning int64) string {
	if returning > users {
		returning = users
	}
	if returning < 0 {
		returning = 0
	}
	unit := dots.Unit(users, maxDots)
	note := "counted on chain · Headcount"
	if unit > 1 {
		note = "one dot is " + num(unit) + " people · Headcount"
	}
	return draw(ceilDiv(users, unit), ceilDiv(returning, unit), people(users)+" · "+num(returning)+" came back", note)
}

// draw makes the SVG: n dots, the first solid of them red, then two
// lines of text. The colours are the dots package defaults, which read
// on the light and the dark gnoweb theme.
func draw(n, solid int64, line1, line2 string) string {
	st := dots.Default
	textX := 0
	if n > 0 {
		textX = int(n)*step + 8
	}
	w := textX + maxInt(len([]rune(line1))*9, len([]rune(line2))*7) + 8
	ws, hs := strconv.Itoa(w), strconv.Itoa(height)

	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ` + ws + ` ` + hs + `" width="` + ws + `" height="` + hs + `">`)
	for i := int64(0); i < n; i++ {
		x := strconv.Itoa(int(i)*step + 8)
		if i < solid {
			b.WriteString(`<circle cx="` + x + `" cy="22" r="7" fill="` + st.Solid + `"/>`)
		} else {
			b.WriteString(`<circle cx="` + x + `" cy="22" r="5.9" fill="none" stroke="` + st.Ring + `" stroke-width="2.2"/>`)
		}
	}
	font := `font-family="ui-sans-serif,system-ui,-apple-system,Segoe UI,sans-serif"`
	tx := strconv.Itoa(textX)
	b.WriteString(`<text x="` + tx + `" y="19" ` + font + ` font-size="15" font-weight="600" fill="` + st.Text + `">` + escape(line1) + `</text>`)
	b.WriteString(`<text x="` + tx + `" y="37" ` + font + ` font-size="12" fill="` + st.Text + `">` + escape(line2) + `</text>`)
	b.WriteString(`</svg>`)
	return b.String()
}

// ---- small helpers ----

// boardLink links to a page of the board that sits next to this realm.
func boardLink(route string) string {
	board := strings.TrimPrefix(strings.TrimSuffix(self, "/badge")+"/board", domain)
	if route == "" {
		return board
	}
	return board + ":" + route
}

// sibling is a realm in the same namespace: sibling("well") is the
// sample well next to Headcount.
func sibling(name string) string {
	return strings.TrimSuffix(self, "/headcount/badge") + "/" + name
}

// cleanRealmPath accepts "r/x/y" or "gno.land/r/x/y" and returns the
// full path. Only the characters a package path can contain pass, so
// the result can be printed without further care.
func cleanRealmPath(s string) (string, bool) {
	if !strings.HasPrefix(s, domain+"/") {
		s = domain + "/" + s
	}
	if len(s) > maxPathLen || !strings.HasPrefix(s, domain+"/r/") {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '/' || c == '_' || c == '-' || c == '.'
		if !ok {
			return "", false
		}
	}
	return s, true
}

func short(path string) string {
	return strings.TrimPrefix(path, domain+"/")
}

func ceilDiv(n, unit int64) int64 {
	if n <= 0 || unit <= 0 {
		return 0
	}
	return (n + unit - 1) / unit
}

// escape makes any string safe as SVG text.
func escape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&#39;")
	return r.Replace(s)
}

// num writes 12345 as "12,345".
func num(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	if neg {
		return "-" + s
	}
	return s
}

func people(n int64) string {
	if n == 1 {
		return "1 person"
	}
	return num(n) + " people"
}

func hasHave(n int64) string {
	if n == 1 {
		return "has"
	}
	return "have"
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
