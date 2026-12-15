package proctor

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/scope/v1"
)

const appsPerPage = 20

// Render serves the gnoweb pages:
//
//	""            home: what Proctor is, totals, apps, flagged realms
//	"apps"        the app list, "?page=N"
//	"apps/<slug>" one app, with its recommended scope explained and rated
//	"flags"       flagged and reported realms
//	"u/<address>" an address's labels, last checkup and reports filed
//	"scope?e=…"   explains any allow-path entry
func Render(path string) string {
	p, query := splitRenderPath(path)
	switch {
	case p == "":
		return renderHome()
	case p == "apps":
		page, _ := strconv.Atoi(queryValue(query, "page"))
		return renderApps(page)
	case strings.HasPrefix(p, "apps/"):
		return renderApp(strings.TrimPrefix(p, "apps/"))
	case p == "flags":
		return renderFlags()
	case strings.HasPrefix(p, "u/"):
		return renderUser(address(strings.TrimPrefix(p, "u/")))
	case p == "scope":
		return renderScope(queryValue(query, "e"))
	}
	return "# Not found\n\nThere is no page at this path.\n"
}

// link points at another page of this realm in gnoweb.
func link(text, renderPath string) string {
	return "[" + text + "](/" + strings.TrimPrefix(self, "gno.land/") + ":" + renderPath + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Proctor\n\n")
	b.WriteString("A proctor is an agent who acts on someone else's behalf. On Gno.land, every session key ")
	b.WriteString("and token approval is one. This realm keeps the public part of Proctor: an app registry, ")
	b.WriteString("labels for session keys, and community reports of bad realms with curator verdicts.\n\n")
	b.WriteString("| Apps | Labelled sessions | Reports | Flagged realms | Checkups |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(counters.Apps) + " | " + strconv.Itoa(counters.Labels) + " | " +
		strconv.Itoa(counters.Reports) + " | " + strconv.Itoa(counters.Flagged) + " | " + strconv.Itoa(counters.Checkups) + " |\n\n")

	b.WriteString("## Apps\n\n")
	list := ListApps(0, 5)
	if len(list) == 0 {
		b.WriteString("No apps registered yet.\n\n")
	}
	for _, a := range list {
		b.WriteString("- " + link(esc(a.Name), "apps/"+a.Slug) + verifiedMark(a.Verified) + "\n")
	}
	if counters.Apps > len(list) {
		b.WriteString("\n" + link("All apps", "apps") + "\n")
	}

	b.WriteString("\n## Flagged realms\n\n")
	flagged := ListFlags(StatusFlagged, 0, 5)
	if len(flagged) == 0 {
		b.WriteString("None.\n")
	}
	for _, f := range flagged {
		b.WriteString("- `" + f.Path + "`\n")
	}
	b.WriteString("\n" + link("Every reported realm", "flags") + " · " + link("Explain an allow-path entry", "scope?e=vm/exec") + "\n")
	return b.String()
}

func verifiedMark(v bool) string {
	if v {
		return " (verified)"
	}
	return ""
}

func renderApps(page int) string {
	if page < 1 {
		page = 1
	}
	var b strings.Builder
	b.WriteString("# Apps\n\n")
	list := ListApps((page-1)*appsPerPage, appsPerPage)
	if len(list) == 0 {
		b.WriteString("No apps on this page.\n")
	}
	for _, a := range list {
		b.WriteString("- " + link(esc(a.Name), "apps/"+a.Slug) + verifiedMark(a.Verified) + ": " + esc(a.Description) + "\n")
	}
	if page > 1 {
		b.WriteString("\n" + link("Previous page", "apps?page="+strconv.Itoa(page-1)))
	}
	if page*appsPerPage < counters.Apps {
		b.WriteString("\n" + link("Next page", "apps?page="+strconv.Itoa(page+1)))
	}
	return b.String() + "\n"
}

func renderApp(slug string) string {
	v := apps.Get(slug)
	if v == nil {
		return "# Not found\n\nNo app with that slug.\n"
	}
	a := v.(*App)
	var b strings.Builder
	b.WriteString("# " + esc(a.Name) + verifiedMark(a.Verified) + "\n\n")
	if a.Description != "" {
		b.WriteString(esc(a.Description) + "\n\n")
	}
	b.WriteString("- Website: " + esc(a.URL) + "\n")
	b.WriteString("- Owner: " + link(short(a.Owner), "u/"+a.Owner.String()) + "\n")
	b.WriteString("\n## Realms\n\n")
	for _, r := range a.Realms {
		b.WriteString("- `" + r + "`" + flagNote(r) + "\n")
	}
	b.WriteString("\n## Recommended scope\n\n")
	if len(a.Scope) == 0 {
		b.WriteString("None given.\n")
		return b.String()
	}
	entries := []scope.Entry{}
	names := map[string]string{}
	for _, r := range a.Realms {
		names[r] = a.Name
	}
	for _, raw := range a.Scope {
		e, err := scope.Parse(raw)
		if err != nil {
			continue
		}
		entries = append(entries, e)
		b.WriteString("- " + code(raw) + ": " + esc(scope.Describe(e, names)) + "\n")
	}
	now := time.Now().Unix()
	level, reasons := scope.Risk(entries, scope.Limits{ExpiresAt: now + DayInSeconds, Now: now})
	b.WriteString("\nRisk for a one-day session with no GNOT spending: **" + level.String() + "**")
	if len(reasons) > 0 {
		b.WriteString(" (" + esc(strings.Join(reasons, "; ")) + ")")
	}
	return b.String() + "\n"
}

