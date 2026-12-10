package gallery

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/action/v0"
	"gno.land/p/nym-bobkit001/ui/v0"
)

const iconsPerPage = 60

func iconsPage(req ui.Request) string {
	q := strings.ToLower(strings.TrimSpace(req.Get("q")))
	if len(q) > 40 {
		q = q[:40]
	}
	var matches []string
	for _, n := range iconNames {
		if q == "" || strings.Contains(n, q) {
			matches = append(matches, n)
		}
	}
	pages := (len(matches) + iconsPerPage - 1) / iconsPerPage
	if pages < 1 {
		pages = 1
	}
	page := req.Int("page", 1, 1, pages)
	start := (page - 1) * iconsPerPage
	end := start + iconsPerPage
	if end > len(matches) {
		end = len(matches)
	}

	form := action.Form{Path: "icons", Fields: []action.Field{
		action.Input{Name: "q", Label: "Search icons, e.g. arrow", Value: q},
	}}.String()

	var body string
	if len(matches) == 0 {
		body = ui.Empty("search", "No icon matches \""+q+"\"", "Try a shorter word, like arrow or user.", ui.Button("Show all icons", req.Path("icons")))
	} else {
		var rows [][]string
		for _, n := range matches[start:end] {
			rows = append(rows, []string{ui.Icon(n), ui.Code(n)})
		}
		body = ui.Table{Columns: []ui.Column{{Title: "Icon", Align: ui.Center}, {Title: "Name"}}, Rows: rows}.String() +
			ui.Pager(page, pages, func(p int) string { return req.Path("icons", "q", q, "page", strconv.Itoa(p)) })
	}
	return ui.Page(
		nav(req, "icons"),
		ui.Title("Icons", ui.Plural(int64(len(iconNames)), "icon", "icons")+" that gnoweb draws. Use them in cards, stats, tabs and empty states, or inline with ui.Icon(\"name\"). Bob drops names it does not know."),
		form,
		ui.Paragraph(ui.Plural(int64(len(matches)), "match", "matches")+"."),
		body,
		footer(),
	)
}
