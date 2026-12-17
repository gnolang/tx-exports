package doppelgopher

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	// mainnetRef is the release mainnet runs. A break there is already live, so forecasts mark it apart.
	mainnetRef = "v1.8.1"

	KindRefused = "refused"
	KindFail    = "fail"

	maxForecastTotal = 5000
	maxBreakLines    = 300
	maxBreakPath     = 200
	maxBreakReason   = 200
	maxBreakKind     = len(KindRefused)
	// maxBreakBytes is 300 lines at every per-line limit, each with its two tabs, and the newlines between them.
	maxBreakBytes   = maxBreakLines*(maxBreakPath+1+maxBreakKind+1+maxBreakReason) + maxBreakLines - 1
	breakPathPrefix = "gno.land/r/"
	forecastPerPage = 25
)

// Break is one realm that does not deploy or does not pass its tests on a ref.
type Break struct {
	Path   string
	Kind   string
	Reason string
}

// Forecast is the newest check of a set of realms on one ref.
type Forecast struct {
	Ref    string
	Commit string
	Total  int
	Broken int // the true number of breaking realms, which can exceed the rows kept in Breaks
	Height int64
	Time   int64
	Breaks []Break
}

var forecasts = avl.NewTree() // ref -> *Forecast

// SubmitForecast stores the forecast for a ref, replacing the earlier one, and returns the number of break rows.
// Only the official runner may call it. broken is the true number of breaking realms and may exceed the rows listed.
// breaks holds lines "path<TAB>kind<TAB>reason" and one bad line refuses all of it.
func SubmitForecast(cur realm, ref, gnoCommit string, total int, broken int, breaks string) int {
	if official == "" || cur.Previous().Address() != official {
		panic("only the official runner may submit a forecast")
	}
	if !validForecastRef(ref) {
		panic("ref must be master or a release tag such as v1.9.0")
	}
	if !validCommit(gnoCommit) {
		panic("gnoCommit must be 40 lowercase hex characters")
	}
	if total < 1 || total > maxForecastTotal {
		panic("total must be between 1 and 5000")
	}
	parsed := parseBreaks(breaks)
	if broken < len(parsed) || broken > total {
		panic("broken must be at least the number of lines and at most total")
	}
	forecasts.Set(ref, &Forecast{
		Ref:    ref,
		Commit: gnoCommit,
		Total:  total,
		Broken: broken,
		Height: runtime.ChainHeight(),
		Time:   time.Now().Unix(),
		Breaks: parsed,
	})
	return len(parsed)
}

func validForecastRef(ref string) bool {
	if ref == "master" {
		return true
	}
	if len(ref) > maxRef || ref == "" || ref[0] != 'v' {
		return false
	}
	parts := strings.Split(ref[1:], ".")
	if len(parts) != 3 {
		return false
	}
	for _, p := range parts {
		if !isDigits(p) || len(p) > 4 || len(p) > 1 && p[0] == '0' {
			return false
		}
	}
	return true
}

func parseBreaks(s string) []Break {
	if s == "" {
		return nil
	}
	if len(s) > maxBreakBytes {
		panic("breaks text is too long")
	}
	lines := strings.Split(s, "\n")
	if len(lines) > maxBreakLines {
		panic("too many break lines")
	}
	out := make([]Break, 0, len(lines))
	seen := map[string]bool{}
	for _, line := range lines {
		f := strings.Split(line, "\t")
		if len(f) != 3 {
			panic("a break line must be path, kind and reason, separated by tabs")
		}
		if !validBreakPath(f[0]) {
			panic("a break path must start with gno.land/r/ and hold at most 200 letters, digits and . _ - /")
		}
		if seen[f[0]] {
			panic("a break path is repeated")
		}
		seen[f[0]] = true
		if f[1] != KindRefused && f[1] != KindFail {
			panic("a break kind must be refused or fail")
		}
		if !validText(f[2], maxBreakReason, false) {
			panic("a break reason must be one printable line of at most 200 bytes")
		}
		out = append(out, Break{Path: f[0], Kind: f[1], Reason: f[2]})
	}
	return out
}

func validBreakPath(p string) bool {
	if !strings.HasPrefix(p, breakPathPrefix) || len(p) == len(breakPathPrefix) || len(p) > maxBreakPath {
		return false
	}
	for i := len(breakPathPrefix); i < len(p); i++ {
		c := p[i]
		ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '_' || c == '-' || c == '/'
		if !ok {
			return false
		}
	}
	return true
}

func forecastOf(ref string) *Forecast {
	if v := forecasts.Get(ref); v != nil {
		return v.(*Forecast)
	}
	return nil
}

// forecastRefs lists the refs with a forecast, oldest first and master last, in the order of the other views.
func forecastRefs() []string {
	var out []string
	forecasts.Iterate("", "", func(ref string, _ any) bool {
		at := len(out)
		out = append(out, ref)
		for at > 0 && refBefore(ref, out[at-1]) {
			out[at], out[at-1] = out[at-1], out[at]
			at--
		}
		return false
	})
	return out
}

