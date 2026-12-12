package belfry

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Render draws Belfry's public directory: the most-watched pages, the newest
// watches, and one address's watches at "u/<address>".
func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		return renderOwner(strings.TrimPrefix(path, "u/"))
	}
	var b strings.Builder
	b.WriteString("# Belfry\n\n")
	b.WriteString("When a transaction changes any Gno.land realm page, Belfry sends you the lines that changed — and the realm doesn't have to do a thing.\n\n")
	b.WriteString(ufmt.Sprintf("**%d** active %s on **%d** %s.\n\n", watches.Size(), plural(watches.Size(), "watch", "watches"), byPath.Size(), plural(byPath.Size(), "page", "pages")))

	b.WriteString("## Most-watched pages\n\n")
	if byPath.Size() == 0 {
		b.WriteString("_Nothing is watched yet._\n\n")
	} else {
		var rows byCount
		byPath.Iterate("", "", func(k string, v any) bool {
			rows = append(rows, pageCount{k, v.(int)})
			return false
		})
		sort.Stable(rows)
		if len(rows) > 10 {
			rows = rows[:10]
		}
		b.WriteString("| Page | Watchers |\n|---|---|\n")
		for _, r := range rows {
			b.WriteString("| " + pageLink(r.path) + " | " + strconv.Itoa(r.n) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Newest watches\n\n")
	if watches.Size() == 0 {
		b.WriteString("_None yet._\n")
		return b.String()
	}
	n := 0
	watches.ReverseIterate("", "", func(_ string, v any) bool {
		w := v.(*Sub)
		b.WriteString("- " + pageLink(w.Path) + sectionNote(w.Section) + " · by [" + short(w.Owner.String()) + "](" + ownerLink(w.Owner.String()) + ") at block " + strconv.FormatInt(w.Height, 10) + "\n")
		n++
		return n >= 10
	})
	return b.String()
}

type pageCount struct {
	path string
	n    int
}

// byCount orders pages by watcher count, most first; ties keep path order.
type byCount []pageCount

func (c byCount) Len() int           { return len(c) }
func (c byCount) Less(i, j int) bool { return c[i].n > c[j].n }
func (c byCount) Swap(i, j int)      { c[i], c[j] = c[j], c[i] }

func renderOwner(addr string) string {
	var b strings.Builder
	b.WriteString("# Watches by " + code(addr) + "\n\n")
	mine := ownerTree(address(addr), false)
	if mine.Size() == 0 {
		b.WriteString("_This address watches nothing._\n")
		return b.String()
	}
	if LinkedHash(address(addr)) != "" {
		b.WriteString("Telegram link code committed on chain.\n\n")
	} else {
		b.WriteString("No Telegram link code committed yet.\n\n")
	}
	b.WriteString("| # | Page | Section | Since block |\n|---|---|---|---|\n")
	mine.Iterate("", "", func(_ string, v any) bool {
		w := v.(*Sub)
		sec := "whole page"
		if w.Section != "" {
			sec = code(w.Section)
		}
		b.WriteString("| " + strconv.Itoa(int(w.ID)) + " | " + pageLink(w.Path) + " | " + sec + " | " + strconv.FormatInt(w.Height, 10) + " |\n")
		return false
	})
	return b.String()
}

// pageLink links a render path to its gnoweb page, showing the path as code.
func pageLink(path string) string {
	return "[" + code(strings.TrimPrefix(path, "gno.land")) + "](" + strings.TrimPrefix(path, "gno.land") + ")"
}

func ownerLink(addr string) string {
	return "/r/g1hfk4wkyjvczxhccccvtyvrhtddhqx2p5esvw0a/belfry/v1:u/" + addr
}

func sectionNote(section string) string {
	if section == "" {
		return ""
	}
	return " § " + code(section)
}

// code renders untrusted text inside a code span, so it cannot form links,
// images or HTML.
func code(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "|", "¦")
	return "`" + s + "`"
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:8] + "…" + addr[len(addr)-4:]
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
