// Package charts is the manual and playground for
// gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0.
//
// Every chart on these pages is drawn on chain from numbers in the URL, so
// you can try the package without writing a line of code or sending a
// transaction:
//
//	:line?a=3,5,4,8&b=2,2,6,7
//	:bars?labels=tea,coffee,water&v=12,30,55
//	:spark?v=5,3,6,9,8
package charts

import (
	"strconv"
	"strings"

	"gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0"
	"gno.land/p/moul/realmpath/v0"
	"gno.land/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/tharaasu/v2"
)

const (
	self      = "/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/charts/v2"
	pkg       = "gno.land/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0"
	maxPoints = 60
	maxAbs    = 1_000_000_000_000
)

// Render shows the manual, or a chart built from the query string.
func Render(path string) string {
	req := realmpath.Parse(path)
	q := req.Query
	switch req.Path {
	case "line":
		series := []chart.Series{}
		for _, name := range []string{"a", "b", "c"} {
			if q.Get(name) == "" {
				continue
			}
			vs, err := numbers(q.Get(name))
			if err != "" {
				return page("Line chart", err, lineForm(q.Get("a"), q.Get("b")))
			}
			series = append(series, chart.Series{Name: name, Values: vs})
		}
		if len(series) == 0 {
			return page("Line chart", "Give at least one series, like `a=3,5,4,8`.", lineForm("", ""))
		}
		img := chart.Line{Series: series, FromZero: q.Get("zero") == "1"}.Render("line chart")
		return page("Line chart", img+"\n\n"+snippet("chart.Line{Series: []chart.Series{{Name: \"a\", Values: []int64{"+q.Get("a")+"}}}}.Render(\"alt\")"), lineForm(q.Get("a"), q.Get("b")))
	case "bars":
		vs, err := numbers(q.Get("v"))
		if err != "" {
			return page("Bar chart", err, barsForm(q.Get("labels"), q.Get("v")))
		}
		labels := strings.Split(q.Get("labels"), ",")
		if len(labels) > len(vs) {
			labels = labels[:len(vs)]
		}
		for i := range labels {
			labels[i] = clip(labels[i], 30)
		}
		img := chart.Bars{Labels: labels, Values: vs, Highlight: -1}.Render("bar chart")
		return page("Bar chart", img+"\n\n"+snippet("chart.Bars{Labels: []string{...}, Values: []int64{"+q.Get("v")+"}, Highlight: -1}.Render(\"alt\")"), barsForm(q.Get("labels"), q.Get("v")))
	case "tharaasu":
		return tharaasuPage()
	case "spark":
		vs, err := numbers(q.Get("v"))
		if err != "" {
			return page("Sparkline", err, sparkForm(q.Get("v")))
		}
		return page("Sparkline", "Weekly visitors "+chart.Sparkline(vs, 120, 24, "")+" sit inside a sentence.\n\n"+snippet("chart.Sparkline([]int64{"+q.Get("v")+"}, 120, 24, \"\")"), sparkForm(q.Get("v")))
	case "":
		return manual()
	}
	return "# Not found\n\n[Back to the manual](" + self + ")\n"
}

func manual() string {
	var b strings.Builder
	b.WriteString("# chart: integer SVG charts for Render\n\n")
	b.WriteString("[`" + pkg + "`](/p/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/chart/v0) draws line charts, bar charts and sparklines as SVG images that gnoweb shows inline. " +
		"It builds on `gno.land/p/nt/svg/v0`, uses only `int64` (no floats, so output is byte-for-byte deterministic) and escapes every label.\n\n")
	b.WriteString("```go\nimport \"" + pkg + "\"\n\nfunc Render(_ string) string {\n\treturn chart.Line{\n\t\tLabels: []string{\"Mon\", \"Tue\", \"Wed\", \"Thu\"},\n" +
		"\t\tSeries: []chart.Series{{Name: \"visits\", Values: []int64{3, 5, chart.Missing, 8}}},\n\t}.Render(\"visits this week\")\n}\n```\n\n")
	b.WriteString(chart.Line{
		Labels: []string{"Mon", "Tue", "Wed", "Thu"},
		Series: []chart.Series{{Name: "visits", Values: []int64{3, 5, chart.Missing, 8}}},
	}.Render("visits this week") + "\n\n")
	b.WriteString("`chart.Missing` leaves a gap instead of inventing a value. `Format` turns axis numbers into text, for example paise into rupees.\n\n")
	b.WriteString("## Try it\n\nEvery example below is drawn from the URL. Change the numbers.\n\n")
	b.WriteString("- [Two lines](" + self + ":line?a=3,5,4,8,7&b=2,2,6,7,9)\n")
	b.WriteString("- [Bars](" + self + ":bars?labels=tea,coffee,water&v=12,30,55)\n")
	b.WriteString("- [Sparkline](" + self + ":spark?v=5,3,6,9,8,11)\n\n")
	b.WriteString("- [Live from another realm](" + self + ":tharaasu): this realm imports Tharaasu and charts its cases\n\n")
	b.WriteString("## Used by\n\n- [Tharaasu](/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/tharaasu/v2), a court for supermarket pack traps.\n\n")
	b.WriteString("Limits: up to " + strconv.Itoa(maxPoints) + " points per series here; render cost grows with points, so keep pages to a few dozen charts.\n")
	return b.String()
}

