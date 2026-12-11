package pact

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const listLimit = 20

// webPath is this realm's gnoweb path, e.g. "/r/<addr>/pact/v0". It is read
// at deploy time so links work under whatever address deploys the realm.
var webPath string

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render shows the newest groups at "", one group at "<id>" and the check-ins
// of one round at "<id>/<round>".
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	idPart, roundPart, hasRound := strings.Cut(path, "/")
	id, err := strconv.Atoi(idPart)
	if err != nil || !groups.Has(key(id)) {
		return "# Group not found\n"
	}
	g := mustGroup(id)
	if !hasRound {
		return renderGroup(g)
	}
	round, err := strconv.Atoi(roundPart)
	if err != nil || round < 1 || round > g.rounds {
		return "# Round not found\n"
	}
	return renderRound(g, round)
}

func renderHome() string {
	out := "# Pact\n\nStake GNOT with friends and keep a habit.\n\n"
	if lastID == 0 {
		return out + "No groups yet.\n"
	}
	now := time.Now().Unix()
	out += "## Newest groups\n\n"
	groups.ReverseIterateByOffset(0, listLimit, func(_ string, v any) bool {
		g := v.(*group)
		out += "- [#" + strconv.Itoa(g.id) + "](" + link(g.id) + ") " +
			sanitize.InlineText(g.name) + " · " + g.status(now) +
			" · pot " + formatGNOT(g.pot()) + "\n"
		return false
	})
	return out
}

func renderGroup(g *group) string {
	now := time.Now().Unix()
	status := g.status(now)

	out := "# " + sanitize.InlineText(g.name) + "\n\n"
	out += "- Status: **" + status + "**\n"
	out += "- Stake: " + formatGNOT(g.stake) + " each\n"
	out += "- Pot: " + formatGNOT(g.pot()) + "\n"
	out += "- Joining closes: " + formatTime(g.startAt) + "\n"
	out += "- Rounds: " + strconv.Itoa(g.rounds) + " of " + formatSpan(g.roundSecs) + " each"
	if status == statusActive {
		out += " (now in round " + strconv.Itoa(g.currentRound(now)) + ")"
	}
	out += "\n- Dispute window: " + formatSpan(g.window) + " after each check-in\n"
	out += "- Ends: " + formatTime(g.endAt()) + "\n\n"
	out += "## Members\n\n"
	for _, m := range g.members {
		state := "invited"
		switch {
		case m.refunded:
			state = "refunded"
		case m.joined:
			state = "staked"
		}
		out += "- " + m.addr.String() + " · " + state
		if len(m.checkins) > 0 {
			counted, pending, rejected := g.tally(m, now)
			out += " · " + strconv.Itoa(counted) + " counted, " +
				strconv.Itoa(pending) + " open to dispute, " +
				strconv.Itoa(rejected) + " rejected"
		}
		out += "\n"
	}
	return out + renderLatest(g, now)
}

// renderLatest lists the newest check-ins, latest round first.
func renderLatest(g *group, now int64) string {
	last := 0
	for _, m := range g.members {
		if n := len(m.checkins); n > 0 && m.checkins[n-1].round > last {
			last = m.checkins[n-1].round
		}
	}
	if last == 0 {
		return ""
	}
	out := "\n## Latest check-ins\n\n"
	shown := 0
	for round := last; round >= 1 && shown < listLimit; round-- {
		for _, m := range g.members {
			if c := m.checkinFor(round); c != nil {
				out += checkinLine(g, m, c, now)
				shown++
			}
		}
	}
	out += "\nBy round: "
	for round := 1; round <= last; round++ {
		n := strconv.Itoa(round)
		out += "[" + n + "](" + link(g.id) + "/" + n + ") "
	}
	return out + "\n"
}

func renderRound(g *group, round int) string {
	now := time.Now().Unix()
	out := "# " + sanitize.InlineText(g.name) + " · round " + strconv.Itoa(round) + "\n\n"
	found := false
	for _, m := range g.members {
		if c := m.checkinFor(round); c != nil {
			out += checkinLine(g, m, c, now)
			found = true
		}
	}
	if !found {
		out += "No check-ins in this round.\n"
	}
	return out + "\n[Back to the group](" + link(g.id) + ")\n"
}

func checkinLine(g *group, m *member, c *checkin, now int64) string {
	state := g.checkinState(c, now)
	out := "- Round " + strconv.Itoa(c.round) + " · " + m.addr.String() + " · **" + state + "**"
	if state == checkinOpen {
		out += " until " + formatTime(c.at+g.window)
	}
	out += " · votes against " + strconv.Itoa(len(c.against)) + "/" + strconv.Itoa(g.votesToReject())
	return out + " · proof: " + sanitize.InlineText(c.proof) + "\n"
}

// formatSpan shows a whole number of minutes as days, hours or minutes.
func formatSpan(secs int64) string {
	n, unit := secs/60, "minute"
	switch {
	case secs%86400 == 0:
		n, unit = secs/86400, "day"
	case secs%3600 == 0:
		n, unit = secs/3600, "hour"
	}
	if n != 1 {
		unit += "s"
	}
	return strconv.FormatInt(n, 10) + " " + unit
}

// link is the gnoweb path to a group page, derived from this realm's path.
func link(id int) string {
	return webPath + ":" + strconv.Itoa(id)
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006 15:04 UTC")
}

func formatGNOT(ugnot int64) string {
	s := strconv.FormatInt(ugnot/1000000, 10)
	if rem := ugnot % 1000000; rem != 0 {
		frac := strconv.FormatInt(1000000+rem, 10)[1:]
		s += "." + strings.TrimRight(frac, "0")
	}
	return s + " GNOT"
}
