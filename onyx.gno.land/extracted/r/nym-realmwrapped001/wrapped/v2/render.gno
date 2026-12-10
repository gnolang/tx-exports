package wrapped

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const pageSize = 50

// Render pages:
//
//	""                           every season
//	"<season>"                   signers per persona
//	"<season>/<persona>[?page=N]" that persona's signers and their messages, 50 a page
//	"<season>/<address>"         one signature
func Render(path string) string {
	path, query, _ := strings.Cut(path, "?")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 1:
		return renderSeason(parts[0])
	case len(parts) == 2 && address(parts[1]).IsValid():
		return renderEntry(parts[0], address(parts[1]))
	case len(parts) == 2:
		return renderPersona(parts[0], parts[1], pageOf(query))
	}
	return "# Not found\n"
}

func renderHome() string {
	out := "# Realm Wrapped yearbook\n\n" +
		"Your gno.land season, unwrapped, then signed on chain. Each address proves the persona and " +
		"achievements from its own recap and leaves a line.\n\n"
	seasons.Iterate("", "", func(id string, v any) bool {
		out += ufmt.Sprintf("- [%s](%s:%s) · signers: %d\n", id, self, id, v.(*season).signers.Size())
		return false
	})
	return out
}

func renderSeason(id string) string {
	s := getSeason(id)
	if s == nil {
		return "# Not found\n"
	}
	status := "live, data as of " + sanitize.InlineText(s.dataAsOf)
	switch {
	case s.open:
		status = "open to every address, no recap needed: sign with SignDemo"
	case s.root == nil:
		status = "no root yet"
	case s.final:
		status = "final"
	}
	out := ufmt.Sprintf("# Season %s\n\n%s · signers: %d\n\n", id, status, s.signers.Size())
	if s.personas.Size() == 0 {
		return out + "No signatures yet.\n"
	}
	out += "| Persona | Signers |\n|---|---:|\n"
	s.personas.Iterate("", "", func(p string, v any) bool {
		out += ufmt.Sprintf("| [%s](%s:%s/%s) | %d |\n", p, self, id, p, v.(*avl.Tree).Size())
		return false
	})
	return out
}

func renderPersona(id, persona string, page int) string {
	s := getSeason(id)
	if s == nil {
		return "# Not found\n"
	}
	out := ufmt.Sprintf("# %s · season %s\n\n", sanitize.InlineText(persona), id)
	group := s.persona(persona)
	if group == nil {
		return out + "No signatures yet.\n"
	}
	pages := (group.Size() + pageSize - 1) / pageSize
	if page > pages {
		return out + ufmt.Sprintf("No page %d: there are %d.\n", page, pages)
	}
	out += "| Address | Achievements | Message |\n|---|---|---|\n"
	group.IterateByOffset((page-1)*pageSize, pageSize, func(addr string, _ any) bool {
		e := s.signers.Get(addr).(*entry)
		out += ufmt.Sprintf("| [%s](%s:%s/%s) | %s | %s |\n", short(addr), self, id, addr,
			strings.Join(e.achievements, ", "), messageCell(e))
		return false
	})
	if pages > 1 {
		out += "\n" + pager(id+"/"+persona, page, pages) + "\n"
	}
	return out
}

func renderEntry(id string, addr address) string {
	e := getEntry(id, addr)
	if e == nil {
		return "# Not found\n"
	}
	out := ufmt.Sprintf("# %s · season %s\n\n", short(addr.String()), id)
	out += ufmt.Sprintf("**Persona:** [%s](%s:%s/%s)\n\n", e.persona, self, id, e.persona)
	ach := "none"
	if len(e.achievements) > 0 {
		ach = strings.Join(e.achievements, ", ")
	}
	out += "**Achievements:** " + ach + "\n\n"
	out += ufmt.Sprintf("**Signed at block:** %d\n\n", e.height)
	if e.message != "" && !e.hidden {
		out += "> " + sanitize.InlineText(e.message) + "\n" // plain text: no links, emphasis or new blocks
	}
	return out
}

// pageOf reads page=N from a query string; anything else is page 1.
func pageOf(query string) int {
	for _, kv := range strings.Split(query, "&") {
		if v, ok := strings.CutPrefix(kv, "page="); ok {
			if n, err := strconv.Atoi(v); err == nil && n > 0 {
				return n
			}
		}
	}
	return 1
}

func pager(path string, page, pages int) string {
	out := ufmt.Sprintf("Page %d of %d", page, pages)
	if page > 1 {
		out += ufmt.Sprintf(" · [← previous](%s:%s?page=%d)", self, path, page-1)
	}
	if page < pages {
		out += ufmt.Sprintf(" · [next →](%s:%s?page=%d)", self, path, page+1)
	}
	return out
}

func messageCell(e *entry) string {
	if e.hidden {
		return "_hidden_"
	}
	return sanitize.TableCell(e.message)
}

func short(addr string) string {
	return addr[:8] + "…" + addr[len(addr)-4:]
}
