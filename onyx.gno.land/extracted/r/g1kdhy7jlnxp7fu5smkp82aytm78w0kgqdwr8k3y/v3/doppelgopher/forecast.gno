package doppelgopher

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	// mainnetRef is the release mainnet runs, so forecasts mark the breaks that also fail there.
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
	return pathChars(p[len(breakPathPrefix):])
}

func pathChars(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '_' || c == '-' || c == '/'
		if !ok {
			return false
		}
	}
	return true
}

func validNamespace(ns string) bool {
	return ns != "" && len(ns) <= 64 && !strings.Contains(ns, "/") && pathChars(ns)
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
	out := f.Ref + " breaks " + strconv.Itoa(f.Broken) + " of " + strconv.Itoa(f.Total) + " mainnet realms"
	if split := f.split(); split != "" {
		out += ": " + split
	}
	return out
}

// split says how many listed breaks refuse to deploy and how many fail a test. It is empty when rows are missing, since the split would then be a guess.
func (f *Forecast) split() string {
	if f.Broken == 0 || f.Broken != len(f.Breaks) {
		return ""
	}
	refused := 0
	for _, b := range f.Breaks {
		if b.Kind == KindRefused {
			refused++
		}
	}
	var parts []string
	if refused == 1 {
		parts = append(parts, "1 refuses to deploy")
	} else if refused > 1 {
		parts = append(parts, strconv.Itoa(refused)+" refuse to deploy")
	}
	failed := len(f.Breaks) - refused
	if failed == 1 {
		parts = append(parts, "1 fails a test")
	} else if failed > 1 {
		parts = append(parts, strconv.Itoa(failed)+" fail a test")
	}
	return strings.Join(parts, ", ")
}

type root struct {
	path   string
	reason string
	count  int
}

// roots groups the breaks by the package that causes them, most realms first.
// A reason "dep <pkg>: why" names <pkg> as the cause. Any other break is its own cause.
func (f *Forecast) roots() []root {
	var out []root
	at := map[string]int{}
	for i := range f.Breaks {
		path, reason := f.Breaks[i].Path, f.Breaks[i].Reason
		if strings.HasPrefix(reason, "dep ") {
			if pkg, why, ok := strings.Cut(reason[len("dep "):], ":"); ok && strings.HasPrefix(pkg, "gno.land/") && len(pkg) <= maxBreakPath && pathChars(pkg) {
				path, reason = pkg, strings.TrimSpace(why)
			}
		}
		if n, seen := at[path]; seen {
			out[n].count++
		} else {
			at[path] = len(out)
			out = append(out, root{path: path, reason: reason, count: 1})
		}
	}
	sort.Sort(byCount(out))
	return out
}

type byCount []root

func (s byCount) Len() int      { return len(s) }
func (s byCount) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byCount) Less(i, j int) bool {
	if s[i].count != s[j].count {
		return s[i].count > s[j].count
	}
	return s[i].path < s[j].path
}

func (r root) namespace() string {
	parts := strings.Split(r.path, "/")
	if len(parts) < 3 || !validNamespace(parts[2]) {
		return ""
	}
	return parts[2]
}

func ownerURL(ref, ns string) string {
	return baseURL + ":forecast/" + ref + "/owner/" + ns
}

