package registry

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render serves the on-chain dashboard (FR-R-30..34): plain gnoweb Markdown,
// no external assets. Paths: "", "realms", "antibodies", "trips",
// "autopsy/<id>", "realm/<path>".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "realms":
		return renderRealms()
	case path == "antibodies":
		return renderAntibodies()
	case path == "trips":
		return renderTrips()
	case strings.HasPrefix(path, "autopsy/"):
		return renderAutopsy(strings.TrimPrefix(path, "autopsy/"))
	case strings.HasPrefix(path, "realm/"):
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	}
	return "# Not found\n\n[Back to the dashboard](" + link("") + ")\n"
}

func link(sub string) string {
	l := "/" + strings.TrimPrefix(selfPath, "gno.land/")
	if sub != "" {
		l += ":" + sub
	}
	return l
}

func nav() string {
	return "[Home](" + link("") + ") · [Realms](" + link("realms") + ") · [Antibodies](" + link("antibodies") +
		") · [Trips](" + link("trips") + ")\n\n"
}

func renderHome() string {
	var b strings.Builder
	h := runtime.ChainHeight()
	active := 0
	antibodies.Iterate("", "", func(_ string, v any) bool {
		if v.(*Antibody).live(h) {
			active++
		}
		return false
	})
	b.WriteString("# Antibody registry\n\nShared immune memory for Gno.land realms: when one realm is attacked, every subscribed realm rejects the attacker.\n\n")
	b.WriteString(nav())
	b.WriteString("| Protected realms | Active antibodies | Trips (24 h) | Blocked calls |\n|---|---|---|---|\n")
	b.WriteString("| " + itoa(realms.Size()) + " | " + itoa(active) + " | " + itoa(trips24h()) + " | " + itoa(blockedTotal) + " |\n\n")

	b.WriteString("## Latest trips\n\n")
	b.WriteString(tripTable(5))
	b.WriteString("## Latest antibodies\n\n")
	b.WriteString(antibodyTable(5, h))
	if missionControlURL != "" {
		b.WriteString("Live view: [Mission Control](" + missionControlURL + ")\n\n")
	}
	b.WriteString("_Block " + strconv.FormatInt(h, 10) + ". Admin: `" + admin.String() + "`._\n")
	return b.String()
}

func renderRealms() string {
	var b strings.Builder
	b.WriteString("# Protected realms\n\n" + nav())
	if realms.Size() == 0 {
		return b.String() + "No realms enrolled yet.\n"
	}
	b.WriteString("| Realm | Status | Lab | Last trip | Blocked calls |\n|---|---|---|---|---|\n")
	realms.Iterate("", "", func(_ string, v any) bool {
		r := v.(*ProtectedRealm)
		lab := ""
		if r.Lab {
			lab = "TEST ONLY lab"
		}
		last := "none"
		if r.LastTripID != "" {
			last = "#" + r.LastTripID
		}
		b.WriteString("| [" + cell(r.Name) + "](" + link("realm/"+r.Path) + ") | " + statusLabel(r.Status) + " | " + lab + " | " + last + " | " + itoa(r.BlockedCalls) + " |\n")
		return false
	})
	return b.String()
}

func renderAntibodies() string {
	return "# Antibodies\n\n" + nav() + antibodyTable(PageSize, runtime.ChainHeight()) +
		"_Newest " + itoa(PageSize) + " shown; ListAntibodiesJSON pages through all._\n"
}

func renderTrips() string {
	return "# Trips\n\n" + nav() + tripTable(PageSize)
}

func renderRealm(path string) string {
	v := realms.Get(path)
	if v == nil {
		return "# Not enrolled\n\n" + nav() + "`" + cell(path) + "` is not a protected realm.\n"
	}
	r := v.(*ProtectedRealm)
	var b strings.Builder
	b.WriteString("# " + cell(r.Name) + "\n\n" + nav())
	b.WriteString("- Path: [`" + r.Path + "`](/" + strings.TrimPrefix(r.Path, "gno.land/") + ")\n")
	b.WriteString("- Status: " + statusLabel(r.Status) + "\n- Owner: `" + r.Owner.String() + "`\n")
	b.WriteString("- Enrolled at block " + strconv.FormatInt(r.EnrolledAt, 10) + "\n- Blocked calls: " + itoa(r.BlockedCalls) + "\n")
	if r.Lab {
		b.WriteString("- **TEST ONLY**: Attack Lab realm; its antibodies are sandboxed and expire.\n")
	}
	b.WriteString("\n## Trips\n\n| # | Rule | Height | Tx |\n|---|---|---|---|\n")
	n := 0
	trips.ReverseIterate("", "", func(_ string, v any) bool {
		t := v.(*Trip)
		if t.Victim == path {
			b.WriteString("| " + t.ID + " | `" + cell(t.RuleID) + "` | " + strconv.FormatInt(t.Height, 10) + " | `" + cell(t.TxHash) + "` |\n")
			n++
		}
		return n >= PageSize
	})
	return b.String()
}