func flagNote(path string) string {
	if IsFlagged(path) {
		return " **flagged by curators**"
	}
	if status, count, _ := FlagOf(path); status == StatusReported {
		return " (reported " + strconv.Itoa(count) + " times, not reviewed)"
	}
	return ""
}

func renderFlags() string {
	var b strings.Builder
	b.WriteString("# Reported realms\n\nReports are public. Only curators can mark a realm flagged.\n\n")
	all := ListFlags("", 0, 50)
	if len(all) == 0 {
		b.WriteString("No reports yet.\n")
		return b.String()
	}
	b.WriteString("| Realm | Status | Reports | Latest reason |\n|---|---|---|---|\n")
	for _, f := range all {
		last := ""
		if len(f.Reasons) > 0 {
			last = esc(f.Reasons[len(f.Reasons)-1].Reason)
		}
		b.WriteString("| `" + f.Path + "` | " + f.Status + " | " + strconv.Itoa(f.Count) + " | " + last + " |\n")
	}
	return b.String()
}

func renderUser(addr address) string {
	if !addr.IsValid() {
		return "# Not found\n\nNot a valid address.\n"
	}
	var b strings.Builder
	b.WriteString("# " + short(addr) + "\n\n")

	b.WriteString("## Labelled sessions\n\nLabels only: this realm cannot read the chain's session list.\n\n")
	views := LabelsOf(addr)
	if len(views) == 0 {
		b.WriteString("None.\n")
	}
	for _, v := range views {
		line := "- `" + short(v.SessionKey) + "`"
		if v.Label.AppSlug != "" {
			line += " " + link(esc(v.Label.AppSlug), "apps/"+v.Label.AppSlug)
		}
		if v.Label.Note != "" {
			line += ": " + esc(v.Label.Note)
		}
		b.WriteString(line + "\n")
	}

	b.WriteString("\n## Last checkup\n\n")
	c := CheckupOf(addr)
	if c.At == 0 {
		b.WriteString("None recorded.\n")
	} else {
		b.WriteString("Score **" + strconv.Itoa(c.Score) + "** (self-reported): " + strconv.Itoa(c.Sessions) +
			" sessions, " + strconv.Itoa(c.HighRisk) + " high risk, " + strconv.Itoa(c.Approvals) + " approvals.\n")
	}

	b.WriteString("\n## Reports filed\n\n")
	prefix := addr.String() + "|"
	filed := 0
	reportLog.Iterate(prefix, prefix+"~", func(key string, _ any) bool {
		b.WriteString("- `" + strings.TrimPrefix(key, prefix) + "`\n")
		filed++
		return false
	})
	if filed == 0 {
		b.WriteString("None.\n")
	}
	return b.String()
}

func renderScope(entry string) string {
	var b strings.Builder
	b.WriteString("# Explain an allow-path entry\n\n")
	if entry == "" {
		b.WriteString("Add `?e=<entry>` to the path, for example `scope?e=vm/exec:gno.land/r/demo/darts`.\n")
		return b.String()
	}
	e, err := scope.Parse(entry)
	if err != nil {
		b.WriteString(esc(entry) + " is not valid: " + esc(err.Error()) + "\n")
		return b.String()
	}
	now := time.Now().Unix()
	level, reasons := scope.Risk([]scope.Entry{e}, scope.Limits{ExpiresAt: now + DayInSeconds, Now: now})
	b.WriteString(code(e.String()) + "\n\n" + esc(scope.Describe(e, nil)) + "\n\n")
	b.WriteString("Risk for a one-day session with no GNOT spending: **" + level.String() + "**")
	if len(reasons) > 0 {
		b.WriteString(" (" + esc(strings.Join(reasons, "; ")) + ")")
	}
	return b.String() + "\n"
}

// code shows s as inline code, or as escaped text when s could break out of a code span.
func code(s string) string {
	if s == "" || strings.ContainsAny(s, "`\n\r|<>") {
		return esc(s)
	}
	return "`" + s + "`"
}
