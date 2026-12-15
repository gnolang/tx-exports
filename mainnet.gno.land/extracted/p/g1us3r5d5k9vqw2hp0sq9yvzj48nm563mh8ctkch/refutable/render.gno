package refutable

import (
	"encoding/base64"
	"strconv"
	"strings"
)

// FormatFixed formats a fixed-point value (real value = v / scale) with the
// given number of decimals and thousands separators. Truncates.
func FormatFixed(v, scale int64, decimals int) string {
	if scale <= 1 {
		return groupThousands(v)
	}
	neg := v < 0
	if neg {
		v = -v
	}
	whole := v / scale
	frac := v % scale
	s := groupThousands(whole)
	if decimals > 0 {
		// scale frac to `decimals` digits
		div := scale
		f := frac
		for i := 0; i < decimals; i++ {
			f *= 10
		}
		f /= div
		fs := strconv.FormatInt(f, 10)
		for len(fs) < decimals {
			fs = "0" + fs
		}
		s += "." + fs
	}
	if neg {
		s = "-" + s
	}
	return s
}

func groupThousands(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	s := strconv.FormatInt(v, 10)
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			sb.WriteByte(',')
		}
		sb.WriteByte(s[i])
	}
	if neg {
		return "-" + sb.String()
	}
	return sb.String()
}

// Compact formats a fixed-point value briefly: 12.3M, 450k, 0.252.
func Compact(v, scale int64) string {
	if scale < 1 {
		scale = 1
	}
	neg := v < 0
	if neg {
		v = -v
	}
	var s string
	whole := v / scale
	switch {
	case whole >= 1_000_000_000:
		s = FormatFixed(v/1_000_000, scale*1_000, 1) + "B"
	case whole >= 1_000_000:
		s = FormatFixed(v/1_000, scale*1_000, 1) + "M"
	case whole >= 10_000:
		s = FormatFixed(v, scale*1_000, 0) + "k"
	case whole >= 1_000:
		s = FormatFixed(v, scale*1_000, 1) + "k"
	case scale > 1 && whole < 10:
		s = FormatFixed(v, scale, 3)
	default:
		s = FormatFixed(v, scale, 0)
	}
	if neg {
		return "-" + s
	}
	return s
}

// Sparkline renders values as a compact Unicode bar string.
func Sparkline(values []int64) string {
	if len(values) == 0 {
		return ""
	}
	bars := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	lo, hi := values[0], values[0]
	for _, v := range values {
		if v < lo {
			lo = v
		}
		if v > hi {
			hi = v
		}
	}
	var sb strings.Builder
	for _, v := range values {
		i := 0
		if hi > lo {
			i = int(MulDiv(v-lo, 7, hi-lo))
		}
		sb.WriteString(bars[i])
	}
	return sb.String()
}

// Badge renders a verdict as a short status label.
func Badge(v Verdict, stepName string) string {
	if v.Holds {
		return "✅ **HOLDS**"
	}
	if v.Step > 0 {
		return "❌ **BROKEN** at " + stepName + " " + strconv.Itoa(v.Step)
	}
	return "❌ **BROKEN**"
}

// ---- SVG line charts ----

// Line is one polyline of a chart.
type Line struct {
	Label  string
	Values []int64
	Color  string // CSS color
	Dashed bool
}

// Chart is a small line chart rendered as an inline SVG image, which
// gnoweb displays (it allows data:image/svg+xml images).
type Chart struct {
	Title          string
	StepName       string
	Scale          int64
	Lines          []Line
	HasThreshold   bool
	Threshold      int64
	ThresholdLabel string
	MarkStep       int // vertical red marker at this step (0 = none)
	MarkLabel      string
	Width, Height  int // default 640 x 220
}

const (
	padL = 62
	padR = 16
	padT = 26
	padB = 30
)

