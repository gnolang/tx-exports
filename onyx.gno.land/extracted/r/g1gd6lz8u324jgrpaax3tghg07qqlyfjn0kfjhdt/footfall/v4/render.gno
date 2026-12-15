package footfall

import (
	"strconv"
	"strings"
)

// base is this realm's gnoweb path, for links.
const base = "/r/" + string(Admin) + "/footfall/v4"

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

	measured, self, unknown := leaderboard()
	b.WriteString("Counts direct calls to the realm (`MsgCall`). " + strconv.Itoa(projects.Size()) + " realms registered.\n\n")
	b.WriteString("## Ranked by organic monthly active users\n\n")
	b.WriteString("Organic = not the team, and not a wallet the team funded. The team is declared on-chain, ")
	b.WriteString("or is the namespace owner for `gno.land/r/g1...` realms.\n\n")
	table(&b, measured, "No realm with a known team yet.")
	b.WriteString("## Team not declared\n\n")
	b.WriteString("Organic numbers need a declared team, so these are ranked by all monthly active users. ")
	b.WriteString("The owner can fix that with one `SetTeam` call.\n\n")
	table(&b, unknown, "None.")
	b.WriteString("## Self-reported\n\n")
	b.WriteString("Published by the realm's own owner. Never ranked against attested numbers; ")
	b.WriteString("check them with `verify` and see the confirmations column.\n\n")
	table(&b, self, "None yet.")
	b.WriteString("Flags: ⚠ a warning on the realm's page, ⚑ disputes, ✓ confirmations by wallets outside the team, ")
	b.WriteString("self = published by the realm's own owner.\n\n")

	b.WriteString("## Use it\n\n")
	b.WriteString("1. **Register your realm:** `Register(\"" + HomeNetwork + "\", \"gno.land/r/<your address>/app\")`, from the address that owns the namespace.\n")
	b.WriteString("2. **Declare your team:** `SetTeam(network, path, \"g1...,g1...\")`. Their calls, and calls from wallets they funded, stop counting as organic.\n")
	b.WriteString("3. **Get measured:** run `python3 footfall.py attest gno.land/r/<you>/app`. It prints the `Attest` call; ")
	b.WriteString("sign it from the namespace address and the snapshot appears here, marked self. No attestor needed.\n")
	b.WriteString("4. **Check it:** anyone can recompute a snapshot with `footfall.py verify`, then `Confirm` it on-chain or `Dispute` it.\n")
	b.WriteString("5. **Show it:** in your own realm, `footfall.Badge(\"gno.land/r/you/app\")` returns a live line like:\n\n")
	if ex := example(measured, unknown); ex != "" {
		b.WriteString("> " + ex + "\n\n")
	}
	b.WriteString("Read API: `Latest`, `History`, `MAUs`, `Badge`, `BadgeOn`, `Team`, `IsRegistered`, `SnapshotLine`, `SnapshotMethod`, `SnapshotTeam`.\n")
	return b.String()
}

func table(b *strings.Builder, rows []*Project, empty string) {
	if len(rows) == 0 {
		b.WriteString(empty + "\n\n")
		return
	}
	b.WriteString("| Realm | Network | Monthly active | Organic | Trend | Week-1 retention | Busiest wallet | Flags | As of |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|---|\n")
	for _, p := range rows {
		link := "[" + shortPath(p.Path) + "](" + base + ":" + p.Key() + ")"
		s, ok := latestOf(p)
		if !ok {
			b.WriteString("| " + link + " | " + p.Network + " | waiting for a snapshot | | | | | | |\n")
			continue
		}
		b.WriteString("| " + link + " | " + p.Network + " | " + fmtInt(s.MAU) + " | " + fmtCount(s.OrganicMAU) +
			" | " + trend(p) + " | " + fmtRatio(s.RetentionW1) + " | " + fmtPermille(s.Top1Share) +
			" |" + warnFlag(s) + " | " + s.Date + " |\n")
	}
	b.WriteString("\n")
}

// example returns a real badge, preferring a realm with organic numbers.
func example(measured, unknown []*Project) string {
	for _, rows := range [][]*Project{measured, unknown} {
		for _, p := range rows {
			if _, ok := latestOf(p); ok {
				return BadgeOn(p.Network, p.Path)
			}
		}
	}
	return ""
}