func renderAutopsy(id string) string {
	au := getAutopsy(id)
	if au == nil {
		return "# Autopsy not found\n\n" + nav()
	}
	a := getAntibody(au.AntibodyID)
	var b strings.Builder
	b.WriteString("# Autopsy #" + au.ID + "\n\n" + nav())
	b.WriteString("> [!WARNING]\n> AI-generated; verify before acting. Model `" + cell(au.Model) + "`, prompt `" + cell(au.PromptVersion) + "`.\n\n")
	if a != nil {
		b.WriteString("Antibody #" + a.ID + " · victim `" + a.Victim + "` · rule `" + cell(a.RuleID) + "` · caller `" + a.CallerAddr.String() + "`")
		if a.CallerPath != "" {
			b.WriteString(" via [`" + a.CallerPath + "`](/" + strings.TrimPrefix(a.CallerPath, "gno.land/") + ")")
		}
		b.WriteString(" · failed tx `" + cell(a.TxHash) + "`\n\n")
	}
	b.WriteString(au.Markdown + "\n")
	for _, ad := range au.Addenda {
		b.WriteString("\n---\n\n**Addendum (block " + strconv.FormatInt(ad.Height, 10) + "):** " + ad.Markdown + "\n")
	}
	return b.String()
}

func tripTable(limit int) string {
	if trips.Size() == 0 {
		return "No trips yet.\n\n"
	}
	var b strings.Builder
	b.WriteString("| # | Realm | Rule | Height |\n|---|---|---|---|\n")
	trips.ReverseIterateByOffset(0, limit, func(_ string, v any) bool {
		t := v.(*Trip)
		b.WriteString("| " + t.ID + " | [`" + shortPath(t.Victim) + "`](" + link("realm/"+t.Victim) + ") | `" + cell(t.RuleID) + "` | " + strconv.FormatInt(t.Height, 10) + " |\n")
		return false
	})
	return b.String() + "\n"
}

func antibodyTable(limit int, h int64) string {
	if antibodies.Size() == 0 {
		return "No antibodies yet.\n\n"
	}
	var b strings.Builder
	b.WriteString("| # | Caller | Victim | Rule | Sev | Status | Autopsy |\n|---|---|---|---|---|---|---|\n")
	antibodies.ReverseIterateByOffset(0, limit, func(_ string, v any) bool {
		a := v.(*Antibody)
		who := "`" + shortAddr(a.CallerAddr.String()) + "`"
		if a.CallerPath != "" {
			who += " via `" + shortPath(a.CallerPath) + "`"
		}
		st := a.displayStatus(h)
		if a.Sandbox {
			st += " (sandbox, expires " + strconv.FormatInt(a.ExpiresAt, 10) + ")"
		}
		au := "pending"
		if a.AutopsyID != "" {
			au = "[#" + a.AutopsyID + "](" + link("autopsy/"+a.AutopsyID) + ")"
		}
		b.WriteString("| " + a.ID + " | " + who + " | `" + shortPath(a.Victim) + "` | `" + cell(a.RuleID) + "` | " + itoa(a.Severity) + " | " + st + " | " + au + " |\n")
		return false
	})
	return b.String() + "\n"
}

// statusLabel never relies on colour alone (FR-F-42 applies on-chain too).
func statusLabel(s string) string {
	switch s {
	case StatusActive:
		return "🟢 Active"
	case StatusPaused:
		return "🔴 Paused"
	}
	return s
}

// cell keeps reporter- or attacker-influenced text inside one table cell or
// inline code span.
func cell(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.ReplaceAll(s, "\r", " ")
}

func shortAddr(a string) string {
	if len(a) > 14 {
		return a[:6] + "…" + a[len(a)-4:]
	}
	return a
}

// shortPath turns gno.land/r/g1abc…/vaulta into r/g1abc…xyz/vaulta.
func shortPath(p string) string {
	p = strings.TrimPrefix(p, "gno.land/")
	parts := strings.SplitN(p, "/", 3)
	if len(parts) == 3 {
		return parts[0] + "/" + shortAddr(parts[1]) + "/" + parts[2]
	}
	return p
}

func itoa(n int) string { return strconv.Itoa(n) }