// Markdown returns the chart as a markdown image.
func (c Chart) Markdown() string {
	return "![" + PlainText(c.Title) + "](data:image/svg+xml;base64," +
		base64.StdEncoding.EncodeToString([]byte(c.SVG())) + ")"
}

// SVG returns the raw SVG document.
func (c Chart) SVG() string {
	w, h := c.Width, c.Height
	if w == 0 {
		w = 640
	}
	if h == 0 {
		h = 220
	}
	steps := 0
	var lo, hi int64
	first := true
	for _, l := range c.Lines {
		if len(l.Values) > steps {
			steps = len(l.Values)
		}
		for _, v := range l.Values {
			if first || v < lo {
				lo = v
			}
			if first || v > hi {
				hi = v
			}
			first = false
		}
	}
	if c.HasThreshold {
		if first || c.Threshold < lo {
			lo = c.Threshold
		}
		if first || c.Threshold > hi {
			hi = c.Threshold
		}
		first = false
	}
	if lo > 0 {
		lo = 0
	}
	if hi <= lo {
		hi = lo + 1
	}
	hi += (hi - lo) / 20 // headroom
	if steps < 2 {
		steps = 2
	}
	pw := int64(w - padL - padR)
	ph := int64(h - padT - padB)
	x := func(i int) int64 { return int64(padL) + MulDiv(int64(i), pw, int64(steps)) }
	y := func(v int64) int64 { return int64(padT) + MulDiv(hi-v, ph, hi-lo) }

	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) +
		`" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `" font-family="sans-serif" font-size="11">`)
	sb.WriteString(`<rect x="0" y="0" width="` + itoa(w) + `" height="` + itoa(h) + `" fill="#ffffff" rx="6"/>`)
	sb.WriteString(text(padL, 16, svgEscape(c.Title), "#111", "bold", "start"))
	// axes + grid
	for i := 0; i <= 4; i++ {
		v := hi - MulDiv(hi-lo, int64(i), 4)
		yy := y(v)
		sb.WriteString(`<line x1="` + i64(int64(padL)) + `" y1="` + i64(yy) + `" x2="` + itoa(w-padR) + `" y2="` + i64(yy) + `" stroke="#e5e7eb"/>`)
		sb.WriteString(text(padL-6, int(yy)+4, Compact(v, c.Scale), "#6b7280", "normal", "end"))
	}
	if lo < 0 {
		sb.WriteString(`<line x1="` + itoa(padL) + `" y1="` + i64(y(0)) + `" x2="` + itoa(w-padR) + `" y2="` + i64(y(0)) + `" stroke="#9ca3af"/>`)
	}
	for _, t := range []int{0, steps / 4, steps / 2, steps * 3 / 4, steps} {
		sb.WriteString(text(int(x(t)), h-10, itoa(t), "#6b7280", "normal", "middle"))
	}
	sb.WriteString(text(padL-6, h-10, c.StepName, "#6b7280", "normal", "end"))
	if c.HasThreshold {
		ty := i64(y(c.Threshold))
		sb.WriteString(`<line x1="` + itoa(padL) + `" y1="` + ty + `" x2="` + itoa(w-padR) + `" y2="` + ty + `" stroke="#dc2626" stroke-dasharray="5 4"/>`)
		sb.WriteString(text(w-padR-2, int(y(c.Threshold))-4, svgEscape(c.ThresholdLabel), "#dc2626", "normal", "end"))
	}
	if c.MarkStep > 0 && c.MarkStep <= steps {
		mx := i64(x(c.MarkStep))
		sb.WriteString(`<line x1="` + mx + `" y1="` + itoa(padT) + `" x2="` + mx + `" y2="` + itoa(h-padB) + `" stroke="#dc2626" stroke-width="2"/>`)
		sb.WriteString(text(int(x(c.MarkStep))+4, padT+12, svgEscape(c.MarkLabel), "#dc2626", "bold", "start"))
	}
	// lines (step 0 is not plotted; Values[i] sits at step i+1)
	legendX := w - padR
	for li := len(c.Lines) - 1; li >= 0; li-- {
		l := c.Lines[li]
		if len(l.Values) == 0 {
			continue
		}
		var pts strings.Builder
		for i, v := range l.Values {
			if i > 0 {
				pts.WriteByte(' ')
			}
			pts.WriteString(i64(x(i+1)) + "," + i64(y(v)))
		}
		dash := ""
		if l.Dashed {
			dash = ` stroke-dasharray="6 4"`
		}
		sb.WriteString(`<polyline points="` + pts.String() + `" fill="none" stroke="` + svgEscape(l.Color) + `" stroke-width="2"` + dash + `/>`)
	}
	for li := len(c.Lines) - 1; li >= 0; li-- {
		l := c.Lines[li]
		label := svgEscape(l.Label)
		sb.WriteString(text(legendX, 16, label, l.Color, "bold", "end"))
		legendX -= 7*len(l.Label) + 18
	}
	sb.WriteString(`</svg>`)
	return sb.String()
}

