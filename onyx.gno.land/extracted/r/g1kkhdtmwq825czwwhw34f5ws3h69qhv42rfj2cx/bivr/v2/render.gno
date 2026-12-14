package bivr

import (
	"strconv"
	"strings"
	"time"
)

const listed = 20 // learners shown on the front page

// Render draws the pools for gnoweb: "" is the overview with the leaderboards,
// "u/<address>" shows one learner: the record kept across sprints, and the
// latest sprint with the words of each check-in.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "u/"):
		if s := get(address(strings.TrimPrefix(path, "u/"))); s != nil {
			return renderSprint(s)
		}
		return "# No sprint for this address\n\n[Back to the pools](" + page("") + ")\n"
	}
	return "# Not found\n\n[Back to the pools](" + page("") + ")\n"
}

func renderHome() string {
	var out strings.Builder
	out.WriteString("# Bivr: put a stake on your word habit\n\n")
	out.WriteString("Stake GNOT, learn your words in the Bivr app, check in before the window closes. " +
		"Miss a window and part of your stake goes to the others. Reach the end and take your stake back " +
		"with a share of what they lost. Unaudited hackathon build: use small amounts.\n\n")

	out.WriteString("## Pools\n\n")
	out.WriteString("| Pool | Window | Running | At stake | Lost to the others | Finished | Put out | Quit |\n")
	out.WriteString("|---|---|---|---|---|---|---|---|\n")
	for _, p := range []*plan{month, demo} {
		out.WriteString("| " + p.title + " | " + span(p.window) +
			" | " + strconv.Itoa(p.active) +
			" | " + gnot(p.weight) +
			" | " + gnot(p.lost) +
			" | " + strconv.Itoa(p.finished) +
			" | " + strconv.Itoa(p.eliminated) +
			" | " + strconv.Itoa(p.quit) + " |\n")
	}

	for _, p := range []*plan{month, demo} {
		out.WriteString(leaderboard(p))
	}

	out.WriteString("\n## Sprints\n\n")
	if sprints.Size() == 0 {
		out.WriteString("Nobody has joined yet.\n")
	} else {
		now := time.Now().Unix()
		out.WriteString("| Learner | Pool | Status | Check-ins | Missed |\n|---|---|---|---|---|\n")
		n := 0
		sprints.Iterate("", "", func(_ string, val any) bool {
			s := val.(*sprint)
			v := s.at(now)
			out.WriteString("| [" + short(s.owner) + "](" + page(":u/"+s.owner.String()) + ")" +
				" | " + s.p.title +
				" | " + v.status +
				" | " + strconv.Itoa(s.checkIns) +
				" | " + strconv.Itoa(v.misses) + " |\n")
			n++
			return n == listed
		})
		if sprints.Size() > listed {
			out.WriteString("\nShowing " + strconv.Itoa(listed) + " of " + strconv.Itoa(sprints.Size()) + ".\n")
		}
	}

	out.WriteString("\n## Rules\n\n")
	out.WriteString("- Stake: " + gnot(MinStake) + " to " + gnot(MaxStake) + ". One running sprint per account.\n")
	out.WriteString("- A missed window costs " + percent(PenaltyBps) + " of the stake. It goes to the other members of the pool.\n")
	out.WriteString("- Below " + percent(FloorBps) + " of the stake you are out; the rest of the stake is still yours.\n")
	out.WriteString("- Leaving early costs " + percent(QuitFeeBps) + " of what is left and gives up the bonus.\n")
	out.WriteString("- Finishing pays what is left plus the bonus. " + percent(BonusFeeBps) +
		" of the bonus, never of the stake, goes to " + treasury.String() + ".\n")
	out.WriteString("- No administrator can pause, change or empty a pool.\n")
	out.WriteString("- A check-in is the learner's own statement: the chain records it and cannot test it.\n")
	return out.String()
}

