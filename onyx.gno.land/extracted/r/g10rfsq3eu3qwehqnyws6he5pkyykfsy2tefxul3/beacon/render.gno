package beacon

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

var webPath string // e.g. "/r/g10rfsq3eu3qwehqnyws6he5pkyykfsy2tefxul3/beacon"

func init() {
	webPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

var statusIcon = map[string]string{
	Operational:   "🟢",
	Maintenance:   "🔵",
	Degraded:      "🟡",
	PartialOutage: "🟠",
	MajorOutage:   "🔴",
}

var dayIcon = map[string]string{
	Operational:   "🟩",
	Maintenance:   "🟦",
	Degraded:      "🟨",
	PartialOutage: "🟧",
	MajorOutage:   "🟥",
}

var statusLabel = map[string]string{
	Operational:   "Operational",
	Maintenance:   "Under maintenance",
	Degraded:      "Degraded performance",
	PartialOutage: "Partial outage",
	MajorOutage:   "Major outage",
}

var overallBanner = map[string]string{
	Operational:   "All systems operational",
	Maintenance:   "Scheduled maintenance in progress",
	Degraded:      "Some systems are degraded",
	PartialOutage: "Partial system outage",
	MajorOutage:   "Major system outage",
}

// Render routes:
//
//	""                 home: all pages + live activity
//	"<slug>"           a status page
//	"<slug>/<id>"      an incident with its full timeline
//	"u/<address>"      a user's dashboard of subscribed pages
//	"help"             how to use Beacon
func Render(path string) string {
	now := time.Now()
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome(now)
	}
	if path == "help" {
		return renderHelp()
	}
	parts := strings.Split(path, "/")
	if parts[0] == "u" && len(parts) == 2 {
		return renderUser(parts[1], now)
	}
	v := pages.Get(parts[0])
	if v == nil {
		return "# 404\n\nNo status page called " + sanitize.InlineText(parts[0]) + ". [Back home](" + webPath + ")"
	}
	p := v.(*Page)
	if len(parts) == 1 {
		return renderPage(p, now)
	}
	id, err := strconv.Atoi(parts[1])
	if err != nil || id < 1 || id > len(p.Incidents) {
		return "# 404\n\nNo such incident. [Back to " + inl(p.Name) + "](" + webPath + ":" + p.Slug + ")"
	}
	return renderIncident(p, p.Incidents[id-1], now)
}

func renderHome(now time.Time) string {
	var b strings.Builder
	b.WriteString("# 🗼 Beacon\n\n")
	b.WriteString("**Status pages for Gno.land, on-chain.** See what's up, what's down, and what's being fixed, for every project that runs a Beacon. ")
	b.WriteString("Realms can report their own health, and quiet heartbeats raise the alarm automatically.\n\n")
	b.WriteString("[➕ Create a status page](" + fn("CreatePage") + ") · [📖 How it works](" + webPath + ":help)\n\n")

	if pages.Size() == 0 {
		b.WriteString("_No status pages yet. Be the first!_\n")
		return b.String()
	}

	// Pages with problems first, then the rest.
	b.WriteString("## Status pages\n\n| | Project | Status | Components | Open incidents |\n|---|---|---|---|---|\n")
	for rank := 4; rank >= 0; rank-- {
		pages.Iterate("", "", func(_ string, v any) bool {
			p := v.(*Page)
			o := p.Overall(now)
			if statusRank[o] != rank {
				return false
			}
			b.WriteString(ufmt.Sprintf("| %s | [%s](%s:%s) | %s | %d | %d |\n",
				statusIcon[o], cell(p.Name), webPath, p.Slug, statusLabel[o], len(p.Components), openCount(p)))
			return false
		})
	}

	if len(feed) > 0 {
		b.WriteString("\n## Live activity\n\n")
		n := 0
		for i := len(feed) - 1; i >= 0 && n < 10; i-- {
			f := feed[i]
			b.WriteString(ufmt.Sprintf("- %s **%s** · [%s](%s:%s/%d) · %s\n",
				phaseIcon(f.Phase), f.Slug, inl(f.Title), webPath, f.Slug, f.ID, ago(f.At, now)))
			n++
		}
	}
	return b.String()
}