func text(x, y int, s, fill, weight, anchor string) string {
	return `<text x="` + itoa(x) + `" y="` + itoa(y) + `" fill="` + fill + `" font-weight="` + weight + `" text-anchor="` + anchor + `">` + s + `</text>`
}

func itoa(i int) string     { return strconv.Itoa(i) }
func i64(i int64) string    { return strconv.FormatInt(i, 10) }

func svgEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return s
}

// ---- tables ----

// ParamsTable renders the assumptions table. When compare is true, a column
// shows the author's default next to the value in use, and changed values
// are bold.
func ParamsTable(p Params, compare bool) string {
	var sb strings.Builder
	if compare {
		sb.WriteString("| Parameter | Key | This run | Author default | Declared domain |\n|---|---|---:|---:|---|\n")
	} else {
		sb.WriteString("| Parameter | Key | Default | Declared domain | Meaning |\n|---|---|---:|---|---|\n")
	}
	for i, s := range p.Specs() {
		unit := ""
		if s.Unit != "" {
			unit = " " + s.Unit
		}
		dom := "[" + i64(s.Min) + ", " + i64(s.Max) + "]" + unit
		if s.Step != 1 {
			dom += ", step " + i64(s.Step)
		}
		if compare {
			val := i64(p.At(i)) + unit
			if !p.IsDefault(i) {
				val = "**" + val + "**"
			}
			sb.WriteString("| " + s.Label + " | `" + s.Key + "` | " + val + " | " + i64(s.Default) + unit + " | " + dom + " |\n")
		} else {
			sb.WriteString("| " + s.Label + " | `" + s.Key + "` | " + i64(s.Default) + unit + " | " + dom + " | " + s.Help + " |\n")
		}
	}
	return sb.String()
}

// SeriesTable renders selected series every `every` steps (and the last).
func SeriesTable(r Result, keys []string, every int) string {
	if every < 1 {
		every = 1
	}
	n := r.Steps()
	var sb strings.Builder
	head := r.StepName
	if head != "" {
		head = strings.ToUpper(head[:1]) + head[1:]
	}
	sb.WriteString("| " + head + " |")
	align := "|---:|"
	for _, k := range keys {
		s := r.Get(k)
		if s == nil {
			continue
		}
		h := s.Label
		if s.Unit != "" {
			h += " (" + s.Unit + ")"
		}
		sb.WriteString(" " + h + " |")
		align += "---:|"
	}
	sb.WriteString("\n" + align + "\n")
	for i := 0; i < n; i++ {
		step := i + 1
		if step%every != 0 && step != n {
			continue
		}
		sb.WriteString("| " + itoa(step) + " |")
		for _, k := range keys {
			s := r.Get(k)
			if s == nil {
				continue
			}
			cell := "—"
			if i < len(s.Values) {
				cell = FormatFixed(s.Values[i], s.Scale, s.Decimals)
			}
			sb.WriteString(" " + cell + " |")
		}
		sb.WriteString("\n")
	}
	return sb.String()
}