// headlineForecast is the forecast the home page leads with: the newest tagged release above mainnet's,
// else mainnet's own, else nil.
func headlineForecast() *Forecast {
	refs := forecastRefs()
	for i := len(refs) - 1; i >= 0; i-- {
		if _, tagged := refRank(refs[i]); tagged && refs[i] != mainnetRef && refBefore(mainnetRef, refs[i]) {
			return forecastOf(refs[i])
		}
	}
	return forecastOf(mainnetRef)
}

func (f *Forecast) headline() string {
	return f.Ref + " breaks " + strconv.Itoa(f.Broken) + " of " + strconv.Itoa(f.Total) + " mainnet realms"
}

func (f *Forecast) breaksPath(path string) bool {
	for _, b := range f.Breaks {
		if b.Path == path {
			return true
		}
	}
	return false
}

type forecastItem struct {
	fc *Forecast
	b  *Break
}

// forecastItems flattens the forecasts into rows, newest ref first. A ref with no break gets one row without a break.
func forecastItems(refs []string) []forecastItem {
	var items []forecastItem
	for i := len(refs) - 1; i >= 0; i-- {
		fc := forecastOf(refs[i])
		if len(fc.Breaks) == 0 {
			items = append(items, forecastItem{fc: fc})
		}
		for j := range fc.Breaks {
			items = append(items, forecastItem{fc: fc, b: &fc.Breaks[j]})
		}
	}
	return items
}

// inlineCode wraps s in a code span whose fence is longer than any backtick run inside it.
func inlineCode(s string) string {
	longest, run := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == '`' {
			run++
			if run > longest {
				longest = run
			}
		} else {
			run = 0
		}
	}
	fence := strings.Repeat("`", longest+1)
	return fence + " " + s + " " + fence
}

func forecastFacts(fc *Forecast) string {
	out := "Checked " + plural(fc.Total, "realm") + " at block " + strconv.FormatInt(fc.Height, 10) + ", " + when(fc.Time) +
		", on commit " + commitLink(fc.Commit) + ". "
	if fc.Broken == 0 {
		return out + "None of them break."
	}
	out += strconv.Itoa(fc.Broken) + " break."
	listed := "of them"
	if fc.Broken > len(fc.Breaks) {
		out += " This page lists the first " + strconv.Itoa(len(fc.Breaks)) + "."
		listed = "of the " + strconv.Itoa(len(fc.Breaks)) + " listed"
	}
	if base := forecastOf(mainnetRef); base != nil && fc.Ref != mainnetRef {
		fresh := 0
		for _, b := range fc.Breaks {
			if !base.breaksPath(b.Path) {
				fresh++
			}
		}
		out += " " + strconv.Itoa(fresh) + " " + listed + " are new since " + mainnetRef + "."
	}
	return out
}

func forecastRow(it forecastItem) string {
	b := it.b
	link := "[" + inlineCode(b.Path) + "](" + strings.TrimPrefix(b.Path, "gno.land") + ")"
	line := "- " + link + " **" + b.Kind + "**"
	if base := forecastOf(mainnetRef); base != nil && it.fc.Ref != mainnetRef {
		if base.breaksPath(b.Path) {
			line += ", already breaks on " + mainnetRef
		} else {
			line += ", new"
		}
	}
	if b.Reason != "" {
		line += "\\\n  " + inlineCode(b.Reason)
	}
	return line
}

const forecastExplainer = "A realm breaks on a ref when its deploy is refused or one of its tests fails there. " +
	mainnetRef + " is the release mainnet runs, so a break there is live today and a break only on a later ref is new."

func renderForecast(page int) string {
	if official == "" {
		return noOfficial("forecast")
	}
	refs := forecastRefs()
	head := nav("forecast") + "\n\n# Forecast\n\n"
	if len(refs) == 0 {
		if page > 1 {
			return notFound()
		}
		return head + "No forecast has been submitted yet.\n\n" + forecastExplainer + "\n"
	}
	items := forecastItems(refs)
	pages := pageCount(len(items), forecastPerPage)
	if page > pages {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(head)
	if page == 1 {
		if hf := headlineForecast(); hf != nil {
			b.WriteString("**" + hf.headline() + ".**\n\n")
		}
		b.WriteString(forecastExplainer + "\n\n")
	}
	end := page * forecastPerPage
	if end > len(items) {
		end = len(items)
	}
	prev := ""
	for n, it := range items[(page-1)*forecastPerPage : end] {
		if it.fc.Ref != prev {
			if prev != "" {
				b.WriteString("\n")
			}
			title := "## " + it.fc.Ref
			if n == 0 && page > 1 && items[(page-1)*forecastPerPage-1].fc.Ref == it.fc.Ref {
				b.WriteString(title + " (continued)\n\n")
			} else {
				b.WriteString(title + "\n\n" + releaseLink(it.fc.Ref) + ": " + forecastFacts(it.fc) + "\n\n")
			}
			prev = it.fc.Ref
		}
		if it.b != nil {
			b.WriteString(forecastRow(it) + "\n")
		}
	}
	b.WriteString("\n" + pager("forecast", page, pages, "Previous", "Next"))
	return b.String()
}
