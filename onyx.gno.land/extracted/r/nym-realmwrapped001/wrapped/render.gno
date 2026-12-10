package wrapped

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render pages:
//
//	""                   every season
//	"<season>"           signers per persona
//	"<season>/<persona>" that persona's signers and their messages
//	"<season>/<address>" one signature
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 1:
		return renderSeason(parts[0])
	case len(parts) == 2 && address(parts[1]).IsValid():
		return renderEntry(parts[0], address(parts[1]))
	case len(parts) == 2:
		return renderPersona(parts[0], parts[1])
	}
	return "# Not found\n"
}

func renderHome() string {
	out := "# Realm Wrapped yearbook\n\n" +
		"Your gno.land season, unwrapped, then signed on chain. Each address proves the persona and " +
		"achievements from its own recap and leaves a line.\n\n"
	if seasons.Size() == 0 {
		return out + "No season yet.\n"
	}
	seasons.Iterate("", "", func(id string, v any) bool {
		out += ufmt.Sprintf("- [%s](%s:%s) · signers: %d\n", id, self, id, countSigners(id))
		return false
	})
	return out
}

func renderSeason(id string) string {
	s := getSeason(id)
	if s == nil {
		return "# Not found\n"
	}
	status := "live, data as of " + s.dataAsOf
	switch {
	case s.open:
		status = "open to every address, no recap needed: sign with SignDemo"
	case s.final:
		status = "final"
	}
	out := ufmt.Sprintf("# Season %s\n\n%s · signers: %d\n\n", id, status, countSigners(id))
	counts := map[string]int{}
	var order []string
	prefix := id + "/"
	byPersona.Iterate(prefix, prefixEnd(prefix), func(key string, _ any) bool {
		p := strings.Split(key, "/")[1]
		if counts[p] == 0 {
			order = append(order, p)
		}
		counts[p]++
		return false
	})
	if len(order) == 0 {
		return out + "No signatures yet.\n"
	}
	out += "| Persona | Signers |\n|---|---:|\n"
	for _, p := range order {
		out += ufmt.Sprintf("| [%s](%s:%s/%s) | %d |\n", p, self, id, p, counts[p])
	}
	return out
}

func renderPersona(id, persona string) string {
	if getSeason(id) == nil {
		return "# Not found\n"
	}
	out := ufmt.Sprintf("# %s · season %s\n\n", sanitize.InlineText(persona), id)
	prefix := id + "/" + persona + "/"
	rows := ""
	byPersona.Iterate(prefix, prefixEnd(prefix), func(key string, _ any) bool {
		addr := key[len(prefix):]
		e := getEntry(id + "/" + addr)
		rows += ufmt.Sprintf("| [%s](%s:%s/%s) | %s | %s |\n", short(addr), self, id, addr,
			strings.Join(e.achievements, ", "), messageCell(e))
		return false
	})
	if rows == "" {
		return out + "No signatures yet.\n"
	}
	return out + "| Address | Achievements | Message |\n|---|---|---|\n" + rows
}

func renderEntry(id string, addr address) string {
	e := getEntry(id + "/" + addr.String())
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
		out += sanitize.Blockquote(e.message) + "\n"
	}
	return out
}

func countSigners(id string) int {
	n := 0
	prefix := id + "/"
	entries.Iterate(prefix, prefixEnd(prefix), func(string, any) bool {
		n++
		return false
	})
	return n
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
