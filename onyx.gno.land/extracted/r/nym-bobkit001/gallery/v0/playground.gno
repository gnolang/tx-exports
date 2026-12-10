package gallery

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/action/v0"
	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v0"
)

// The playground keeps nothing: every value travels in the page's query,
// so trying a component is a free page view, not a transaction.

const (
	maxField = 200
	maxItems = 30
)

type field struct {
	name, label, kind, def string // kind: text, number, select, checkbox
	options                []string
}

type component struct {
	slug, title, icon, intro string
	fields                   []field
	// build returns the preview and the code for the values in v, or
	// problems with the values.
	build func(v vals) (preview, code string, problems []string)
}

type vals struct {
	req       ui.Request
	submitted bool // the form was sent; unticked boxes send nothing
}

func (v vals) s(name, def string) string {
	if !v.req.Has(name) {
		return def
	}
	s := strings.TrimSpace(v.req.Get(name))
	if len(s) > maxField {
		s = s[:maxField]
	}
	return s
}

func (v vals) checked(name string, def bool) bool {
	if !v.submitted {
		return def
	}
	return v.req.Get(name) != ""
}

var kinds = []string{"note", "info", "tip", "success", "warning", "caution"}

func components() []component {
	return []component{
		{slug: "alert", title: "Alert", icon: "info-circle", intro: "A colored box for tips, warnings and results.",
			fields: []field{
				{name: "kind", label: "Kind", kind: "select", def: "tip", options: kinds},
				{name: "title", label: "Title", def: "Claim again in an hour"},
				{name: "body", label: "Body text", def: "The faucet gives 100 BRICK per hour."},
			},
			build: func(v vals) (string, string, []string) {
				k := v.s("kind", "tip")
				t, b := v.s("title", "Claim again in an hour"), v.s("body", "The faucet gives 100 BRICK per hour.")
				return ui.Alert(ui.Kind(k), t, ui.Text(b)),
					"ui.Alert(" + kindConst(k) + ", " + q(t) + ", " + q(b) + ")", nil
			}},
		{slug: "button", title: "Button", icon: "hand", intro: "A link drawn as a button.",
			fields: []field{
				{name: "label", label: "Label", def: "Claim 100 BRICK"},
				{name: "href", label: "Link", def: "/r/nym-bobkit001/bricks/v0"},
				{name: "variant", label: "Variant", kind: "select", def: "filled", options: append([]string{"filled", "outline"}, kinds...)},
			},
			build: func(v vals) (string, string, []string) {
				l, h, va := v.s("label", "Claim 100 BRICK"), v.s("href", "/r/nym-bobkit001/bricks/v0"), v.s("variant", "filled")
				var vs []ui.Variant
				code := "ui.Button(" + q(l) + ", " + q(h)
				switch {
				case va == "outline":
					vs = append(vs, ui.Outline)
					code += ", ui.Outline"
				case va != "filled" && contains(kinds, va):
					vs = append(vs, ui.Variant(va))
					code += ", ui.Variant(" + kindConst(va) + ")"
				}
				b := ui.Button(l, h, vs...)
				if b == "" {
					return "", "", []string{"The link is not a safe URL: use a path like /r/... or an https link."}
				}
				return b, code + ")", nil
			}},
		{slug: "stat", title: "Stat card", icon: "chart-bar", intro: "A big number with a label, a change and a note.",
			fields: []field{
				{name: "label", label: "Label", def: "Holders"},
				{name: "value", label: "Value (keep it short)", def: "1,234"},
				{name: "icon", label: "Icon name (see Icons)", def: "users"},
				{name: "delta", label: "Change, e.g. +12%", def: "+12%"},
				{name: "trend", label: "Trend", kind: "select", def: "up", options: []string{"up", "down", "flat"}},
				{name: "note", label: "Note", def: "this week"},
			},
			build: func(v vals) (string, string, []string) {
				s := ui.Stat{Label: v.s("label", "Holders"), Value: v.s("value", "1,234"), Icon: v.s("icon", "users"), Delta: v.s("delta", "+12%"), Note: v.s("note", "this week")}
				tr := v.s("trend", "up")
				tc := "ui.Flat"
				switch tr {
				case "up":
					s.Trend, tc = ui.Up, "ui.Up"
				case "down":
					s.Trend, tc = ui.Down, "ui.Down"
				}
				code := "ui.Stats(ui.Stat{Label: " + q(s.Label) + ", Value: " + q(s.Value) + ", Icon: " + q(s.Icon) +
					", Delta: " + q(s.Delta) + ", Trend: " + tc + ", Note: " + q(s.Note) + "})"
				return ui.Stats(s), code, nil
			}},
		{slug: "card", title: "Card", icon: "grid-outline", intro: "A titled box for a feature, an item or a link.",
			fields: []field{
				{name: "icon", label: "Icon name", def: "rocket"},
				{name: "title", label: "Title", def: "Fast to build"},
				{name: "body", label: "Body text", def: "A page in a few lines of Gno."},
				{name: "href", label: "Link (optional)", def: ""},
			},
			build: func(v vals) (string, string, []string) {
				c := ui.Card{Icon: v.s("icon", "rocket"), Title: v.s("title", "Fast to build"), Href: v.s("href", "")}
				body := v.s("body", "A page in a few lines of Gno.")
				c.Body = ui.Text(body)
				code := "ui.Cards(1, ui.Card{Icon: " + q(c.Icon) + ", Title: " + q(c.Title) + ", Body: " + q(body)
				if c.Href != "" {
					code += ", Href: " + q(c.Href)
				}
				return ui.Cards(1, c), code + "})", nil
			}},
		{slug: "badges", title: "Badges", icon: "tag", intro: "Small labels, drawn together as one image.",
			fields: []field{
				{name: "items", label: "Badges as label:kind, comma separated", def: "Live:success, Beta:info, Paused:warning"},
			},
			build: func(v vals) (string, string, []string) {
				var specs []ui.BadgeSpec
				var parts []string
				for i, item := range split(v.s("items", "Live:success, Beta:info, Paused:warning"), ",") {
					if i >= maxItems {
						break
					}
					label, kind := item, "note"
					if j := strings.LastIndexByte(item, ':'); j >= 0 {
						label, kind = strings.TrimSpace(item[:j]), strings.TrimSpace(item[j+1:])
					}
					if !contains(kinds, kind) {
						kind = "note"
					}
					specs = append(specs, ui.B(label, ui.Kind(kind)))
					parts = append(parts, "ui.B("+q(label)+", "+kindConst(kind)+")")
				}
				if len(specs) == 0 {
					return "", "", []string{"Add at least one badge."}
				}
				return ui.Badges(specs...), "ui.Badges(" + strings.Join(parts, ", ") + ")", nil
			}},
		{slug: "progress", title: "Progress", icon: "loader", intro: "A bar that fills toward a goal.",
			fields: []field{
				{name: "value", label: "Value", kind: "number", def: "68"},
				{name: "max", label: "Goal", kind: "number", def: "100"},
				{name: "label", label: "Label", def: "Funding goal"},
			},
			build: func(v vals) (string, string, []string) {
				val, e1 := strconv.ParseFloat(v.s("value", "68"), 64)
				mx, e2 := strconv.ParseFloat(v.s("max", "100"), 64)
				if e1 != nil || e2 != nil {
					return "", "", []string{"Value and goal must be numbers."}
				}
				l := v.s("label", "Funding goal")
				return ui.Progress(val, mx, l, 0), "ui.Progress(" + num(val) + ", " + num(mx) + ", " + q(l) + ", 0)", nil
			}},
		{slug: "bar", title: "Bar chart", icon: "chart-bar", intro: "Labeled values as bars.",
			fields: []field{
				{name: "title", label: "Title", def: "Claims per day"},
				{name: "labels", label: "Labels, comma separated", def: "Mon, Tue, Wed, Thu, Fri"},
				{name: "values", label: "Values, comma separated", def: "12, 30, 22, 41, 38"},
				{name: "format", label: "Number format", kind: "select", def: "compact", options: []string{"compact", "integer", "decimal", "percent"}},
				{name: "showvalues", label: "Write values on the bars", kind: "checkbox", def: "true"},
			},
			build: func(v vals) (string, string, []string) {
				labels, values, probs := series(v, "Mon, Tue, Wed, Thu, Fri", "12, 30, 22, 41, 38")
				if len(probs) > 0 {
					return "", "", probs
				}
				t := v.s("title", "Claims per day")
				f, fc := format(v.s("format", "compact"))
				show := v.checked("showvalues", true)
				pts := make([]chart.Point, len(labels))
				var code []string
				for i := range labels {
					pts[i] = chart.Point{Label: labels[i], Value: values[i]}
					code = append(code, "{"+q(labels[i])+", "+num(values[i])+"}")
				}
				opts := "chart.Options{Format: " + fc
				if show {
					opts += ", ShowValues: true"
				}
				return chart.Bar(t, pts, chart.Options{Format: f, ShowValues: show}),
					"chart.Bar(" + q(t) + ", []chart.Point{" + strings.Join(code, ", ") + "}, " + opts + "})", nil
			}},
		{slug: "line", title: "Line chart", icon: "chart-line", intro: "A series over time, optionally filled.",
			fields: []field{
				{name: "title", label: "Title", def: "Holders"},
				{name: "labels", label: "Labels, comma separated", def: "Dec 1, Dec 2, Dec 3, Dec 4, Dec 5, Dec 6"},
				{name: "values", label: "Values, comma separated", def: "40, 52, 61, 70, 74, 90"},
				{name: "area", label: "Fill under the line", kind: "checkbox", def: "true"},
			},
			build: func(v vals) (string, string, []string) {
				labels, values, probs := series(v, "Dec 1, Dec 2, Dec 3, Dec 4, Dec 5, Dec 6", "40, 52, 61, 70, 74, 90")
				if len(probs) > 0 {
					return "", "", probs
				}
				t := v.s("title", "Holders")
				area := v.check("area", true)
				code := "chart.Line(" + q(t) + ", " + strSlice(labels) + ", []chart.Series{{Name: " + q(t) + ", Values: " + numSlice(values) + "}}, chart.Options{"
				if area {
					code += "Area: true"
				}
				return chart.Line(t, labels, []chart.Series{{Name: t, Values: values}}, chart.Options{Area: area}), code + "})", nil
			}},
		{slug: "donut", title: "Donut chart", icon: "chart-pie", intro: "Shares of a whole.",
			fields: []field{
				{name: "title", label: "Title", def: "Supply by holder"},
				{name: "labels", label: "Labels, comma separated", def: "Treasury, alice, bob, Others"},
				{name: "values", label: "Values, comma separated", def: "400, 120, 90, 60"},
			},
			build: func(v vals) (string, string, []string) {
				labels, values, probs := series(v, "Treasury, alice, bob, Others", "400, 120, 90, 60")
				if len(probs) > 0 {
					return "", "", probs
				}
				t := v.s("title", "Supply by holder")
				pts := make([]chart.Point, len(labels))
				var code []string
				for i := range labels {
					pts[i] = chart.Point{Label: labels[i], Value: values[i]}
					code = append(code, "{"+q(labels[i])+", "+num(values[i])+"}")
				}
				return chart.Donut(t, pts, chart.Options{}), "chart.Donut(" + q(t) + ", []chart.Point{" + strings.Join(code, ", ") + "}, chart.Options{})", nil
			}},
		{slug: "table", title: "Table", icon: "table", intro: "Rows and columns, written as text.",
			fields: []field{
				{name: "columns", label: "Column titles, comma separated", def: "Holder, Balance, Status"},
				{name: "rows", label: "Rows separated by ; and cells by ,", def: "alice, 120000, active; bob, 48500, idle"},
			},
			build: func(v vals) (string, string, []string) {
				cols := split(v.s("columns", "Holder, Balance, Status"), ",")
				if len(cols) == 0 || len(cols) > 8 {
					return "", "", []string{"Give between 1 and 8 column titles."}
				}
				var columns []ui.Column
				var colCode []string
				for _, c := range cols {
					columns = append(columns, ui.Column{Title: c})
					colCode = append(colCode, "{Title: "+q(c)+"}")
				}
				var rows [][]string
				var rowCode []string
				for i, r := range split(v.s("rows", "alice, 120000, active; bob, 48500, idle"), ";") {
					if i >= maxItems {
						break
					}
					cells := split(r, ",")
					for j := range cells {
						cells[j] = ui.Text(cells[j])
					}
					rows = append(rows, cells)
					rowCode = append(rowCode, strSlice(split(r, ",")))
				}
				code := "ui.Table{\n\tColumns: []ui.Column{" + strings.Join(colCode, ", ") + "},\n\tRows: [][]string{" + strings.Join(rowCode, ", ") + "},\n}.String()"
				return ui.Table{Columns: columns, Rows: rows, Empty: "No rows."}.String(), code, nil
			}},
		{slug: "empty", title: "Empty state", icon: "inbox", intro: "What to show when there is nothing yet.",
			fields: []field{
				{name: "icon", label: "Icon name", def: "inbox"},
				{name: "title", label: "Title", def: "No transfers yet"},
				{name: "text", label: "Text", def: "Send some BRICK to see it here."},
			},
			build: func(v vals) (string, string, []string) {
				i, t, x := v.s("icon", "inbox"), v.s("title", "No transfers yet"), v.s("text", "Send some BRICK to see it here.")
				return ui.Empty(i, t, x, ""), "ui.Empty(" + q(i) + ", " + q(t) + ", " + q(x) + ", \"\")", nil
			}},
	}
}