func page(title, body, form string) string {
	return "# " + title + "\n\n[chart manual](" + self + ") / " + strings.ToLower(title) + "\n\n" + body + "\n\n## Try other numbers\n\n" + form
}

func lineForm(a, b string) string {
	return "<gno-form path=\"line\">\n" + in("a", "Series a, e.g. 3,5,4,8", a) + in("b", "Series b (optional)", b) + "</gno-form>\n"
}

func barsForm(labels, v string) string {
	return "<gno-form path=\"bars\">\n" + in("labels", "Labels, e.g. tea,coffee,water", labels) + in("v", "Values, e.g. 12,30,55", v) + "</gno-form>\n"
}

func sparkForm(v string) string {
	return "<gno-form path=\"spark\">\n" + in("v", "Values, e.g. 5,3,6,9", v) + "</gno-form>\n"
}

func in(name, placeholder, value string) string {
	out := `<gno-input name="` + name + `" type="text" placeholder="` + placeholder + `"`
	if value != "" {
		out += ` value="` + chart.Escape(value) + `"`
	}
	return out + " />\n"
}

func snippet(code string) string { return "```go\n" + code + "\n```" }

// numbers parses "3,5,,8" into values; an empty item is chart.Missing.
func numbers(s string) ([]int64, string) {
	if strings.TrimSpace(s) == "" {
		return nil, "Give some numbers, separated by commas."
	}
	parts := strings.Split(s, ",")
	if len(parts) > maxPoints {
		return nil, "At most " + strconv.Itoa(maxPoints) + " points."
	}
	out := make([]int64, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			out = append(out, chart.Missing)
			continue
		}
		v, err := strconv.ParseInt(p, 10, 64)
		if err != nil || v > maxAbs || v < -maxAbs {
			return nil, "`" + chart.Escape(clip(p, 20)) + "` is not a whole number between -10^12 and 10^12."
		}
		out = append(out, v)
	}
	return out, ""
}

func clip(s string, n int) string {
	s = strings.TrimSpace(s)
	if len(s) > n {
		return s[:n]
	}
	return s
}

// tharaasuPage reads another realm's public functions and charts them:
// how much more per unit the big pack cost in every trap case on record.
func tharaasuPage() string {
	labels := []string{}
	vals := []int64{}
	n := tharaasu.Count()
	for id := 1; id <= n && len(vals) < 40; id++ {
		kind, bps, ok := tharaasu.GetVerdict(id)
		if !ok || kind == "fair" || bps <= 0 {
			continue
		}
		labels = append(labels, "case "+strconv.Itoa(id)+" ("+kind+")")
		vals = append(vals, bps)
	}
	body := "This page lives in a different realm. It imports `r/.../tharaasu` and calls `Count()` and `GetVerdict(id)` at render time, so it updates the moment a new case is filed.\n\n"
	if len(vals) == 0 {
		return page("Tharaasu traps", body+"No trap cases on record yet.", "")
	}
	img := chart.Bars{Labels: labels, Values: vals, Highlight: -1, Format: func(v int64) string {
		return "+" + strconv.FormatInt(v/100, 10) + "." + strconv.FormatInt((v%100)/10, 10) + "%"
	}}.Render("extra cost per unit of the big pack, per trap case")
	return "# Tharaasu traps\n\n[chart manual](" + self + ") / tharaasu\n\n" + body +
		"**How much more per unit the big pack cost**, " + strconv.Itoa(len(vals)) + " of " + strconv.Itoa(n) + " cases:\n\n" + img +
		"\n\n```go\nimport \"gno.land/r/g10maemtvm2pzr6c78q8zdpk45uxy9kgcmlwy3uh/tharaasu/v2\"\n\nkind, extraBps, ok := tharaasu.GetVerdict(id)\n```\n"
}
