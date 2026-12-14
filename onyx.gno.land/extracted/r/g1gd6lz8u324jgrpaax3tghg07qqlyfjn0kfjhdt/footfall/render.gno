package footfall

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// base is this realm's gnoweb path, e.g. /r/g1abc/footfall, for links.
var base string

func init() {
	base = "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
}

func backLink() string {
	return "[Back to all realms](" + base + ")\n"
}

// Render serves the gnoweb pages:
//
//	""                      home: what Footfall is and the leaderboard
//	"gno.land/r/ns/name"    one realm: latest numbers and history
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	return renderProject(path)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Footfall\n\n")
	b.WriteString("Product analytics for Gno.land realms, published on-chain.\n\n")
	b.WriteString("Explorers show the whole chain. Footfall answers the questions a realm owner asks: ")
	b.WriteString("how many people use my realm, do they come back, which functions they use, ")
	b.WriteString("and how much of it is real usage rather than my own wallets.\n\n")
	b.WriteString("Every snapshot carries the block range it was computed from, so anyone can rerun the ")
	b.WriteString("open-source collector and check the numbers.\n\n")

	rows := leaderboard()
	b.WriteString("## Registered realms (" + strconv.Itoa(projects.Size()) + ")\n\n")
	if len(rows) == 0 {
		b.WriteString("No realm registered yet. Call `Register` with a realm path to add one.\n\n")
	} else {
		b.WriteString("| Realm | Users | Monthly active | Organic share | Week-1 retention | As of |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, p := range rows {
			link := "[" + shortPath(p.Path) + "](" + base + ":" + p.Path + ")"
			if len(p.Snapshots) == 0 {
				b.WriteString("| " + link + " | waiting for first snapshot | | | | |\n")
				continue
			}
			s := p.Snapshots[len(p.Snapshots)-1]
			b.WriteString("| " + link + " | " + fmtInt(s.Users) + " | " + fmtInt(s.MAU) + " | " +
				fmtPermille(s.OrganicShare) + " | " + fmtPermille(s.RetentionW1) + " | " + s.Date + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Use it\n\n")
	b.WriteString("1. **Register your realm:** call `Register(path)`.\n")
	b.WriteString("2. **Get measured:** the collector publishes a snapshot with `Attest`.\n")
	b.WriteString("3. **Show it:** in your own realm, `footfall.Badge(\"gno.land/r/you/app\")` returns a line like this one:\n\n")
	b.WriteString("> Footfall: **120** users, **48** monthly active, **3,410** calls (2026-12-15, blocks 1,700,000 to 1,860,000)\n\n")
	b.WriteString("Read API for other realms: `Latest(path)`, `History(path, n)`, `Badge(path)`, `IsRegistered(path)`.\n")
	return b.String()
}

func renderProject(path string) string {
	v := projects.Get(path)
	if v == nil {
		return "# Footfall\n\n`" + path + "` is not registered. Call `Register` to add it.\n\n" + backLink()
	}
	p := v.(*Project)
	var b strings.Builder
	b.WriteString("# " + shortPath(p.Path) + "\n\n")
	b.WriteString("`" + p.Path + "` · registered at block " + fmtInt(p.Height) + "\n\n")
	if len(p.Snapshots) == 0 {
		b.WriteString("Waiting for the first snapshot.\n\n" + backLink())
		return b.String()
	}

	s := p.Snapshots[len(p.Snapshots)-1]
	b.WriteString("## Latest (" + s.Date + ")\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString("| Calls | " + fmtInt(s.Calls) + " |\n")
	b.WriteString("| Unique callers | " + fmtInt(s.Users) + " |\n")
	b.WriteString("| Weekly active | " + fmtInt(s.WAU) + " |\n")
	b.WriteString("| Monthly active | " + fmtInt(s.MAU) + " |\n")
	b.WriteString("| Organic callers (not team, not team-funded) | " + fmtInt(s.OrganicUsers) + " |\n")
	b.WriteString("| Organic share of calls | " + fmtPermille(s.OrganicShare) + " |\n")
	b.WriteString("| Week-1 retention | " + fmtPermille(s.RetentionW1) + " |\n")
	b.WriteString("| Busiest wallet's share of calls | " + fmtPermille(s.Top1Share) + " |\n\n")

	if w := warnings(s); w != "" {
		b.WriteString(w + "\n")
	}

	if s.TopFuncs != "" {
		b.WriteString("## Functions (callers)\n\n| Function | Callers |\n|---|---|\n")
		for _, kv := range strings.Split(s.TopFuncs, ",") {
			parts := strings.SplitN(kv, ":", 2)
			if len(parts) == 2 {
				b.WriteString("| `" + parts[0] + "` | " + parts[1] + " |\n")
			}
		}
		b.WriteString("\n")
	}

	b.WriteString("## History\n\n| Date | Blocks | Users | Monthly active | Organic share |\n|---|---|---|---|---|\n")
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		h := p.Snapshots[i]
		b.WriteString("| " + h.Date + " | " + fmtInt(h.FromHeight) + " to " + fmtInt(h.ToHeight) + " | " +
			fmtInt(h.Users) + " | " + fmtInt(h.MAU) + " | " + fmtPermille(h.OrganicShare) + " |\n")
	}
	b.WriteString("\nVerify: rerun the collector with `--from-height " + strconv.FormatInt(s.FromHeight, 10) +
		" --to-height " + strconv.FormatInt(s.ToHeight, 10) + "`")
	if s.Method != "" {
		b.WriteString(" (method: `" + s.Method + "`)")
	}
	b.WriteString(". Attested by `" + s.Attestor.String() + "`.\n\n" + backLink())
	return b.String()
}

// warnings flags numbers that usually mean the usage is not what it looks like.
func warnings(s Snapshot) string {
	var w []string
	if s.Top1Share >= 500 {
		w = append(w, "One wallet makes "+fmtPermille(s.Top1Share)+" of all calls: likely a bot or the team.")
	}
	if s.OrganicShare < 500 && s.Calls > 0 {
		w = append(w, "Most calls come from the team or wallets it funded.")
	}
	if s.Users > 0 && s.Calls/s.Users > 200 {
		w = append(w, "Over 200 calls per caller on average: automated traffic is likely.")
	}
	if len(w) == 0 {
		return ""
	}
	return "**Watch out:** " + strings.Join(w, " ") + "\n"
}

func leaderboard() []*Project {
	var rows []*Project
	projects.Iterate("", "", func(_ string, v any) bool {
		rows = append(rows, v.(*Project))
		return false
	})
	// insertion sort by latest monthly active, highest first (stable)
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && latestMAU(rows[j]) > latestMAU(rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > 50 {
		rows = rows[:50]
	}
	return rows
}

func latestMAU(p *Project) int64 {
	if len(p.Snapshots) == 0 {
		return -1
	}
	return p.Snapshots[len(p.Snapshots)-1].MAU
}

func shortPath(path string) string {
	return strings.TrimPrefix(path, "gno.land")
}

// fmtInt formats 1234567 as 1,234,567.
func fmtInt(n int64) string {
	s := strconv.FormatInt(n, 10)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	var out []byte
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, s[i])
	}
	if neg {
		return "-" + string(out)
	}
	return string(out)
}

// fmtPermille formats 425 as 42.5%.
func fmtPermille(p int64) string {
	return strconv.FormatInt(p/10, 10) + "." + strconv.FormatInt(p%10, 10) + "%"
}
