package footfall

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// base is this realm's gnoweb path, e.g. /r/g1abc/footfall/v2, for links.
var base string

func init() {
	base = "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
}

func backLink() string {
	return "[Back to all realms](" + base + ")\n"
}

const repo = "https://github.com/lavinialencar/footfall"

// Render serves the gnoweb pages:
//
//	""                          home: what Footfall is and the leaderboard
//	"onyx:gno.land/r/ns/name"   one realm: latest numbers, trend, history, disputes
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
	b.WriteString("**Product analytics for Gno.land realms, published on-chain and verifiable.**\n\n")
	b.WriteString("An explorer tells you how busy a realm is. Footfall tells you whether its users are real: ")
	b.WriteString("how many people use it, whether they come back, which functions they use, and how much ")
	b.WriteString("of the traffic is the team's own wallets or bots.\n\n")
	b.WriteString("Every snapshot stores its block range, its method and a SHA-256 hash of its input. ")
	b.WriteString("Anyone can rerun the [open-source collector](" + repo + "), get the same hash, ")
	b.WriteString("and file a `Dispute` here if it does not match.\n\n")

	rows := leaderboard()
	b.WriteString("## Realms by organic monthly active users (" + strconv.Itoa(projects.Size()) + ")\n\n")
	if len(rows) == 0 {
		b.WriteString("No realm measured yet.\n\n")
	} else {
		b.WriteString("| Realm | Network | Monthly active | Organic | Trend | Week-1 retention | Busiest wallet | As of |\n")
		b.WriteString("|---|---|---|---|---|---|---|---|\n")
		for _, p := range rows {
			link := "[" + shortPath(p.Path) + "](" + base + ":" + p.Key() + ")"
			s, ok := latestOf(p)
			if !ok {
				b.WriteString("| " + link + " | " + p.Network + " | waiting for a snapshot | | | | | |\n")
				continue
			}
			b.WriteString("| " + link + " | " + p.Network + " | " + fmtInt(s.MAU) + " | " + fmtCount(s.OrganicMAU) +
				" | " + trend(p) + " | " + fmtRatio(s.RetentionW1) + " | " + fmtPermille(s.Top1Share) +
				warnFlag(s) + " | " + s.Date + " |\n")
		}
		b.WriteString("\nOrganic = not a wallet the realm owner declared as team, and not funded by one. ")
		b.WriteString("n/a = team not declared, or not enough weeks of data yet. ")
		b.WriteString("Counts direct calls to the realm (`MsgCall`).\n\n")
	}

	b.WriteString("## Use it\n\n")
	b.WriteString("1. **Register your realm:** `Register(\"" + HomeNetwork + "\", \"gno.land/r/<your address>/app\")`, from the address that owns the namespace.\n")
	b.WriteString("2. **Declare your team:** `SetTeam(network, path, \"g1...,g1...\")`. Their calls, and calls from wallets they funded, stop counting as organic.\n")
	b.WriteString("3. **Get measured:** the collector attests a snapshot each week.\n")
	b.WriteString("4. **Show it:** in your own realm, `footfall.Badge(\"gno.land/r/you/app\")` returns a live line like:\n\n")
	if ex := example(); ex != "" {
		b.WriteString("> " + ex + "\n\n")
	}
	b.WriteString("Read API: `Latest`, `History`, `Badge`, `BadgeOn`, `Team`, `IsRegistered`, `SnapshotLine`.\n")
	return b.String()
}

// example returns a real badge from the leaderboard leader, if any.
func example() string {
	rows := leaderboard()
	for _, p := range rows {
		if _, ok := latestOf(p); ok {
			return BadgeOn(p.Network, p.Path)
		}
	}
	return ""
}

