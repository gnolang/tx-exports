package footfall

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// base is this realm's gnoweb path, for links.
const base = "/r/" + string(Admin) + "/footfall/v5"

// here names this realm for action links, so a link stays right when the page
// is rendered from inside another realm (Badge, for example).
const here = txlink.Realm("gno.land" + base)

// text makes a value written by a user inert in markdown: no links, no
// emphasis, no strikethrough. Input is already limited by safeText.
func text(s string) string { return sanitize.InlineText(s) }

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
	b.WriteString("How many wallets use each realm, whether they come back, and how much of it is the team's own wallets. ")
	b.WriteString(strconv.Itoa(projects.Size()) + " realms, every number checkable.\n\n")

	measured, self, unknown, waiting := leaderboard()
	b.WriteString("## Ranked by organic monthly active users\n\n")
	b.WriteString("Organic = not the team, and not a wallet the team funded.\n\n")
	table(&b, measured, "No realm with a known team yet.")
	b.WriteString("## Team not declared\n\n")
	b.WriteString("Organic numbers need a declared team, so these are ranked by all monthly active users. ")
	b.WriteString("A realm can declare its own team with one `SetTeam` call from its own code; an attestor can also record a team its builders publish.\n\n")
	table(&b, unknown, "None.")
	b.WriteString("## Self-reported\n\n")
	b.WriteString("Published by the realm's own owner. Never ranked against attested numbers; ")
	b.WriteString("check them with `verify` and see the confirmations column.\n\n")
	table(&b, self, "None yet.")
	if waiting > 0 {
		b.WriteString(strconv.Itoa(waiting) + " more registered realm(s) are waiting for a first snapshot; each has its own page.\n\n")
	}
	b.WriteString("Trend: monthly active users over the last snapshots. Flags: ⚠ a warning on the realm's page, ⚑ open disputes, ")
	b.WriteString("✓ confirmations by wallets outside the team, +N more attestors published the identical numbers, ")
	b.WriteString("self = published by the realm's own owner. Counts direct calls (`MsgCall`).\n\n")

	b.WriteString("## How the numbers are checked\n\n")
	b.WriteString("Every snapshot stores its block range, the team it used and a SHA-256 hash of its exact input. ")
	b.WriteString("Anyone can rerun the [open-source collector](" + repo + ") and get the same hash. ")
	b.WriteString("A second attestor that gets the same numbers co-signs the snapshot; anyone else can `Confirm` it ")
	b.WriteString("or `Dispute` it, on the realm's page.\n\n")

	b.WriteString("## Use it\n\n")
	b.WriteString("1. **Register your realm:** `Register(\"" + HomeNetwork + "\", \"gno.land/r/<your address>/app\")`, from the address that owns the namespace, or from the realm's own code (any namespace, named ones too).\n")
	b.WriteString("   [Register from your wallet](" + here.Call("Register", "network", HomeNetwork) + ")\n")
	b.WriteString("2. **Declare your team:** `SetTeam(network, path, \"g1...,g1...\")`. Their calls, and calls from wallets they funded, stop counting as organic.\n")
	b.WriteString("   [Declare it from your wallet](" + here.Call("SetTeam", "network", HomeNetwork) + ")\n")
	b.WriteString("3. **Get measured:** run `python3 collector/footfall.py attest gno.land/r/<you>/app --network " + HomeNetwork + " --registry " + HomeNetwork + "`. It prints the `Attest` call; ")
	b.WriteString("sign it from the namespace address and the snapshot appears here, marked self. No attestor needed.\n")
	b.WriteString("4. **Check it:** anyone can recompute a snapshot with `footfall.py verify`, then `Confirm` it on-chain or `Dispute` it.\n")
	b.WriteString("5. **Show it:** in your own realm, `footfall.Badge(\"gno.land/r/you/app\")` returns a live line like:\n\n")
	if ex := example(measured, unknown); ex != "" {
		b.WriteString("> " + ex + "\n\n")
	}
	b.WriteString("Read API: `Latest`, `History`, `MAUs`, `Badge`, `BadgeOn`, `Team`, `IsRegistered`, `IsEligible`, `OrganicSummary`, ")
	b.WriteString("`SnapshotLine`, `SnapshotMethod`, `SnapshotTeam`, `SnapshotRoot`, `ProveCounted`, `OwnerSlots`. ")
	b.WriteString("To pay builders only what Footfall backs, see the grants realm: it calls `IsEligible` before every payment.\n")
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
		s, _ := latestOf(p) // leaderboard only lists realms with a snapshot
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
	if p.Hidden != "" {
		b.WriteString("Hidden from the leaderboard by the admin: " + text(p.Hidden) + "\n\n")
	}
	if p.Team != "" {
		b.WriteString("Team declared on-chain by `" + p.TeamBy.String() + "`: " + strconv.Itoa(len(strings.Split(p.Team, ","))) + " wallet(s).\n\n")
	} else if ns := namespaceAddress(p.Path); ns != "" {
		b.WriteString("No team declared: the namespace owner `" + ns.String() + "` counts as the team.\n\n")
	} else {
		b.WriteString("Team not declared, so organic numbers are n/a. The realm can declare it from its own code with `SetTeam`, or an attestor can record the team its builders publish.\n\n")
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
	b.WriteString("| Trend (monthly active, last snapshots) | " + trend(p) + " |\n")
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
			strconv.Itoa(len(h.Confirmed)) + " | " + strconv.Itoa(activeDisputes(h)) + " |\n")
	}
	b.WriteString("\n")

	for i := len(p.Snapshots) - 1; i >= 0; i-- {
		for _, d := range p.Snapshots[i].Disputes {
			if d.Dismissed {
				b.WriteString("~~Disputed~~ (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + text(d.Reason) +
					". Dismissed by the admin: " + text(d.DismissReason) + "\n\n")
				continue
			}
			if d.Proven {
				b.WriteString("**Disputed, proven on-chain** (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + text(d.Reason) + "\n\n")
				continue
			}
			if d.ByAttestor {
				b.WriteString("**Disputed by an attestor** (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + text(d.Reason) +
					". Blocks payouts until the admin dismisses it.\n\n")
				continue
			}
			b.WriteString("**Disputed** (" + p.Snapshots[i].Date + ") by `" + d.By.String() + "`: " + text(d.Reason) +
				". Shown here; an attestor checks it.\n\n")
		}
	}

	for _, x := range p.Suspended {
		b.WriteString("**Attestor suspended** at block " + fmtInt(x.Height) + ": `" + x.Attestor.String() +
			"` signed the snapshot ending at block " + fmtInt(x.ToHeight) + ", where a proof found a team wallet counted as organic. " +
			"It cannot publish snapshots of this realm")
		if x.Lifted {
			b.WriteString(" until block " + fmtInt(x.LiftedAt) + ", when the admin reinstated it: " + text(x.LiftedReason) + "\n\n")
		} else {
			b.WriteString(" until the admin revokes that snapshot and reinstates it.\n\n")
		}
	}

	b.WriteString("## Verify\n\n")
	b.WriteString("Input hash `" + s.DataHash + "`, method `" + s.Method + "`, attested by `" + s.Attestor.String() + "`")
	for _, a := range s.CoAttestors {
		b.WriteString(", co-attested by `" + a.String() + "`")
	}
	if s.SelfReported {
		b.WriteString(", the realm's own namespace owner (self-reported)")
	}
	b.WriteString(".\n\n")
	if s.WalletsRoot != "" {
		b.WriteString("Wallets root `" + s.WalletsRoot + "`: the organic monthly-active wallets this snapshot counted. " +
			"`ProveCounted` checks a wallet against it here, and `ChallengeTeamWallet` disputes the snapshot on its own " +
			"if a team wallet is in the set.\n\n")
	}
	b.WriteString("    python3 collector/footfall.py verify " + p.Path + " --network " + p.Network +
		" --registry " + HomeNetwork + " --to-height " + strconv.FormatInt(s.ToHeight, 10) + "\n\n")
	b.WriteString("The collector recomputes the snapshot from the public indexer and compares every number and the hash. ")
	b.WriteString("If it prints `MATCH`, it also prints a `Confirm` call with the hash it computed; signing it ")
	b.WriteString("puts your statement on this page. A confirmation is a public, signed claim, not a proof. ")
	b.WriteString("If it does not match, call `Dispute(\"" + p.Network + "\", \"" + p.Path + "\", " +
		strconv.FormatInt(s.ToHeight, 10) + ", \"reason\")`.\n\n")
	to := strconv.FormatInt(s.ToHeight, 10)
	b.WriteString("From a wallet in gnoweb: [Confirm this snapshot](" +
		here.Call("Confirm", "network", p.Network, "path", p.Path, "toHeight", to) +
		") (paste the hash `verify` printed) or [Dispute it](" +
		here.Call("Dispute", "network", p.Network, "path", p.Path, "toHeight", to) + ").\n\n" + backLink())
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
	if n := activeDisputes(s); n > 0 {
		f += " ⚑ " + strconv.Itoa(n)
	}
	if len(s.Confirmed) > 0 {
		f += " ✓ " + strconv.Itoa(len(s.Confirmed))
	}
	if n := len(s.CoAttestors); n > 0 {
		f += " +" + strconv.Itoa(n)
	}
	if s.SelfReported {
		f += " self"
	}
	return f
}

