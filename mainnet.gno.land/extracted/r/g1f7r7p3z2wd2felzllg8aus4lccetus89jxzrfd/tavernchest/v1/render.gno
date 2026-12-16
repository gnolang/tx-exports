package tavernchest

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb pages:
//
//	""                 home: open and finished competitions
//	c/<id>             one competition and its leaderboard
//	c/<id>/e/<n>       one entry with every judge's scores and reasons
//	c/<id>/j/<addr>    one judge's scorecard
//	c/<id>/audit       the pool: locked, paid, owed, reclaimable
//	guide              how it works, with gnokey commands
func Render(path string) string {
	out := render(path)
	// Make the page's own links absolute so they work from any gnoweb URL.
	web := strings.TrimPrefix(selfPkgPath, "gno.land")
	out = strings.ReplaceAll(out, "](:)", "]("+web+")")
	return strings.ReplaceAll(out, "](:", "]("+web+":")
}

func render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 1 && parts[0] == "guide":
		return renderGuide()
	case len(parts) >= 2 && parts[0] == "c":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return notFound()
		}
		v := competitions.Get(idKey(id))
		if v == nil {
			return notFound()
		}
		c := v.(*Competition)
		switch {
		case len(parts) == 2:
			return renderCompetition(c)
		case len(parts) == 3 && parts[2] == "audit":
			return renderAudit(c)
		case len(parts) == 4 && parts[2] == "e":
			n, err := strconv.Atoi(parts[3])
			if err != nil || n < 1 || n > len(c.Entries) {
				return notFound()
			}
			return renderEntry(c, c.Entries[n-1])
		case len(parts) == 4 && parts[2] == "j":
			a := address(parts[3])
			if !c.isJudge(a) {
				return notFound()
			}
			return renderScorecard(c, a)
		}
	}
	return notFound()
}

const notice = "\n---\n\n*Tavern Chest is an unofficial community project. Amounts are in GNOT (1 GNOT = 1,000,000 ugnot). Heights are block heights.*\n"

func notFound() string {
	return "# Not found\n\n[Back to Tavern Chest](:)\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tavern Chest\n\n")
	b.WriteString("Judged prize competitions with the money locked in public. The organiser locks the whole prize pool up front, a named judge panel scores every entry with public reasons, and the payout follows the ranking. No one can move the pool outside the rules after the lock.\n\n")
	ok, bal, owed := Solvency()
	b.WriteString(ufmt.Sprintf("- **Locked so far:** %s\n- **Paid to winners:** %s\n- **Returned to organisers:** %s\n- **Held now:** %s, owed %s (%s)\n- **Current block:** %d\n\n",
		gnot(totalLocked), gnot(totalPaid), gnot(totalBack), gnot(bal), gnot(owed), solventWord(ok), runtime.ChainHeight()))
	b.WriteString(ufmt.Sprintf("[Create a competition](%s) · [How it works](:guide)\n\n", txlink.NewLink("CreateCompetition").URL()))

	if competitions.Size() == 0 {
		b.WriteString("No competitions yet.\n")
		return b.String() + notice
	}
	b.WriteString("| # | Competition | Phase | Entries | Prize pool | Paid |\n|---|---|---|---|---|---|\n")
	competitions.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Competition)
		b.WriteString(ufmt.Sprintf("| %d | [%s](:c/%d) | %s | %d | %s | %s |\n",
			c.ID, sanitize.TableCell(c.Title), c.ID, c.Phase(), len(c.Entries), gnot(c.Locked), gnot(c.Paid)))
		return false
	})
	return b.String() + notice
}