func renderProject(key string) string {
	v := projects.Get(key)
	if v == nil {
		if !safeText(key) || len(key) > 220 {
			key = "this key"
		}
		return "# Footfall\n\n`" + key + "` is not registered. Keys look like `onyx:gno.land/r/ns/name`.\n\n" + backLink()
	}
	p := v.(*Project)
	var b strings.Builder
	b.WriteString("# " + shortPath(p.Path) + "\n\n")
	b.WriteString("`" + p.Path + "` on **" + p.Network + "**, registered at block " + fmtInt(p.Height) + "\n\n")
	if p.Team != "" {
		b.WriteString("Team declared on-chain by `" + p.TeamBy.String() + "`: " + strconv.Itoa(len(strings.Split(p.Team, ","))) + " wallet(s).\n\n")
	} else if ns := namespaceAddress(p.Path); ns != "" {
		b.WriteString("No team declared: the namespace owner `" + ns.String() + "` counts as the team.\n\n")
	} else {
		b.WriteString("Team not declared, so organic numbers are n/a. The owner can declare it with `SetTeam`.\n\n")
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
	b.WriteString("| Trend (monthly active vs previous snapshot) | " + trend(p) + " |\n")
	b.WriteString("| Confirmations (outside the team) | " + strconv.Itoa(len(s.Confirmed)) + " |\n\n")
	milestones(&b, p, s)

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

	b.WriteString("## History\n\n| Date | Blocks | Monthly active | Organic | Week-1 retention | Confirmed | Disputes |\n|---|---|---|---|---|---|---|\n")
	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		h := p.Snapshots[i]
		date := h.Date
		if h.Revoked {
			date = "~~" + date + "~~ revoked"
		}
		b.WriteString("| " + date + " | " + fmtInt(h.FromHeight) + " to " + fmtInt(h.ToHeight) + " | " +
			fmtInt(h.MAU) + " | " + fmtCount(h.OrganicMAU) + " | " + fmtRatio(h.RetentionW1) + " | " +
			strconv.Itoa(len(h.Confirmed)) + " | " + strconv.Itoa(len(h.Disputes)) + " |\n")
	}
	b.WriteString("\n")

	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		for _, d := range p.Snapshots[i].Disputes {
			b.WriteString("**Disputed** (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + d.Reason + "\n\n")
		}
	}

	b.WriteString("## Verify\n\n")
	b.WriteString("Input hash `" + s.DataHash + "`, method `" + s.Method + "`, attested by `" + s.Attestor.String() + "`")
	if s.SelfReported {
		b.WriteString(", the realm's own namespace owner (self-reported)")
	}
	b.WriteString(".\n\n")
	b.WriteString("    python3 collector/footfall.py verify " + p.Path + " --network " + p.Network +
		" --to-height " + strconv.FormatInt(s.ToHeight, 10) + "\n\n")
	b.WriteString("The collector recomputes the snapshot from the public indexer and compares every number and the hash. ")
	b.WriteString("If it matches, co-sign it with `Confirm(\"" + p.Network + "\", \"" + p.Path + "\", " +
		strconv.FormatInt(s.ToHeight, 10) + ", \"" + s.DataHash + "\")`. ")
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
	f := ""
	if warnings(s) != "" {
		f += " ⚠"
	}
	if len(s.Disputes) > 0 {
		f += " ⚑ " + strconv.Itoa(len(s.Disputes))
	}
	if len(s.Confirmed) > 0 {
		f += " ✓ " + strconv.Itoa(len(s.Confirmed))
	}
	if s.SelfReported {
		f += " self"
	}
	return f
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

// leaderboard splits the projects in two lists of up to 50 each: realms with
// organic numbers, by organic monthly active users, and realms whose team is
// unknown, by monthly active users. Not declaring a team never ranks a realm
// above one that did. Registration is capped, so this stays small.
func leaderboard() (measured, self, unknown []*Project) {
	projects.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Project)
		if s, ok := latestOf(p); ok && s.SelfReported {
			self = append(self, p)
		} else if ok && s.OrganicMAU != NA {
			measured = append(measured, p)
		} else {
			unknown = append(unknown, p)
		}
		return false
	})
	return top(measured, true), top(self, false), top(unknown, false)
}

func top(rows []*Project, organic bool) []*Project {
	// rank each project once, then sort; latestOf walks the history
	ranks := make([]int64, len(rows))
	for i, p := range rows {
		ranks[i] = rank(p, organic)
	}
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && ranks[j] > ranks[j-1]; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
			ranks[j], ranks[j-1] = ranks[j-1], ranks[j]
		}
	}
	if len(rows) > 50 {
		rows = rows[:50]
	}
	return rows
}

func rank(p *Project, organic bool) int64 {
	s, ok := latestOf(p)
	if !ok {
		return -1
	}
	if organic {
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

// milestones checks the latest snapshot against the usage thresholds of the
// Gnome Tavern Builder Retention Prize (months 3 and 6). Team wallets do not count
// there, so organic numbers are used whenever the team is known.
func milestones(b *strings.Builder, p *Project, s Snapshot) {
	users, mau, calls, basis := s.Users, s.MAU, s.Calls, "all wallets: the team is not known, so these can include it"
	if s.OrganicUsers != NA {
		users, mau, calls, basis = s.OrganicUsers, s.OrganicMAU, s.Calls*s.OrganicShare/1000, "organic only: team wallets and wallets they funded are left out"
	}
	b.WriteString("## Milestone check: Gnome Tavern Builder Retention Prize\n\n")
	b.WriteString("Latest snapshot, " + basis + ". Unique addresses and calls are counted within the snapshot's range.\n\n")
	b.WriteString("| Requirement | This realm | Month 3 | Month 6 |\n|---|---|---|---|\n")
	onMain := "no"
	if p.Network == "mainnet" {
		onMain = "yes"
	}
	b.WriteString("| Runs on mainnet | " + onMain + " | " + mark(p.Network == "mainnet") + " | " + mark(p.Network == "mainnet") + " |\n")
	row := func(name string, v, m3, m6 int64) {
		b.WriteString("| " + name + " | " + fmtInt(v) + " | " + mark(v >= m3) + " " + fmtInt(m3) + " | " + mark(v >= m6) + " " + fmtInt(m6) + " |\n")
	}
	row("Unique addresses", users, 50, 100)
	row("Transactions calling the realm directly", calls, 500, 1500)
	row("Monthly active addresses", mau, 20, 50)
	b.WriteString("\n")
}

func mark(ok bool) string {
	if ok {
		return "met"
	}
	return "not yet"
}