// ---- counter-example rendering ----

// Alert renders a gnoweb alert block (GitHub syntax: > [!CAUTION]).
func Alert(kind, title, body string) string {
	var sb strings.Builder
	sb.WriteString("> [!" + kind + "] " + title + "\n")
	for _, line := range strings.Split(strings.TrimSpace(body), "\n") {
		sb.WriteString("> " + line + "\n")
	}
	return sb.String() + "\n"
}

// Banner renders the permanent warning shown at the top of a paper: one
// line per broken claim, crediting the first verified counter-example.
// simBase is the link prefix for re-running a parameter set, e.g.
// "/r/you/paper:sim?". Returns "" when no claim is broken.
func Banner(b *Book, m Model, simBase, listLink string) string {
	if b.Size() == 0 {
		return ""
	}
	var body strings.Builder
	broken := 0
	for _, c := range m.Claims() {
		ce, ok := b.FirstFor(c.ID)
		if !ok {
			continue
		}
		broken++
		body.WriteString("**Claim " + c.ID + " (" + c.Title + ") is refuted.** Verified on chain at block " + i64(ce.Height) +
			": " + PlainText(ce.Detail) + " with [`" + ce.Changed + "`](" + simBase + ce.Changed + "). " +
			"Found by `" + ce.Submitter.String() + "`")
		if n := b.CountFor(c.ID); n > 1 {
			body.WriteString(" (+" + itoa(n-1) + " more)")
		}
		body.WriteString(".\n\n")
	}
	title := Plural(broken, "claim") + " in this paper"
	if broken == 1 {
		title += " has a verified counter-example"
	} else {
		title += " have verified counter-examples"
	}
	body.WriteString("These warnings were added by the realm itself after re-running the model. Nobody, including the author, can remove them. [All counter-examples](" + listLink + ")")
	return Alert("CAUTION", title, body.String())
}

// CounterExampleList renders one page (1-based, PageSize entries) of
// counter-examples with author responses, plus pager links built from
// listURL ("...:counterexamples").
func CounterExampleList(b *Book, stepName, simBase, listURL string, page int) string {
	if b.Size() == 0 {
		return "_No counter-examples yet. Every claim still stands._\n"
	}
	pages := (b.Size() + PageSize - 1) / PageSize
	if page < 1 {
		page = 1
	}
	if page > pages {
		page = pages
	}
	var sb strings.Builder
	for _, ce := range b.Page((page-1)*PageSize, PageSize) {
		sb.WriteString("### #" + itoa(ce.Index) + " · claim " + ce.ClaimID + "\n\n")
		sb.WriteString("- **Parameters:** [`" + ce.Changed + "`](" + simBase + ce.Changed + ")\n")
		sb.WriteString("- **Result:** " + PlainText(ce.Detail))
		if ce.FailStep > 0 {
			sb.WriteString(" (" + stepName + " " + itoa(ce.FailStep) + ")")
		}
		sb.WriteString("\n- **Submitted by** `" + ce.Submitter.String() + "` at block " + i64(ce.Height) + "\n")
		sb.WriteString("- **Canonical:** `" + ce.Params + "`\n\n")
		for _, r := range ce.Responses {
			sb.WriteString("> **Author's response** (block " + i64(r.Height) + "): " + r.Text + "\n\n")
		}
	}
	if pages > 1 {
		sb.WriteString("Page " + itoa(page) + " of " + itoa(pages))
		if page > 1 {
			sb.WriteString(" · [← previous](" + listURL + "?page=" + itoa(page-1) + ")")
		}
		if page < pages {
			sb.WriteString(" · [next →](" + listURL + "?page=" + itoa(page+1) + ")")
		}
		sb.WriteString("\n")
	}
	return sb.String()
}