func renderCompetition(c *Competition) string {
	var b strings.Builder
	id := strconv.Itoa(c.ID)
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(c.Title)))
	b.WriteString(ufmt.Sprintf("**Phase:** %s · **Prize pool:** %s locked at block %d · [Pool audit](:c/%d/audit) · [All competitions](:)\n\n",
		c.Phase(), gnot(c.Locked), c.CreatedAt, c.ID))
	b.WriteString(ufmt.Sprintf("Organiser: `%s`\n\n", c.Organiser))

	b.WriteString("## Rubric\n\nEach judge scores each criterion from 0 to 10.\n\n| Criterion | Weight |\n|---|---|\n")
	for _, cr := range c.Rubric {
		b.WriteString(ufmt.Sprintf("| %s | %d%% |\n", sanitize.TableCell(cr.Name), cr.Weight))
	}

	b.WriteString("\n## Judges\n\n")
	for _, j := range c.Judges {
		b.WriteString(ufmt.Sprintf("- [`%s`](:c/%d/j/%s)\n", j, c.ID, j))
	}

	b.WriteString("\n## Prizes\n\n| Rank | Prize | Paid as |\n|---|---|---|\n")
	for i, p := range c.Prizes {
		up, c1, c2 := chest.Split(p, c.TrancheWindow > 0)
		how := "all upfront"
		if c.TrancheWindow > 0 {
			how = ufmt.Sprintf("%s upfront, %s at checkpoint 1, %s at checkpoint 2", gnot(up), gnot(c1), gnot(c2))
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s |\n", i+1, gnot(p), how))
	}

	b.WriteString("\n## Deadlines\n\n")
	b.WriteString(ufmt.Sprintf("- **Submissions close:** block %d\n- **Commits close:** block %d\n- **Reveals close:** block %d\n- **Claims close:** block %d\n",
		c.SubmitBy, c.CommitBy, c.RevealBy, c.ClaimBy))
	if c.TrancheWindow > 0 {
		b.WriteString(ufmt.Sprintf("- **Checkpoint 1:** blocks %d to %d\n- **Checkpoint 2:** blocks %d to %d\n",
			c.checkpointOpen(1)+1, c.checkpointClose(1), c.checkpointOpen(2)+1, c.checkpointClose(2)))
	}
	b.WriteString(ufmt.Sprintf("- **Now:** block %d\n", runtime.ChainHeight()))

	b.WriteString("\n## Actions\n\n")
	now := runtime.ChainHeight()
	if now <= c.SubmitBy {
		b.WriteString(ufmt.Sprintf("- [Submit an entry](%s)\n", txlink.NewLink("Submit").AddArgs("competition", id).URL()))
	}
	if now > c.RevealBy && !c.Finalized {
		b.WriteString(ufmt.Sprintf("- [Finalize the ranking](%s), open to anyone\n", txlink.NewLink("Finalize").AddArgs("competition", id).URL()))
	}
	if c.Finalized && now <= c.ClaimBy {
		b.WriteString(ufmt.Sprintf("- Winners: [claim your prize](%s) (enter your rank)\n", txlink.NewLink("Claim").AddArgs("competition", id).URL()))
	}
	if now > c.ClaimBy {
		b.WriteString(ufmt.Sprintf("- Organiser: [reclaim what can no longer be paid](%s)\n", txlink.NewLink("Reclaim").AddArgs("competition", id).URL()))
	}

	if c.Finalized {
		b.WriteString("\n## Leaderboard\n\nScores are each entry's mean adjusted score, after judge normalisation.\n\n")
		b.WriteString("| Rank | Entry | Score | Judges | Prize |\n|---|---|---|---|---|\n")
		for _, r := range c.Results {
			e := c.Entries[r.Entry-1]
			rank := "unranked"
			if r.Ranked {
				rank = strconv.Itoa(r.Rank)
			}
			prize := "-"
			if p := c.prizeForEntry(r.Entry); p > 0 {
				prize = gnot(p)
			}
			b.WriteString(ufmt.Sprintf("| %s | [%s](:c/%d/e/%d) | %s | %d | %s |\n",
				rank, sanitize.TableCell(e.Title), c.ID, e.ID, chest.FormatScore(r.Score), r.Judges, prize))
		}
	} else {
		b.WriteString(ufmt.Sprintf("\n## Entries (%d)\n\n", len(c.Entries)))
		if len(c.Entries) == 0 {
			b.WriteString("No entries yet.\n")
		} else {
			b.WriteString("| # | Entry | Submitted by | Scores revealed |\n|---|---|---|---|\n")
			for _, e := range c.Entries {
				n := 0
				for _, j := range c.Judges {
					if c.reveals.Has(sheetKey(j, e.ID)) {
						n++
					}
				}
				b.WriteString(ufmt.Sprintf("| %d | [%s](:c/%d/e/%d) | `%s` | %d of %d |\n",
					e.ID, sanitize.TableCell(e.Title), c.ID, e.ID, e.Submitter, n, len(c.Judges)))
			}
		}
	}
	return b.String() + notice
}