func (f *Forecast) breaksPath(path string) bool {
	for _, b := range f.Breaks {
		if b.Path == path {
			return true
		}
	}
	return false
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
	out += strconv.Itoa(fc.Broken) + " break"
	if split := fc.split(); split != "" {
		out += " (" + split + ")"
	}
	out += "."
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

// escapeMarkdown makes s plain text: every character that is active in markdown gets a backslash, and line breaks become spaces.
// A first character that would open a list, rule or heading is escaped too. gnoweb links @names, $math and bare g1 addresses,
// so those are escaped as well: an address keeps no plain space before it, since only a real space lets gnoweb link it.
func escapeMarkdown(s string) string {
	s = strings.TrimSpace(strings.NewReplacer("\n", " ", "\r", " ", "\t", " ").Replace(s))
	var b strings.Builder
	digits := true
	if strings.HasPrefix(s, "g1") {
		b.WriteString("&#32;")
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == ' ' && strings.HasPrefix(s[i:], " g1"):
			b.WriteString("&#32;")
		case strings.IndexByte("\\[]()|*_`<>#&~!@$", c) >= 0,
			i == 0 && (c == '-' || c == '+' || c == '='),
			digits && i > 0 && c == '.':
			b.WriteByte('\\')
			b.WriteByte(c)
		default:
			b.WriteByte(c)
		}
		digits = digits && c >= '0' && c <= '9'
	}
	return b.String()
}

func forecastRow(fc *Forecast, b *Break) string {
	link := "[" + inlineCode(b.Path) + "](" + strings.TrimPrefix(b.Path, "gno.land") + ")"
	line := "- " + link + " **" + b.Kind + "**"
	if base := forecastOf(mainnetRef); base != nil && fc.Ref != mainnetRef {
		if base.breaksPath(b.Path) {
			line += ", also fails on " + mainnetRef
		} else {
			line += ", new"
		}
	}
	if reason := escapeMarkdown(b.Reason); reason != "" {
		line += "\\\n  " + reason
	}
	return line
}

const forecastExplainer = "A realm breaks on a ref when its deploy is refused or one of its tests fails in our sandbox there. " +
	"A break on " + mainnetRef + " means the realm fails our sandbox check on the release mainnet runs. A break only on a later ref is new."

// defaultForecast is the forecast the page opens on: the headline one, else the newest ref.
func defaultForecast() *Forecast {
	if fc := headlineForecast(); fc != nil {
		return fc
	}
	refs := forecastRefs()
	if len(refs) == 0 {
		return nil
	}
	return forecastOf(refs[len(refs)-1])
}

// refSwitch lists every ref with a forecast, the default first, then master, then the rest newest first. The shown one is plain text.
func refSwitch(shown, first string) string {
	refs := forecastRefs()
	order := []string{first}
	if first != "master" && forecastOf("master") != nil {
		order = append(order, "master")
	}
	for i := len(refs) - 1; i >= 0; i-- {
		if refs[i] != first && refs[i] != "master" {
			order = append(order, refs[i])
		}
	}
	parts := make([]string, 0, len(order))
	for _, ref := range order {
		if ref == shown {
			parts = append(parts, "**"+ref+"**")
		} else {
			parts = append(parts, "["+ref+"]("+baseURL+":forecast/"+ref+")")
		}
	}
	return "Ref: " + strings.Join(parts, " | ")
}

const maxRootRows = 100

func forecastMissing(what string) string {
	return missing(what + " Back to the [Forecast](" + baseURL + ":forecast).")
}

func renderForecastRoute(arg string) string {
	if page, ok := pageNumber(arg); ok {
		return renderForecast("", page)
	}
	ref, rest, _ := strings.Cut(arg, "/")
	if !validForecastRef(ref) {
		return forecastMissing("No forecast has that ref.")
	}
	if strings.HasPrefix(rest, "owner/") {
		return renderForecastOwner(ref, rest[len("owner/"):])
	}
	page, ok := pageNumber(rest)
	if !ok {
		return forecastMissing("That is not a page number.")
	}
	return renderForecast(ref, page)
}

func forecastTop(fc *Forecast, first *Forecast) string {
	return "**" + fc.headline() + ".**\n\n" + forecastExplainer + "\n\n" + refSwitch(fc.Ref, first.Ref) + "\n\n" +
		"## " + fc.Ref + "\n\n" + releaseLink(fc.Ref) + ": " + forecastFacts(fc) + "\n\n"
}