// trend draws monthly active users over the last 8 live snapshots, then the
// change since the previous one.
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
	if len(live) > 8 {
		live = live[len(live)-8:]
	}
	bars := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	lo, hi := live[0].MAU, live[0].MAU
	for _, s := range live {
		if s.MAU < lo {
			lo = s.MAU
		}
		if s.MAU > hi {
			hi = s.MAU
		}
	}
	line := ""
	for _, s := range live {
		i := 0
		if hi > lo {
			i = int((s.MAU - lo) * 7 / (hi - lo))
		}
		line += bars[i]
	}
	a, b := live[len(live)-2].MAU, live[len(live)-1].MAU
	switch {
	case b > a:
		return line + " ▲ +" + fmtInt(b-a)
	case b < a:
		return line + " ▼ " + fmtInt(b-a)
	}
	return line + " ="
}

// topN is how many realms each leaderboard table shows.
const topN = 25

// leaderboard splits the visible projects in three tables of up to topN each:
// attested realms with organic numbers, by organic monthly active users;
// self-reported realms; and realms whose team is unknown, by monthly active
// users. Not declaring a team never ranks a realm above one that did, and
// self-reported numbers are never ranked against attested ones. Realms with
// no snapshot yet are only counted. Each table keeps a bounded top list as it
// walks the registry once, so the page costs one pass, not a full sort.
func leaderboard() (measured, self, unknown []*Project, waiting int) {
	var tm, ts, tu ranked
	projects.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Project)
		if p.Hidden != "" {
			return false
		}
		s, ok := latestOf(p)
		switch {
		case !ok:
			waiting++
		case s.SelfReported && len(s.CoAttestors) == 0:
			ts.add(p, s.MAU)
		case s.OrganicMAU != NA:
			tm.add(p, s.OrganicMAU)
		default:
			tu.add(p, s.MAU)
		}
		return false
	})
	return tm.rows, ts.rows, tu.rows, waiting
}

// ranked keeps the topN projects by rank, highest first; ties keep
// registry order.
type ranked struct {
	rows  []*Project
	ranks []int64
}

func (r *ranked) add(p *Project, rank int64) {
	if len(r.rows) == topN && rank <= r.ranks[topN-1] {
		return
	}
	i := len(r.rows)
	for i > 0 && r.ranks[i-1] < rank {
		i--
	}
	if len(r.rows) < topN {
		r.rows = append(r.rows, nil)
		r.ranks = append(r.ranks, 0)
	}
	copy(r.rows[i+1:], r.rows[i:len(r.rows)-1])
	copy(r.ranks[i+1:], r.ranks[i:len(r.ranks)-1])
	r.rows[i], r.ranks[i] = p, rank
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
	b.WriteString("Latest snapshot, " + basis + ". Unique addresses and calls are counted within the snapshot's range; ")
	b.WriteString("the prize counts transactions, and one transaction can carry several calls.\n\n")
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
	row("Direct calls to the realm", calls, 500, 1500)
	row("Monthly active addresses", mau, 20, 50)
	b.WriteString("\n")
}

func mark(ok bool) string {
	if ok {
		return "met"
	}
	return "not yet"
}