func renderEntry(c *Competition, e *Entry) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", sanitize.InlineText(e.Title)))
	b.WriteString(ufmt.Sprintf("Entry %d in [%s](:c/%d), submitted by `%s` at block %d.\n\n",
		e.ID, sanitize.InlineText(c.Title), c.ID, e.Submitter, e.Height))
	if u := sanitize.URL(e.Repo); u != "" {
		b.WriteString(ufmt.Sprintf("- **Repo:** [%s](%s)\n", sanitize.InlineText(e.Repo), u))
	}
	if e.RealmPath != "" {
		b.WriteString(ufmt.Sprintf("- **Realm:** `%s`\n", e.RealmPath))
	}
	if c.Finalized {
		for _, r := range c.Results {
			if r.Entry != e.ID {
				continue
			}
			rank := "unranked (fewer than 2 judges counted)"
			if r.Ranked {
				rank = strconv.Itoa(r.Rank)
			}
			b.WriteString(ufmt.Sprintf("- **Final score:** %s · **Rank:** %s\n", chest.FormatScore(r.Score), rank))
		}
	}

	b.WriteString("\n## Judges\n\n")
	if c.Finalized {
		b.WriteString("Raw is the judge's weighted score. Adjusted = raw - judge mean + mean of all judge means, kept between 0 and 100.\n\n")
	}
	b.WriteString("| Judge | Status | Scores | Raw | Offset | Adjusted | Reason |\n|---|---|---|---|---|---|---|\n")
	for _, j := range c.Judges {
		status, rv := c.sheetStatus(sheetKey(j, e.ID))
		scores, raw, off, adj, reason := "-", "-", "-", "-", "-"
		if rv != nil {
			parts := make([]string, len(rv.Scores))
			for i, s := range rv.Scores {
				parts[i] = strconv.Itoa(s)
			}
			scores = strings.Join(parts, " / ")
			raw = chest.FormatScore(rv.Raw)
			reason = sanitize.TableCell(rv.Reason)
			if c.Finalized && rv.Counted {
				off = chest.FormatScore(c.offsetOf(j))
				adj = chest.FormatScore(rv.Adjusted)
			}
		} else if status == "committed" {
			scores = "hidden until reveal"
		}
		b.WriteString(ufmt.Sprintf("| [`%s`](:c/%d/j/%s) | %s | %s | %s | %s | %s | %s |\n",
			shortAddr(j), c.ID, j, status, scores, raw, off, adj, reason))
	}
	b.WriteString("\nScores are listed in rubric order: ")
	names := make([]string, len(c.Rubric))
	for i, cr := range c.Rubric {
		names[i] = sanitize.InlineText(cr.Name)
	}
	b.WriteString(strings.Join(names, " / ") + ".\n")

	now := runtime.ChainHeight()
	id, n := strconv.Itoa(c.ID), strconv.Itoa(e.ID)
	b.WriteString("\n## Judge actions\n\n")
	switch {
	case now <= c.CommitBy:
		b.WriteString(ufmt.Sprintf("- [Commit scores](%s) (compute the hash first, see the [guide](:guide))\n",
			txlink.NewLink("CommitScores").AddArgs("competition", id, "entry", n).URL()))
		b.WriteString(ufmt.Sprintf("- [Declare a conflict](%s) and step aside from this entry\n",
			txlink.NewLink("DeclareConflict").AddArgs("competition", id, "entry", n).URL()))
	case now <= c.RevealBy:
		b.WriteString(ufmt.Sprintf("- [Reveal scores](%s)\n",
			txlink.NewLink("RevealScores").AddArgs("competition", id, "entry", n).URL()))
	default:
		b.WriteString("Judging is over for this competition.\n")
	}
	return b.String() + notice
}