func renderPage(p *Page, now time.Time) string {
	var b strings.Builder
	o := p.Overall(now)
	b.WriteString("# " + inl(p.Name) + "\n\n")
	if p.Description != "" {
		b.WriteString(sanitize.Block(p.Description) + "\n\n")
	}
	b.WriteString("> ## " + statusIcon[o] + " " + overallBanner[o] + "\n\n")

	// Active incidents
	active := false
	for i := len(p.Incidents) - 1; i >= 0; i-- {
		inc := p.Incidents[i]
		if !inc.Open() {
			continue
		}
		if !active {
			b.WriteString("## 🚨 Active incidents\n\n")
			active = true
		}
		last := inc.Updates[len(inc.Updates)-1]
		b.WriteString(ufmt.Sprintf("#### [%s](%s:%s/%d)\n\n", inl(inc.Title), webPath, p.Slug, inc.ID))
		b.WriteString(ufmt.Sprintf("%s **%s** · %s · started %s\n\n> %s\n\n",
			phaseIcon(inc.Phase), capital(inc.Phase), statusLabel[inc.Severity], ago(inc.StartedAt, now), inl(last.Message)))
	}

	// Components with 30-day bar
	b.WriteString("## Components\n\n")
	if len(p.Components) == 0 {
		b.WriteString("_No components yet._\n\n")
	}
	for _, c := range p.Components {
		s, stale := c.effectiveStatus(now)
		label := statusLabel[s]
		if stale {
			label = "No heartbeat for " + dur(now.Sub(c.LastHeartbeat)) + " (stale)"
		}
		up := p.Uptime(c.Name, now)
		b.WriteString(ufmt.Sprintf("**%s** %s %s · %s uptime\n\n", inl(c.Name), statusIcon[s], label, pct(up)))
		b.WriteString(uptimeBar(p, c.Name, now) + "\n\n")
		if c.HeartbeatTTL > 0 && !stale {
			b.WriteString(ufmt.Sprintf("<sub>💓 heartbeat every %s · last %s</sub>\n\n", dur(c.HeartbeatTTL), ago(c.LastHeartbeat, now)))
		}
	}
	b.WriteString("<sub>30 days, oldest → today. 🟩 ok · 🟦 maintenance · 🟨 degraded · 🟧 partial · 🟥 major</sub>\n\n")

	// History
	resolved := 0
	for i := len(p.Incidents) - 1; i >= 0 && resolved < 10; i-- {
		inc := p.Incidents[i]
		if inc.Open() {
			continue
		}
		if resolved == 0 {
			b.WriteString("## Past incidents\n\n")
		}
		b.WriteString(ufmt.Sprintf("- ✅ [%s](%s:%s/%d) · %s · lasted %s · %s\n",
			inl(inc.Title), webPath, p.Slug, inc.ID, statusLabel[inc.Severity],
			dur(inc.ResolvedAt.Sub(inc.StartedAt)), inc.StartedAt.UTC().Format("Jan 2, 15:04 UTC")))
		resolved++
	}
	if resolved == 0 && !active {
		b.WriteString("## Past incidents\n\n_No incidents reported._ 🎉\n\n")
	}

	// Footer: subscribe + maintainer actions
	b.WriteString(ufmt.Sprintf("\n---\n\n👥 **%d subscribers** · [🔔 Subscribe](%s) · [🔕 Unsubscribe](%s)\n\n",
		p.Subscribers.Size(), fn("Subscribe", "slug", p.Slug), fn("Unsubscribe", "slug", p.Slug)))
	b.WriteString("<details><summary>🛠 Maintainer actions</summary>\n\n")
	b.WriteString("- [Open an incident](" + fn("OpenIncident", "slug", p.Slug) + ")\n")
	b.WriteString("- [Post an incident update / resolve](" + fn("PostUpdate", "slug", p.Slug) + ")\n")
	b.WriteString("- [Set a component status](" + fn("SetStatus", "slug", p.Slug) + ")\n")
	b.WriteString("- [Add a component](" + fn("AddComponent", "slug", p.Slug) + ")\n")
	b.WriteString("- [Enable heartbeat watchdog](" + fn("EnableHeartbeat", "slug", p.Slug) + ")\n")
	b.WriteString("- [Add a maintainer (user or realm)](" + fn("AddMaintainer", "slug", p.Slug) + ")\n\n")
	b.WriteString("Owner: `" + p.Owner.String() + "`")
	if len(p.Maintainers) > 0 {
		b.WriteString(" · Maintainers:")
	}
	for _, m := range p.Maintainers {
		b.WriteString(" `" + m.String() + "`")
	}
	b.WriteString("\n\n</details>\n\n[← All status pages](" + webPath + ")\n")
	return b.String()
}

