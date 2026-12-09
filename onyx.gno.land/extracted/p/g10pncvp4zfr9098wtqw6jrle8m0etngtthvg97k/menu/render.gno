package menu

import (
	"strconv"
	"strings"
)

// Render returns the menu as a markdown table for gnoweb.
func (m *Menu) Render() string {
	var b strings.Builder
	b.WriteString("| Dish | Most it can take | Realms it calls | Note |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	for _, d := range m.Dishes {
		spends := make([]string, 0, len(d.MaxSpend))
		for _, l := range d.MaxSpend {
			spends = append(spends, strconv.FormatInt(l.Max, 10)+" "+cell(l.Asset))
		}
		calls := make([]string, 0, len(d.Calls))
		for _, c := range d.Calls {
			calls = append(calls, cell(c))
		}
		b.WriteString("| `" + d.Func + "` | " + orNothing(strings.Join(spends, "<br>")) +
			" | " + orNothing(strings.Join(calls, "<br>")) + " | " + orNothing(cell(d.Note)) + " |\n")
	}
	if len(m.Dishes) == 0 {
		b.WriteString("| — | — | — | This menu declares no dishes. |\n")
	}
	return b.String()
}

// cell escapes the characters that would break a markdown table cell.
func cell(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	return strings.ReplaceAll(s, "`", "'")
}

func orNothing(s string) string {
	if s == "" {
		return "nothing"
	}
	return s
}