func (v vals) check(name string, def bool) bool { return v.checked(name, def) }

func playground(req ui.Request, slug string) string {
	comps := components()
	if slug == "" {
		var cards []ui.Card
		for _, c := range comps {
			cards = append(cards, ui.Card{Icon: c.icon, Title: c.title, Href: req.Path("playground/" + c.slug), Action: "Try it", Body: ui.Text(c.intro)})
		}
		return ui.Page(
			nav(req, "playground"),
			ui.Title("Playground", "Pick a component, change its values, and copy the code. Nothing is stored: the values live in the link, so you can share a design by sharing the URL."),
			ui.Cards(3, cards...),
			footer(),
		)
	}
	for _, c := range comps {
		if c.slug == slug {
			return componentPage(req, c, comps)
		}
	}
	return ui.Page(nav(req, "playground"), ui.Empty("search", "No such component", "The playground has no component called "+slug+".", ui.Button("All components", req.Path("playground"))))
}

func componentPage(req ui.Request, c component, comps []component) string {
	v := vals{req: req}
	for _, f := range c.fields {
		if f.kind != "checkbox" && req.Has(f.name) {
			v.submitted = true
		}
	}
	var fields []action.Field
	for _, f := range c.fields {
		switch f.kind {
		case "select":
			fields = append(fields, action.Select{Name: f.name, Options: f.options, Selected: v.s(f.name, f.def), Description: f.label})
		case "checkbox":
			fields = append(fields, action.Checkbox{Name: f.name, Label: f.label, Checked: v.checked(f.name, f.def == "true")})
		case "number":
			fields = append(fields, action.Input{Name: f.name, Label: f.label, Type: "number", Value: v.s(f.name, f.def)})
		default:
			fields = append(fields, action.Input{Name: f.name, Label: f.label, Value: v.s(f.name, f.def)})
		}
	}
	form := action.Form{Path: "playground/" + c.slug, Fields: fields}.String()

	preview, code, problems := c.build(v)
	var result string
	if len(problems) > 0 {
		result = ui.Alert(ui.Warning, "Check the values", ui.List(problems...))
	} else {
		result = ui.Section("Preview", preview) + ui.Section("Code", ui.CodeBlock("go", code))
	}

	var others []ui.Tab
	for _, o := range comps {
		others = append(others, ui.Tab{Label: o.title, Href: req.Path("playground/" + o.slug)})
	}
	return ui.Page(
		nav(req, "playground"),
		ui.Tabs(req.Path("playground/"+c.slug), others...),
		ui.Title(c.title, c.intro),
		form,
		result,
		ui.Markdown(ui.Link("Reset to the defaults", req.Path("playground/"+c.slug))),
		footer(),
	)
}