func renderIncident(p *Page, inc *Incident, now time.Time) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", inl(inc.Title)))
	state := "🔴 Ongoing for " + dur(now.Sub(inc.StartedAt))
	if !inc.Open() {
		state = "✅ Resolved after " + dur(inc.ResolvedAt.Sub(inc.StartedAt))
	}
	b.WriteString(ufmt.Sprintf("**%s** · %s %s · affects %s\n\n", state, statusIcon[inc.Severity],
		statusLabel[inc.Severity], inl(strings.Join(inc.Affected, ", "))))
	b.WriteString("## Timeline\n\n")
	for i := len(inc.Updates) - 1; i >= 0; i-- {
		u := inc.Updates[i]
		b.WriteString(ufmt.Sprintf("**%s %s** · %s\n\n%s\n\n<sub>by `%s`</sub>\n\n",
			phaseIcon(u.Phase), capital(u.Phase), u.At.UTC().Format("Jan 2, 15:04:05 UTC"), sanitize.Block(u.Message), short(u.Author)))
	}
	if inc.Open() {
		b.WriteString("[✍️ Post an update](" + fn("PostUpdate", "slug", p.Slug, "id", strconv.Itoa(inc.ID)) + ")\n\n")
	}
	b.WriteString("[← " + inl(p.Name) + " status](" + webPath + ":" + p.Slug + ")\n")
	return b.String()
}

func renderUser(addr string, now time.Time) string {
	var b strings.Builder
	b.WriteString("# My status dashboard\n\n" + sanitize.InlineText(addr) + "\n\n")
	v := userSubs.Get(addr)
	if v == nil || v.(*avl.Tree).Size() == 0 {
		b.WriteString("_Not subscribed to any status page yet._ Browse [all pages](" + webPath + ") and hit 🔔 Subscribe.\n")
		return b.String()
	}
	t := v.(*avl.Tree)
	bad := 0
	var rows strings.Builder
	t.Iterate("", "", func(slug string, _ any) bool {
		pv := pages.Get(slug)
		if pv == nil {
			return false
		}
		p := pv.(*Page)
		o := p.Overall(now)
		if o != Operational {
			bad++
		}
		rows.WriteString(ufmt.Sprintf("| %s | [%s](%s:%s) | %s | %d |\n", statusIcon[o], cell(p.Name), webPath, slug, statusLabel[o], openCount(p)))
		return false
	})
	if bad == 0 {
		b.WriteString("> ## 🟢 Everything you depend on is operational\n\n")
	} else {
		b.WriteString(ufmt.Sprintf("> ## ⚠️ %d of %d projects you follow have issues\n\n", bad, t.Size()))
	}
	b.WriteString("| | Project | Status | Open incidents |\n|---|---|---|---|\n")
	b.WriteString(rows.String())
	return b.String()
}