// leaderboard is the table of a pool, or nothing before its first lesson.
func leaderboard(p *plan) string {
	if len(p.top) == 0 {
		return ""
	}
	now := time.Now().Unix()
	var out strings.Builder
	out.WriteString("\n## Leaderboard: " + p.title + "\n\n")
	out.WriteString("| # | Learner | Lessons | Streak | Best | Words | Finished |\n|---|---|---|---|---|---|---|\n")
	for i, r := range p.top {
		c := p.seen(r, now)
		out.WriteString("| " + strconv.Itoa(i+1) +
			" | [" + short(c.owner) + "](" + page(":u/"+c.owner.String()) + ")" +
			" | " + strconv.Itoa(c.checkIns) +
			" | " + strconv.Itoa(c.streak) +
			" | " + strconv.Itoa(c.best) +
			" | " + strconv.Itoa(c.words) +
			" | " + strconv.Itoa(c.finished) + " |\n")
	}
	return out.String()
}

// records is what one account has done in each pool, across all its sprints.
func records(who address) string {
	now := time.Now().Unix()
	var out strings.Builder
	for _, p := range []*plan{month, demo} {
		if r := p.learner(who); r != nil {
			c := p.seen(r, now)
			out.WriteString("| " + p.title +
				" | " + strconv.Itoa(c.sprints) +
				" | " + strconv.Itoa(c.finished) +
				" | " + strconv.Itoa(c.checkIns) +
				" | " + strconv.Itoa(c.streak) +
				" | " + strconv.Itoa(c.best) +
				" | " + strconv.Itoa(c.words) + " |\n")
		}
	}
	return "## All sprints\n\n| Pool | Sprints | Finished | Lessons | Streak | Best | Words |\n|---|---|---|---|---|---|---|\n" +
		out.String() + "\n"
}

func renderSprint(s *sprint) string {
	now := time.Now().Unix()
	v := s.at(now)
	var out strings.Builder
	out.WriteString("# " + short(s.owner) + "\n\n")
	out.WriteString("`" + s.owner.String() + "`\n\n")
	out.WriteString("**Pool:** " + s.p.title + "  \n")
	out.WriteString("**Status:** " + v.status + "  \n")
	out.WriteString("**Stake:** " + gnot(s.stake) + ", left " + gnot(v.left) + "  \n")
	out.WriteString("**Bonus:** " + gnot(v.bonus) + "  \n")
	out.WriteString("**Check-ins:** " + strconv.Itoa(s.checkIns) + ", missed " + strconv.Itoa(v.misses) + "  \n")
	out.WriteString("**Ends:** " + stamp(s.endsAt) + "\n\n")

	out.WriteString(records(s.owner))

	if len(s.log) > 0 {
		out.WriteString("## Latest words\n\n| When | Words |\n|---|---|\n")
		for i := len(s.log) - 1; i >= 0; i-- {
			at, words := logged(s.log[i])
			when, _ := strconv.ParseInt(at, 10, 64)
			out.WriteString("| " + stamp(when) + " | " + words + " |\n")
		}
		out.WriteString("\n")
	}
	out.WriteString("[Back to the pools](" + page("") + ")\n")
	return out.String()
}

// page is a link to a page of this realm that works from any other of its pages.
func page(suffix string) string { return strings.TrimPrefix(path, "gno.land") + suffix }

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

// gnot writes ugnot as GNOT without losing digits.
func gnot(n int64) string {
	frac := strconv.FormatInt(n%1000000+1000000, 10)[1:]
	frac = strings.TrimRight(frac, "0")
	if frac != "" {
		frac = "." + frac
	}
	return itoa(n/1000000) + frac + " GNOT"
}

func percent(bps int64) string { return itoa(bps/100) + "%" }

func span(seconds int64) string {
	if seconds >= hour {
		return itoa(seconds/hour) + " hours"
	}
	return itoa(seconds/60) + " minutes"
}

func stamp(t int64) string {
	return time.Unix(t, 0).UTC().Format("2 Jan 15:04 UTC")
}