// series reads the labels and values fields of a chart.
func series(v vals, defLabels, defValues string) ([]string, []float64, []string) {
	labels := split(v.s("labels", defLabels), ",")
	raw := split(v.s("values", defValues), ",")
	var probs []string
	if len(labels) == 0 {
		probs = append(probs, "Add at least one label.")
	}
	if len(labels) > maxItems {
		probs = append(probs, "Use at most 30 labels.")
	}
	if len(raw) != len(labels) {
		probs = append(probs, "Give one value per label: "+strconv.Itoa(len(labels))+" labels, "+strconv.Itoa(len(raw))+" values.")
	}
	values := make([]float64, len(raw))
	for i, r := range raw {
		f, err := strconv.ParseFloat(r, 64)
		if err != nil {
			probs = append(probs, ui.Text(r)+" is not a number.")
			continue
		}
		values[i] = f
	}
	return labels, values, probs
}

func format(s string) (chart.Format, string) {
	switch s {
	case "integer":
		return chart.Integer, "chart.Integer"
	case "decimal":
		return chart.Decimal, "chart.Decimal"
	case "percent":
		return chart.Percent, "chart.Percent"
	}
	return chart.Compact, "chart.Compact"
}

func split(s, sep string) []string {
	var out []string
	for _, p := range strings.Split(s, sep) {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return out
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func kindConst(k string) string {
	if !contains(kinds, k) {
		k = "note"
	}
	return "ui." + strings.ToUpper(k[:1]) + k[1:]
}

func q(s string) string { return strconv.Quote(s) }

func num(f float64) string { return strconv.FormatFloat(f, 'f', -1, 64) }

func strSlice(ss []string) string {
	var parts []string
	for _, s := range ss {
		parts = append(parts, q(s))
	}
	return "[]string{" + strings.Join(parts, ", ") + "}"
}

func numSlice(fs []float64) string {
	var parts []string
	for _, f := range fs {
		parts = append(parts, num(f))
	}
	return "[]float64{" + strings.Join(parts, ", ") + "}"
}