func renderHelp() string {
	return "# How Beacon works\n\n" +
		"**1. Create a page.** Call [CreatePage](" + fn("CreatePage") + ") with a slug, name, and comma-separated components (e.g. `API, Realm, Website`). You become the owner.\n\n" +
		"**2. Report incidents.** [OpenIncident](" + fn("OpenIncident") + ") marks components as degraded / partial / major outage. " +
		"[PostUpdate](" + fn("PostUpdate") + ") adds timeline entries: `investigating → identified → monitoring → resolved`. Resolving restores the components.\n\n" +
		"**3. Automate it.** [EnableHeartbeat](" + fn("EnableHeartbeat") + ") sets a TTL. A bot or realm calls `Heartbeat` periodically; if it stops, the component turns 🔴 *stale* on its own.\n\n" +
		"**4. Let realms self-report.** [AddMaintainer](" + fn("AddMaintainer") + ") accepts a realm address. That realm can then call `SetStatus`, `OpenIncident` or `Heartbeat` from its own code.\n\n" +
		"**5. Depend on others safely.** Other realms can import Beacon and check `IsOperational(slug)`, `ComponentStatus`, `ComponentUptime` before calling a dependency.\n\n" +
		"**6. Follow what you use.** [Subscribe](" + fn("Subscribe") + ") and see everything you depend on at `" + webPath + ":u/<your address>`.\n\n" +
		"Uptime is computed from incident history over 30 days: major outages count fully, partial outages count half; maintenance and degradation don't count against uptime.\n\n" +
		"[← Home](" + webPath + ")\n"
}

// ---- formatting helpers ----

func uptimeBar(p *Page, comp string, now time.Time) string {
	today := now.Truncate(day)
	var b strings.Builder
	for i := uptimeDays - 1; i >= 0; i-- {
		start := today.Add(-time.Duration(i) * day)
		if start.Add(day).Before(p.CreatedAt) {
			b.WriteString("⬜")
			continue
		}
		b.WriteString(dayIcon[p.worstOnDay(comp, start, now)])
	}
	return b.String()
}

func fn(name string, kv ...string) string {
	s := webPath + "$help&func=" + name
	for i := 0; i+1 < len(kv); i += 2 {
		s += "&" + kv[i] + "=" + kv[i+1]
	}
	return s
}

func openCount(p *Page) int {
	n := 0
	for _, inc := range p.Incidents {
		if inc.Open() {
			n++
		}
	}
	return n
}

func phaseIcon(phase string) string {
	switch phase {
	case Investigating:
		return "🔍"
	case Identified:
		return "🧭"
	case Monitoring:
		return "👀"
	case Resolved:
		return "✅"
	}
	return "•"
}

func capital(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func pct(bp int) string {
	frac := bp % 100
	fs := strconv.Itoa(frac)
	if frac < 10 {
		fs = "0" + fs
	}
	return strconv.Itoa(bp/100) + "." + fs + "%"
}

func dur(d time.Duration) string {
	if d < time.Minute {
		return strconv.Itoa(int(d/time.Second)) + "s"
	}
	if d < time.Hour {
		return strconv.Itoa(int(d/time.Minute)) + "m"
	}
	if d < day {
		h := int(d / time.Hour)
		m := int((d % time.Hour) / time.Minute)
		if m == 0 {
			return strconv.Itoa(h) + "h"
		}
		return strconv.Itoa(h) + "h " + strconv.Itoa(m) + "m"
	}
	return strconv.Itoa(int(d/day)) + "d " + strconv.Itoa(int((d%day)/time.Hour)) + "h"
}

func ago(t, now time.Time) string {
	d := now.Sub(t)
	if d < 5*time.Second {
		return "just now"
	}
	return dur(d) + " ago"
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func inl(s string) string  { return sanitize.InlineText(s) }
func cell(s string) string { return sanitize.TableCell(s) }
