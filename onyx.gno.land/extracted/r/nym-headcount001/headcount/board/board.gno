package board

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-headcount001/dots"
	"gno.land/r/nym-headcount001/headcount"
)

// self is this realm's own path, kept so pages can link to each other.
// It is a string taken once at deploy time, not a stored realm value.
var self string

func init(cur realm) {
	self = cur.PkgPath()
}

const (
	pageSize   = 50
	chartDays  = 30
	maxListed  = 500 // realms shown on the front page
	domain     = "gno.land"
	maxPathLen = 256
	secPerDay  = 86400
)

// Render draws every page.
//
//	""                     the front page: all counted realms
//	"r/alice/dice"         one realm ("gno.land/r/alice/dice" works too)
//	"r/alice/dice?people"  the realm's users, 50 per page (&page=2)
//	"r/alice/dice?users=50&calls=500&active=20"  progress against targets
//	"how"                  how to add Headcount to a realm
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	route = strings.Trim(route, "/")
	switch route {
	case "":
		return renderFront()
	case "how":
		return renderHow()
	}

	realmPath, ok := cleanRealmPath(route)
	if !ok {
		return "# Not a realm path\n\nA realm path looks like `r/alice/dice`.\n\n" + link("Back to all realms", "")
	}
	if !headcount.Has(realmPath) {
		// realmPath passed cleanRealmPath, so it is safe to print.
		return "# " + short(realmPath) + "\n\nThis realm has not been counted yet. " +
			"It appears here after its first call to `headcount.Hit`.\n\n" +
			link("How to add Headcount", "how") + " · " + link("All realms", "")
	}
	q := parseQuery(query)
	if _, people := q["people"]; people {
		return renderPeople(realmPath, q.int("page", 1))
	}
	return renderRealm(realmPath, q)
}

// cleanRealmPath accepts "r/x/y" or "gno.land/r/x/y" and returns the
// full path. Only the characters a package path can contain pass, so
// the result can be printed and used as a key without further care.
func cleanRealmPath(s string) (string, bool) {
	if !strings.HasPrefix(s, domain+"/") {
		s = domain + "/" + s
	}
	if len(s) > maxPathLen || !strings.HasPrefix(s, domain+"/r/") {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '/' || c == '_' || c == '-' || c == '.'
		if !ok {
			return "", false
		}
	}
	return s, true
}

// day is one day of one realm as the board reads it.
type day struct{ calls, active, fresh int64 }

// series reads the last n days of a realm up to now, oldest first,
// never earlier than the realm's first day.
func series(path string, now int64, n int) []day {
	first, _ := headcount.FirstDay(path)
	from := now - int64(n) + 1
	if from < first {
		from = first
	}
	if now < from {
		return nil
	}
	out := make([]day, now-from+1)
	for d := from; d <= now; d++ {
		c, a, f := headcount.Day(path, d)
		out[d-from] = day{c, a, f}
	}
	return out
}

// ---- front page ----

type row struct {
	path  string
	users int64
}

// byUsers orders realms by people, most first, then by path.
type byUsers []row

func (l byUsers) Len() int      { return len(l) }
func (l byUsers) Swap(i, j int) { l[i], l[j] = l[j], l[i] }
func (l byUsers) Less(i, j int) bool {
	if l[i].users != l[j].users {
		return l[i].users > l[j].users
	}
	return l[i].path < l[j].path
}

