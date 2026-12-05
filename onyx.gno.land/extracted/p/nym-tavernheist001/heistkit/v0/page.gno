package heistkit

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Page is the standard layout of a level's gnoweb page. It is built fresh in
// Render and never stored. Title, Threat, QC, File and Actions labels are
// escaped; DocsURL is URL-sanitized. Lore, State and Hints are TRUSTED:
// realm-authored markdown only, never player text (escape it with Text first).
type Page struct {
	PkgPath string
	Order   int
	Title   string
	Lore    string // trusted, realm-authored
	Threat  string
	QC      string
	DocsURL string
	File    string      // the vulnerable source file to read
	Actions [][2]string // label, href (realm-built)
	Hints   []string
	Shown   int    // hints unlocked
	State   string // trusted markdown describing a player's instance
	Solvers int
}

// Render lays out the page.
func (p Page) Render() string {
	var b strings.Builder
	b.WriteString("# " + Text(p.Title) + "\n\n*Cask " + Numeral(p.Order) + "*\n\n")
	b.WriteString("> " + p.Lore + "\n>\n> — the Barkeep\n\n")
	b.WriteString("- **Threat:** " + Text(p.Threat) + "\n")
	b.WriteString("- **Review guide:** [" + Text(p.QC) + "](" + sanitize.URL(p.DocsURL) + ")\n")
	b.WriteString("- **Solved by:** " + strconv.Itoa(p.Solvers) + "\n\n")
	b.WriteString("Read the lock: [" + Text(p.File) + "](" + SourceLink(p.PkgPath, p.File) + ")\n\n")
	if len(p.Actions) > 0 {
		b.WriteString("## Actions\n\n")
		for _, a := range p.Actions {
			b.WriteString(Button(a[0], a[1]) + " ")
		}
		b.WriteString("\n\n")
	}
	if p.State != "" {
		b.WriteString("## Your instance\n\n" + p.State + "\n\n")
	} else {
		b.WriteString("See your instance: add `:player/<your g1 address>` to this page's URL.\n\n")
	}
	b.WriteString(Hints(p.PkgPath, p.Hints, p.Shown))
	return b.String()
}

// ParseLevelPath reads "hint/<n>" and "player/<g1addr>" segments, in any order.
func ParseLevelPath(path string) (hints int, player address) {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		for _, kv := range strings.Split(path[i+1:], "&") {
			if strings.HasPrefix(kv, "player=") {
				player = address(strings.TrimPrefix(kv, "player="))
			}
		}
		path = path[:i]
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	for i := 0; i+1 < len(parts); i += 2 {
		switch parts[i] {
		case "hint":
			if n, err := strconv.Atoi(parts[i+1]); err == nil && n >= 0 && n <= 3 {
				hints = n
			}
		case "player":
			player = address(parts[i+1])
		}
	}
	if !player.IsValid() {
		player = ""
	}
	return hints, player
}