func forecastRoots(fc *Forecast) string {
	roots := fc.roots()
	if len(roots) == 0 {
		return ""
	}
	example := ""
	for _, r := range roots {
		if ns := r.namespace(); ns != "" {
			example = " For example, [" + ns + "](" + ownerURL(fc.Ref, ns) + ")."
			break
		}
	}
	var b strings.Builder
	b.WriteString("Find your realm: open " + inlineCode(":forecast/"+fc.Ref+"/owner/<namespace>") + " with your user name or address as the namespace." + example + "\n\n")
	b.WriteString("## Root causes\n\n" + plural(len(roots), "package") + " cause these breaks. A root links to every break under its owner.\n\n")
	b.WriteString("| Root package | Reason | Realms broken |\n| --- | --- | ---: |\n")
	for i, r := range roots {
		if i == maxRootRows {
			b.WriteString("\nAnd " + plural(len(roots)-maxRootRows, "more root") + ".\n")
			break
		}
		cell := inlineCode(r.path)
		if ns := r.namespace(); ns != "" {
			cell = "[" + cell + "](" + ownerURL(fc.Ref, ns) + ")"
		}
		b.WriteString("| " + cell + " | " + escapeMarkdown(r.reason) + " | " + strconv.Itoa(r.count) + " |\n")
	}
	return b.String() + "\n"
}

func renderForecastOwner(ref, ns string) string {
	if official == "" {
		return noOfficial("forecast")
	}
	first := defaultForecast()
	if first == nil {
		return forecastMissing("No forecast has been submitted yet.")
	}
	fc := forecastOf(ref)
	if fc == nil {
		return forecastMissing("No forecast exists for that ref.")
	}
	if !validNamespace(ns) {
		return forecastMissing("That is not a namespace. Use a user name or an address.")
	}
	prefix := breakPathPrefix + ns + "/"
	var b strings.Builder
	b.WriteString(nav("forecast") + "\n\n# Forecast\n\n" + forecastTop(fc, first) + "## Breaks under " + inlineCode(prefix) + "\n\n")
	rows := 0
	for i := range fc.Breaks {
		if strings.HasPrefix(fc.Breaks[i].Path, prefix) {
			b.WriteString(forecastRow(fc, &fc.Breaks[i]) + "\n")
			rows++
		}
	}
	if rows == 0 {
		b.WriteString("None of the listed breaks are under that namespace.\n")
	}
	return b.String() + "\n[All breaks on " + fc.Ref + "](" + baseURL + ":forecast/" + fc.Ref + ")\n"
}

func renderForecast(ref string, page int) string {
	if official == "" {
		return noOfficial("forecast")
	}
	head := nav("forecast") + "\n\n# Forecast\n\n"
	first := defaultForecast()
	if first == nil {
		if page > 1 || ref != "" {
			return forecastMissing("No forecast has been submitted yet.")
		}
		return head + "No forecast has been submitted yet.\n\n" + forecastExplainer + "\n"
	}
	fc := first
	if ref != "" {
		if fc = forecastOf(ref); fc == nil {
			return forecastMissing("No forecast exists for that ref.")
		}
	}
	pages := pageCount(len(fc.Breaks), forecastPerPage)
	if page > pages {
		return forecastMissing("The forecast for that ref has " + plural(pages, "page") + ".")
	}
	var b strings.Builder
	b.WriteString(head + forecastTop(fc, first))
	if page == 1 {
		b.WriteString(forecastRoots(fc))
	}
	b.WriteString("## All breaks")
	if pages > 1 {
		b.WriteString(" (page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ")")
	}
	b.WriteString("\n\n")
	end := minInt(page*forecastPerPage, len(fc.Breaks))
	for i := (page - 1) * forecastPerPage; i < end; i++ {
		b.WriteString(forecastRow(fc, &fc.Breaks[i]) + "\n")
	}
	b.WriteString("\n" + pager("forecast/"+fc.Ref, page, pages, "Previous", "Next"))
	return b.String()
}
