package wrapped

import (
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1qe24fyqlcuswu2lsc7sanzyfd2dfkja7eg5t4k/card/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	pageSize   = 9   // cards on a page
	latest     = 3   // cards per season on the front page
	thumbWidth = 230 // three to a row on gnoweb
	cardWidth  = 400
)

const (
	site    = "https://realmwrapped.wookjin.cloud"
	checkIt = "https://github.com/wookja-0/realm-wrapped#check-the-root"
)

// Render pages:
//
//	""                          every season, with its newest cards
//	"<season>[?after=<address>]" the season's cards, newest first, from the one after an address's
//	"<season>/<address>"        one signature
//
// Every page reads at most pageSize signatures, however many there are.
func Render(path string) string {
	path, query, _ := strings.Cut(path, "?")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 1:
		return renderSeason(parts[0], afterOf(query))
	case len(parts) == 2 && address(parts[1]).IsValid():
		return renderEntry(parts[0], address(parts[1]))
	}
	return "# Not found\n"
}

func renderHome() string {
	out := "# Realm Wrapped yearbook\n\n" +
		"Your gno.land season, unwrapped, then signed on chain. Each address proves the persona, " +
		"achievements and numbers from its own recap, and the realm draws its card.\n\n" +
		"[Open your recap and sign](" + site + ") · [Sign the demo season](" + self + ":" + demoSeason + "), no activity needed\n\n"
	seasons.ReverseIterate("", "", func(id string, v any) bool {
		s := v.(*season)
		out += ufmt.Sprintf("## [%s](%s:%s)\n\nsigners: %d\n\n", seasonTitle(id), self, id, s.signers.Size())
		wall, _ := s.wall(id, s.entry(s.newest), latest)
		out += wall + "\n"
		return false
	})
	return out
}

func renderSeason(id string, after address) string {
	s := getSeason(id)
	if s == nil {
		return "# Not found\n"
	}
	status := "live, data as of " + sanitize.InlineText(s.dataAsOf)
	switch {
	case s.open:
		status = "open to every address, no recap needed"
	case s.final:
		status = "final"
	}
	out := ufmt.Sprintf("# %s\n\n%s · signers: %d\n\n", seasonTitle(id), status, s.signers.Size())
	if s.open {
		out += "<gno-form exec=\"SignDemo\">\n<gno-input name=\"message\" placeholder=\"Leave a line for the yearbook, up to 140 characters\" />\n</gno-form>\n\n"
	}
	if s.signers.Size() == 0 {
		return out + "No signatures yet.\n"
	}
	from := s.entry(s.newest)
	if after != "" {
		last := s.entry(after)
		if last == nil {
			return "# Not found\n"
		}
		from = s.entry(last.prev)
	}
	wall, last := s.wall(id, from, pageSize)
	out += wall + "\n"
	if after != "" {
		out += ufmt.Sprintf("[← newest](%s:%s)", self, id)
	}
	if last != nil && last.prev != "" {
		if after != "" {
			out += " · "
		}
		out += ufmt.Sprintf("[older →](%s:%s?after=%s)", self, id, last.addr.String())
	}
	out += "\n"
	if s.open || after != "" {
		return out
	}
	out += "\n| Persona | Signers |\n|---|---:|\n"
	for _, p := range card.Personas() {
		if n := s.count[p]; n > 0 {
			out += ufmt.Sprintf("| %s | %d |\n", card.Title(p), n)
		}
	}
	return out + ufmt.Sprintf("\nThe root, from mainnet up to block %d ([check it](%s)):\n\n`%s`\n", s.block, checkIt, hex.EncodeToString(s.root))
}

func renderEntry(id string, addr address) string {
	e := getEntry(id, addr)
	if e == nil {
		return "# Not found\n"
	}
	s := getSeason(id)
	out := ufmt.Sprintf("# %s · %s\n\n", short(addr.String()), seasonTitle(id))
	out += s.card(id, e).Markdown(cardWidth) + "\n\n"
	if line := s.line(e); line != "" {
		out += "> " + line + "\n\n"
	}
	out += ufmt.Sprintf("**Persona:** %s\n\n", card.Title(e.persona))
	ach := "none"
	if ids := e.ids(); len(ids) > 0 {
		ach = strings.Join(ids, ", ")
	}
	out += "**Achievements:** " + ach + "\n\n"
	out += ufmt.Sprintf("**Signed at block:** %d\n\n", e.height)
	out += ufmt.Sprintf("Yours? [Take it back](%s$help&func=Unsign&seasonID=%s), and its storage deposit returns to your wallet.\n", self, id)
	return out
}

// wall shows up to size cards, newest first, from one signature on, each a link to its signature. It
// returns the last one shown.
func (s *season) wall(id string, from *entry, size int) (out string, last *entry) {
	for e := from; e != nil && size > 0; e, size = s.entry(e.prev), size-1 {
		if out != "" {
			out += "\n<gno-columns-sep />\n\n"
		}
		addr := e.addr.String()
		out += "[" + s.card(id, e).Markdown(thumbWidth) + "](" + self + ":" + id + "/" + addr + ")\n\n" + short(addr) + "\n\n"
		if line := s.line(e); line != "" {
			out += "> " + line + "\n"
		}
		last = e
	}
	if out != "" {
		out = "<gno-columns>\n" + out + "</gno-columns>\n"
	}
	return out, last
}

// line is a signature's message as plain text (no links, emphasis or new blocks), or "" for none or a
// hidden one.
func (s *season) line(e *entry) string {
	if s.muted.Has(e.addr.String()) {
		return ""
	}
	return sanitize.InlineText(e.message)
}

// afterOf reads after=<address> from a query string.
func afterOf(query string) address {
	for _, kv := range strings.Split(query, "&") {
		if v, ok := strings.CutPrefix(kv, "after="); ok && address(v).IsValid() {
			return address(v)
		}
	}
	return ""
}

// seasonTitle is "Season 1" for "s1", "Demo season" for the demo, and the id otherwise.
func seasonTitle(id string) string {
	if id == demoSeason {
		return "Demo season"
	}
	if n, ok := strings.CutPrefix(id, "s"); ok {
		if _, err := strconv.Atoi(n); err == nil {
			return "Season " + n
		}
	}
	return id
}

func short(addr string) string {
	return addr[:8] + "…" + addr[len(addr)-4:]
}