func renderFront() string {
	var b strings.Builder
	b.WriteString("# Headcount\n\n")
	b.WriteString("**How many real people use a realm, counted on chain.**\n\n")
	b.WriteString("A realm adds one line and Headcount counts its users where nobody can edit the result: ")
	b.WriteString("the realm is named by the VM, and the person is the wallet that signed the transaction. ")
	b.WriteString(link("How to add it", "how") + ".\n\n")

	total := headcount.Realms()
	if total == 0 {
		b.WriteString("> [!NOTE]\n> No realm has been counted yet. The first one to call `headcount.Hit` appears here.\n")
		return b.String()
	}

	paths := headcount.Paths(0, maxListed)
	list := make([]row, len(paths))
	for i, p := range paths {
		list[i] = row{p, headcount.Users(p)}
	}
	sort.Sort(byUsers(list))

	now := headcount.Today()
	b.WriteString("## Realms\n\n")
	b.WriteString("| Realm | People | Came back | Active | Calls | Last 30 days |\n")
	b.WriteString("|---|---:|---:|---:|---:|---|\n")
	for _, r := range list {
		days := series(r.path, now, chartDays)
		daily := make([]int64, len(days))
		for i, d := range days {
			daily[i] = d.active
		}
		b.WriteString("| " + link(display(r.path), short(r.path)) +
			" | " + num(r.users) + " | " + num(headcount.Returning(r.path)) +
			" | " + num(headcount.Active(r.path, chartDays)) + " | " + num(headcount.Calls(r.path)) +
			" | " + dots.Image(dots.Strip(daily, dots.Style{}), "people per day") + " |\n")
	}
	if total > len(list) {
		b.WriteString("\nShowing " + strconv.Itoa(len(list)) + " of " + strconv.Itoa(total) + " realms.\n")
	}
	b.WriteString("\n**Came back** means a call on two or more different days. A wallet made to press a button once never enters that column. " +
		"**Active** counts people with a call in the last 30 days. The bars show people per day.\n")
	return b.String()
}

// ---- one realm ----