func renderScorecard(c *Competition, j address) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Judge scorecard\n\n`%s` on [%s](:c/%d)\n\n", j, sanitize.InlineText(c.Title), c.ID))
	revealed, missed, recused := 0, 0, 0
	for _, e := range c.Entries {
		switch s, _ := c.sheetStatus(sheetKey(j, e.ID)); s {
		case "revealed":
			revealed++
		case "missed":
			missed++
		case "recused":
			recused++
		}
	}
	b.WriteString(ufmt.Sprintf("- **Revealed:** %d · **Missed reveals:** %d · **Recused:** %d\n", revealed, missed, recused))
	if c.Finalized {
		for _, s := range c.Stats {
			if s.Judge == j.String() {
				b.WriteString(ufmt.Sprintf("- **Judge mean:** %s · **Mean of all judges:** %s · **Normalisation offset:** %s\n",
					chest.FormatScore(s.Mean), chest.FormatScore(c.Grand), chest.FormatScore(s.Offset)))
			}
		}
	}
	b.WriteString("\n| Entry | Status | Raw | Adjusted | Reason |\n|---|---|---|---|---|\n")
	for _, e := range c.Entries {
		status, rv := c.sheetStatus(sheetKey(j, e.ID))
		raw, adj, reason := "-", "-", "-"
		if rv != nil {
			raw = chest.FormatScore(rv.Raw)
			reason = sanitize.TableCell(rv.Reason)
			if c.Finalized && rv.Counted {
				adj = chest.FormatScore(rv.Adjusted)
			}
		}
		b.WriteString(ufmt.Sprintf("| [%s](:c/%d/e/%d) | %s | %s | %s | %s |\n",
			sanitize.TableCell(e.Title), c.ID, e.ID, status, raw, adj, reason))
	}
	return b.String() + notice
}

func renderAudit(c *Competition) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Pool audit: %s\n\n[Back to the competition](:c/%d)\n\n", sanitize.InlineText(c.Title), c.ID))
	ok, bal, owed := Solvency()
	b.WriteString(ufmt.Sprintf("| Locked | Paid to winners | Returned to organiser | Still held |\n|---|---|---|---|\n| %s | %s | %s | %s |\n\n",
		gnot(c.Locked), gnot(c.Paid), gnot(c.Reclaimed), gnot(c.Owed())))
	b.WriteString(ufmt.Sprintf("Realm-wide check: the realm holds %s and owes %s across all competitions, so it is **%s**.\n\n",
		gnot(bal), gnot(owed), solventWord(ok)))

	if c.Finalized {
		b.WriteString("## Prize slots\n\n| Rank | Winner | Upfront | Checkpoint 1 | Checkpoint 2 |\n|---|---|---|---|---|\n")
		for _, s := range c.Slots {
			who := "no eligible entry"
			if s.Entry != 0 {
				who = ufmt.Sprintf("[entry %d](:c/%d/e/%d) `%s`", s.Entry, c.ID, s.Entry, shortAddr(s.Winner))
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n", s.Rank, who,
				partCell(c, s, 0), partCell(c, s, 1), partCell(c, s, 2)))
		}
	} else {
		b.WriteString("Prize slots are fixed when the competition is finalized.\n")
	}

	b.WriteString("\n## Payouts\n\n")
	if len(c.Payouts) == 0 {
		b.WriteString("None yet.\n")
	} else {
		b.WriteString("| Block | Kind | Rank | To | Amount |\n|---|---|---|---|---|\n")
		for _, p := range c.Payouts {
			rank := "-"
			if p.Rank > 0 {
				rank = strconv.Itoa(p.Rank)
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | `%s` | %s |\n", p.Height, p.Kind, rank, p.To, gnot(p.Amount)))
		}
	}
	if runtime.ChainHeight() > c.ClaimBy {
		b.WriteString(ufmt.Sprintf("\n[Reclaim](%s) (organiser only)\n", txlink.NewLink("Reclaim").AddArgs("competition", strconv.Itoa(c.ID)).URL()))
	}
	return b.String() + notice
}