func renderProject(key string) string {
	v := projects.Get(key)
	if v == nil {
		return "# Footfall\n\n`" + key + "` is not registered. Keys look like `onyx:gno.land/r/ns/name`.\n\n" + backLink()
	}
	p := v.(*Project)
	var b strings.Builder
	b.WriteString("# " + shortPath(p.Path) + "\n\n")
	b.WriteString("`" + p.Path + "` on **" + p.Network + "** · registered at block " + fmtInt(p.Height) + "\n\n")
	if p.Team != "" {
		b.WriteString("Team declared on-chain by `" + p.TeamBy.String() + "`: " + strconv.Itoa(len(strings.Split(p.Team, ","))) + " wallet(s).\n\n")
	} else {
		b.WriteString("Team not declared: organic numbers are n/a unless the namespace is an address.\n\n")
	}
	s, ok := latestOf(p)
	if !ok {
		b.WriteString("Waiting for the first snapshot.\n\n" + backLink())
		return b.String()
	}

	b.WriteString("## Latest (" + s.Date + ")\n\n")
	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString("| Calls | " + fmtInt(s.Calls) + " |\n")
	b.WriteString("| Unique callers | " + fmtInt(s.Users) + " |\n")
	b.WriteString("| Monthly active | " + fmtInt(s.MAU) + " |\n")
	b.WriteString("| Weekly active | " + fmtInt(s.WAU) + " |\n")
	b.WriteString("| Organic monthly active | " + fmtCount(s.OrganicMAU) + " |\n")
	b.WriteString("| Organic share of calls | " + fmtRatio(s.OrganicShare) + " |\n")
	b.WriteString("| Week-1 retention | " + fmtRatio(s.RetentionW1) + " |\n")
	b.WriteString("| Busiest wallet's share of calls | " + fmtPermille(s.Top1Share) + " |\n")
	b.WriteString("| Trend (monthly active vs previous snapshot) | " + trend(p) + " |\n\n")

	if w := warnings(s); w != "" {
		b.WriteString(w + "\n")
	}

	if s.TopFuncs != "" {
		b.WriteString("## Functions\n\n| Function | Calls | Callers |\n|---|---|---|\n")
		for _, kv := range strings.Split(s.TopFuncs, ",") {
			parts := strings.Split(kv, ":")
			if len(parts) == 3 {
				b.WriteString("| `" + parts[0] + "` | " + parts[1] + " | " + parts[2] + " |\n")
			}
		}
		b.WriteString("\n")
	}

	b.WriteString("## History\n\n| Date | Blocks | Monthly active | Organic | Week-1 retention | Disputes |\n|---|---|---|---|---|---|\n")
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		h := p.Snapshots[i]
		date := h.Date
		if h.Revoked {
			date = "~~" + date + "~~ revoked"
		}
		b.WriteString("| " + date + " | " + fmtInt(h.FromHeight) + " to " + fmtInt(h.ToHeight) + " | " +
			fmtInt(h.MAU) + " | " + fmtCount(h.OrganicMAU) + " | " + fmtRatio(h.RetentionW1) + " | " +
			strconv.Itoa(len(h.Disputes)) + " |\n")
	}
	b.WriteString("\n")

	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		for _, d := range p.Snapshots[i].Disputes {
			b.WriteString("**Disputed** (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + d.Reason + "\n\n")
		}
	}

	b.WriteString("## Verify\n\n")
	b.WriteString("Input hash `" + s.DataHash + "`, method `" + s.Method + "`, attested by `" + s.Attestor.String() + "`.\n\n")
	b.WriteString("    python3 collector/footfall.py verify " + p.Path + " --network " + p.Network +
		" --to-height " + strconv.FormatInt(s.ToHeight, 10) + "\n\n")
	b.WriteString("The collector recomputes the snapshot from the public indexer and compares every number and the hash. ")
	b.WriteString("If it does not match, call `Dispute(\"" + p.Network + "\", \"" + p.Path + "\", " +
		strconv.FormatInt(s.ToHeight, 10) + ", \"reason\")`.\n\n" + backLink())
	return b.String()
}

// warnings flags numbers that usually mean the usage is not what it looks like.
func warnings(s Snapshot) string {
	var w []string
	if s.Top1Share >= 500 {
		w = append(w, "One wallet makes "+fmtPermille(s.Top1Share)+" of all calls.")
	}
	if s.OrganicShare != NA && s.OrganicShare < 500 && s.Calls > 0 {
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

func warnFlag(s Snapshot) string {
	if warnings(s) != "" {
		return " ⚠"
	}
	return ""
}

// trend compares the latest monthly active users with the previous snapshot.
func trend(p *Project) string {
	var live []Snapshot
	for _, s := range p.Snapshots {
		if !s.Revoked {
			live = append(live, s)
		}
	}
	if len(live) < 2 {
		return "new"
	}
	a, b := live[len(live)-2].MAU, live[len(live)-1].MAU
	switch {
	case b > a:
		return "▲ +" + fmtInt(b-a)
	case b < a:
		return "▼ " + fmtInt(b-a)
	}
	return "="
}

// leaderboard returns up to 50 projects, by organic monthly active users
// (monthly active when organic is n/a), highest first. Registration is
// limited to attestors and namespace owners, and capped, so this stays small.
func leaderboard() []*Project {
	var rows []*Project
	projects.Iterate("", "", func(_ string, v any) bool {
		rows = append(rows, v.(*Project))
		return false
	})
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rank(rows[j]) > rank(rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > 50 {
		rows = rows[:50]
	}
	return rows
}

func rank(p *Project) int64 {
	s, ok := latestOf(p)
	if !ok {
		return -1
	}
	if s.OrganicMAU != NA {
		return s.OrganicMAU
	}
	return s.MAU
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

func fmtCount(n int64) string {
	if n == NA {
		return "n/a"
	}
	return fmtInt(n)
}

// fmtPermille formats 425 as 42.5%.
func fmtPermille(p int64) string {
	return strconv.FormatInt(p/10, 10) + "." + strconv.FormatInt(p%10, 10) + "%"
}

func fmtRatio(p int64) string {
	if p == NA {
		return "n/a"
	}
	return fmtPermille(p)
}