func renderRealm(path string, q query) string {
	now := headcount.Today()
	users, returning, calls := headcount.Users(path), headcount.Returning(path), headcount.Calls(path)
	first, _ := headcount.FirstDay(path)
	_, activeToday, freshToday := headcount.Day(path, now)
	active30 := headcount.Active(path, chartDays)
	name := short(path)

	var b strings.Builder
	b.WriteString("# " + display(path) + "\n\n")
	b.WriteString("**" + people(users) + "** " + hasHave(users) + " used [this realm](" + strings.TrimPrefix(path, domain) + "). ")
	if returning == 0 {
		b.WriteString("Nobody has come back on another day yet. ")
	} else {
		b.WriteString("**" + num(returning) + " came back** on another day. ")
	}
	b.WriteString("Counted on chain since " + date(first) + ".\n\n")

	// Everyone, one dot each. A user still on a first day is "fresh" today,
	// so today's marks split cleanly between the two groups.
	unit := dots.GridUnit(users)
	grid := dots.Grid(dots.GridSpec{
		Total:       users,
		Solid:       returning,
		MarkedSolid: activeToday - freshToday,
		MarkedRing:  freshToday,
		SolidLabel:  "came back · " + num(returning),
		RingLabel:   "came once · " + num(users-returning),
		MarkedLabel: "here today · " + num(activeToday),
	})
	alt := people(users) + ": " + num(returning) + " came back, " + num(users-returning) + " came once, " + num(activeToday) + " here today"
	if unit > 1 {
		alt += ". One dot is " + num(unit) + " people"
	}
	b.WriteString(dots.Image(grid, alt) + "\n\n")

	// The last 30 days.
	days := series(path, now, chartDays)
	cols := make([]dots.Column, len(days))
	var peak int64
	for i, d := range days {
		cols[i] = dots.Column{Solid: d.active - d.fresh, Ring: d.fresh}
		if d.active > peak {
			peak = d.active
		}
	}
	b.WriteString("## People per day\n\n")
	chart := dots.Columns(dots.ColumnsSpec{
		Columns:    cols,
		LeftLabel:  dayMonth(now - int64(len(days)) + 1),
		RightLabel: "today, " + dayMonth(now),
		PeakLabel:  "busiest day · " + num(peak),
	})
	b.WriteString(dots.Image(chart, "People per day for the last "+strconv.Itoa(len(days))+" days. Busiest day "+num(peak)+", today "+num(activeToday)) + "\n\n")
	b.WriteString("Red: had been here before. Ring: first visit.\n\n")

	// The same facts as numbers, each with the call that returns it.
	arg := "\"" + path + "\""
	b.WriteString("## The numbers\n\n")
	b.WriteString("| Number | Value | How to check it |\n|---|---:|---|\n")
	line := func(label string, v int64, call string) {
		b.WriteString("| " + label + " | " + num(v) + " | `" + call + "` |\n")
	}
	line("People", users, "Users("+arg+")")
	line("Came back on another day", returning, "Returning("+arg+")")
	line("Active in the last 30 days", active30, "Active("+arg+", 30)")
	line("Active in the last 7 days", headcount.Active(path, 7), "Active("+arg+", 7)")
	line("Here today", activeToday, "Active("+arg+", 1)")
	line("Calls", calls, "Calls("+arg+")")
	b.WriteString("\nThese are functions of `" + short(headcountPath()) + "`. Anyone can run them with `gnokey query vm/qeval`, and any realm can import Headcount and call them. " +
		link("See all "+people(users), name+"?people") + ".\n\n")

	if labels := headcount.Labels(path); len(labels) > 0 {
		b.WriteString("## What people do\n\n| Label | Calls |\n|---|---:|\n")
		for _, l := range labels {
			// Labels are a-z, 0-9, '-' and '_' only; Headcount refuses others.
			b.WriteString("| `" + l + "` | " + num(headcount.LabelCalls(path, l)) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(renderTargets(q, name, users, calls, active30))
	b.WriteString("\n" + link("All realms", "") + " · " + link("Add Headcount to your realm", "how") + "\n")
	return b.String()
}

// renderTargets shows progress against numbers given in the URL, so a
// team can link to a page that says how far it is from a goal.
func renderTargets(q query, name string, users, calls, active30 int64) string {
	var b strings.Builder
	b.WriteString("## Targets\n\n")
	wantUsers, wantCalls, wantActive := q.int("users", 0), q.int("calls", 0), q.int("active", 0)
	if wantUsers > 0 || wantCalls > 0 || wantActive > 0 {
		b.WriteString("| Target | Needed | Now | |\n|---|---:|---:|---|\n")
		line := func(label string, need, have int64) {
			if need <= 0 {
				return
			}
			state := num(need-have) + " to go"
			if have >= need {
				state = "reached"
			}
			b.WriteString("| " + label + " | " + num(need) + " | " + num(have) + " | " + state + " |\n")
		}
		line("People", wantUsers, users)
		line("Calls", wantCalls, calls)
		line("Active in the last 30 days", wantActive, active30)
		b.WriteString("\n")
	}
	b.WriteString("Put targets in the address to see progress, for example " +
		link("50 people, 500 calls, 20 active", name+"?users=50&calls=500&active=20") + " or " +
		link("100 people, 1,500 calls, 50 active", name+"?users=100&calls=1500&active=50") + ".\n")
	return b.String()
}

// ---- people of one realm ----

func renderPeople(path string, page int64) string {
	name := short(path)
	users := headcount.Users(path)
	pages := (users + pageSize - 1) / pageSize
	if page > pages {
		page = pages
	}
	if page < 1 {
		page = 1
	}

	var b strings.Builder
	b.WriteString("# People of " + display(path) + "\n\n")
	b.WriteString(people(users) + ", in the order they are stored. Days are UTC.\n\n")
	b.WriteString("| Address | First seen | Last seen | Days | Calls |\n|---|---|---|---:|---:|\n")
	for _, p := range headcount.People(path, int(page-1)*pageSize, pageSize) {
		// The address comes from the VM, never from a caller's argument.
		b.WriteString("| " + p.Address.String() + " | " + date(p.First) + " | " + date(p.Last) +
			" | " + num(p.Days) + " | " + num(p.Calls) + " |\n")
	}
	b.WriteString("\nPage " + num(page) + " of " + num(pages))
	if page > 1 {
		b.WriteString(" · " + link("Previous", name+"?people&page="+num(page-1)))
	}
	if page < pages {
		b.WriteString(" · " + link("Next", name+"?people&page="+num(page+1)))
	}
	b.WriteString("\n\n" + link("Back to "+display(path), name) + "\n")
	return b.String()
}

// ---- how to ----

func renderHow() string {
	hc := headcountPath()
	return "# Add Headcount to a realm\n\n" +
		"Import Headcount and call `Hit` in every function you want counted.\n\n" +
		"```go\nimport \"" + hc + "\"\n\nfunc Play(cur realm) {\n\theadcount.Hit(cross(cur))\n\t// your code\n}\n```\n\n" +
		"Use `Tag` instead to also see which function people use. Labels are 1 to 24 characters of `a-z`, `0-9`, `-` and `_`, at most 12 per realm.\n\n" +
		"```go\nheadcount.Tag(cross(cur), \"play\")\n```\n\n" +
		"## What gets counted\n\n" +
		"- **The realm** is `cur.Previous()`: the realm that made the call, as the VM saw it. A realm cannot report for another realm.\n" +
		"- **The person** is the user at the top of the same call chain: the wallet that signed the transaction. A realm cannot report a user who did not sign.\n" +
		"- A wallet that calls `Hit` directly is refused, because there is no realm to count it for.\n\n" +
		"## What it costs\n\n" +
		"Headcount holds no coins and has no fee. A counted call uses more gas than the same call without it, because Headcount loads and saves its records. " +
		"The transaction that brings a new person to a realm stores one record of 56 bytes, so that user's storage deposit grows by about 0.006 GNOT at 100 ugnot per byte. " +
		"The first call ever counted for a realm also pays for the realm's meter. Later calls by the same person update the record in place.\n\n" +
		"## Read the numbers from your own realm\n\n" +
		"```go\nif !headcount.Seen(\"gno.land/r/alice/dice\", user) {\n\tpanic(\"play a round of dice first\")\n}\n```\n\n" +
		"`Users`, `Returning`, `Calls`, `Active`, `Seen`, `Visitor`, `Day`, `FirstDay`, `Labels`, `LabelCalls`, `People` and `Paths` are plain functions. They return values and fresh copies, never pointers into Headcount's state.\n\n" +
		"## What it cannot tell you\n\n" +
		"One person can own many wallets. Headcount counts wallets that signed, and shows how many of them came back on another day. " +
		"That makes cheap, one-click padding visible, but a patient person with many wallets can still return with each of them.\n\n" +
		link("All realms", "") + "\n"
}

// ---- small helpers ----

// headcountPath is the realm the board reads: its parent path.
func headcountPath() string {
	return strings.TrimSuffix(self, "/board")
}

type query map[string]string

// parseQuery reads "a=1&b&c=x". Values are only ever parsed as numbers
// or tested for presence, never printed.
func parseQuery(s string) query {
	q := query{}
	for _, part := range strings.Split(s, "&") {
		if part == "" {
			continue
		}
		k, v := part, ""
		if i := strings.IndexByte(part, '='); i >= 0 {
			k, v = part[:i], part[i+1:]
		}
		q[k] = v
	}
	return q
}

// int returns a non-negative number from the query, or def.
func (q query) int(key string, def int64) int64 {
	v, ok := q[key]
	if !ok || len(v) == 0 || len(v) > 12 {
		return def
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil || n < 0 {
		return def
	}
	return n
}

// link makes a markdown link to a page of this realm.
func link(label, route string) string {
	return "[" + label + "](" + strings.TrimPrefix(self, domain) + ":" + route + ")"
}

// short drops the domain: "gno.land/r/a/b" is shown as "r/a/b".
func short(path string) string {
	return strings.TrimPrefix(path, domain+"/")
}

// display is short with a long address namespace cut down, so that
// "r/g1unc25ej2kxl7c26yqgvnxzwuwjctcjqll7nlyu/well" reads "r/g1unc2…7nlyu/well".
func display(path string) string {
	parts := strings.Split(short(path), "/")
	if len(parts) > 1 && len(parts[1]) == 40 && strings.HasPrefix(parts[1], "g1") {
		parts[1] = parts[1][:6] + "…" + parts[1][35:]
	}
	return strings.Join(parts, "/")
}

// num writes 12345 as "12,345".
func num(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	if neg {
		return "-" + s
	}
	return s
}

func people(n int64) string {
	if n == 1 {
		return "1 person"
	}
	return num(n) + " people"
}

func hasHave(n int64) string {
	if n == 1 {
		return "has"
	}
	return "have"
}

func date(day int64) string {
	return time.Unix(day*secPerDay, 0).UTC().Format("2 January 2006")
}

func dayMonth(day int64) string {
	return time.Unix(day*secPerDay, 0).UTC().Format("2 Jan")
}