func renderGuide() string {
	return `# How Tavern Chest works

1. **Lock.** The organiser calls CreateCompetition with a rubric, a judge panel, a prize table and four deadlines (block heights), and sends exactly the prize-table total. The pool is locked from that moment.
2. **Submit.** Anyone except a judge submits one entry per address: a title, an https repo link and an optional realm path.
3. **Commit.** Each judge scores each entry from 0 to 10 per criterion, writes a one-line public reason, and commits a hash of scores, reason and a secret salt. Nobody can see the scores yet. A judge with a conflict calls DeclareConflict and steps aside from that entry.
4. **Reveal.** After the commit deadline, judges reveal. The realm checks every reveal against its hash.
5. **Finalize.** After the reveal deadline, anyone calls Finalize. The realm normalises each judge (adjusted = raw - judge mean + mean of all judge means, kept between 0 and 100), averages each entry over the judges who revealed and didn't recuse, and ranks. An entry needs 2 such judges to be ranked. Ties go to the higher first-criterion score, then to the earlier entry.
6. **Claim.** Winners claim before the claim deadline. With tranches on, 25% is paid now, 25% at checkpoint 1 and 50% at checkpoint 2, each released when a majority of the panel approves.
7. **Reclaim.** After the claim deadline, the organiser gets back unused prize slots, unclaimed prizes and tranches nobody approved or claimed in time.

## Try it with gnokey

Submit an entry to competition 1:

` + "```" + `
gnokey maketx call -pkgpath "` + selfPath() + `" -func "Submit" \
  -args "1" -args "My entry" -args "https://github.com/me/my-entry" -args "" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -broadcast ` + netFlags() + ` mykey
` + "```" + `

Judges: compute your commitment offline with the script in the project's repo (tools/commit-hash.py), then commit:

` + "```" + `
gnokey maketx call -pkgpath "` + selfPath() + `" -func "CommitScores" \
  -args "1" -args "3" -args "<64-character hash>" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -broadcast ` + netFlags() + ` judgekey
` + "```" + `

Reveal after the commit deadline with the same scores, reason and salt:

` + "```" + `
gnokey maketx call -pkgpath "` + selfPath() + `" -func "RevealScores" \
  -args "1" -args "3" -args "8,7,9" -args "Clear setup steps, design section is thin" -args "<your salt>" \
  -gas-fee 1000000ugnot -gas-wanted 20000000 \
  -broadcast ` + netFlags() + ` judgekey
` + "```" + `

The reason must be one line of up to 280 characters with no spaces at either end. Keep your salt: without it you can't reveal, and a missed reveal shows on your scorecard.

Every function that moves money (CreateCompetition, Claim, ClaimTranche, Reclaim) only accepts a direct call from your own address.
` + notice
}

// ---------------------------------------------------------------------------

func selfPath() string {
	return selfPkgPath
}

// netFlags gives the gnokey flags for the chain this realm runs on, so the
// guide's commands work as pasted on mainnet and on Onyx.
func netFlags() string {
	switch id := runtime.ChainID(); id {
	case "gnoland-1":
		return "-chainid gnoland-1 -remote https://rpc.gno.land:443"
	case "onyx-1":
		return "-chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443"
	default:
		return "-chainid " + id + " -remote <rpc address>"
	}
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func solventWord(ok bool) string {
	if ok {
		return "solvent"
	}
	return "NOT solvent"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func partCell(c *Competition, s *Slot, p int) string {
	if s.Parts[p] == 0 {
		return "-"
	}
	state := "owed"
	switch s.State[p] {
	case partPaid:
		state = "paid"
	case partReclaimed:
		state = "reclaimed"
	}
	if p > 0 && s.State[p] == partOwed {
		state = ufmt.Sprintf("owed, %d of %d approvals", len(s.Approvals[p-1]), len(c.Judges))
	}
	return gnot(s.Parts[p]) + " " + state
}
