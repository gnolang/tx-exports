package dontbreakit

import (
	"strconv"
	"strings"
	"time"
)

// The "data" pages hold the same facts as the other pages, as JSON, so that
// websites can show them.

func renderData(path string) string {
	kind, rest := split(path, "/")
	switch kind {
	case "home":
		return homeData()
	case "c":
		id, err := strconv.Atoi(rest)
		if err == nil && circles.Has(key(id)) {
			return circleData(mustGet(id))
		}
	case "u":
		if who := address(rest); who.IsValid() {
			return personData(who)
		}
	}
	return object("error", quote("not found"))
}

func homeData() string {
	var top, best, all, latest []string
	for _, c := range bestCircles(topSize) {
		top = append(top, object("id", number(c.ID), "habit", quote(c.Habit), "best", number(c.Best), "streak", number(StreakOf(c.ID))))
	}
	for _, who := range bestPeople(topSize) {
		p := recordOf(who)
		best = append(best, object("address", quote(who.String()), "name", quote(p.Name), "best", number(p.Best), "badges", number(len(p.Badges))))
	}
	for _, b := range badges {
		all = append(all, object("id", quote(b.ID), "name", quote(b.Name), "how", quote(b.How)))
	}
	circles.ReverseIterateByOffset(0, topSize, func(_ string, v any) bool {
		c := v.(*Circle)
		latest = append(latest, object("id", number(c.ID), "habit", quote(c.Habit), "status", quote(c.Status), "people", number(len(c.Members)), "streak", number(StreakOf(c.ID))))
		return false
	})
	week := challenges[kindOf(weekOf(time.Now().Unix()/86400))]
	return object("circles", number(count), "newest", array(latest),
		"challenge", object("name", quote(week.Name), "how", quote(week.How), "goal", number(week.Goal)), "top", array(top), "people", array(best), "badges", array(all))
}

func personData(who address) string {
	p := recordOf(who)
	var won, mine []string
	for _, e := range p.Badges {
		won = append(won, object("id", quote(e.ID), "circle", number(e.Circle), "day", number(int(e.Day))))
	}
	for _, c := range append(invitesOf(who), circlesOf(who)...) {
		s := c.standing(c.now())
		var todo []string
		for _, step := range steps(c, who) {
			todo = append(todo, quote(step))
		}
		mine = append(mine, object("id", number(c.ID), "habit", quote(c.Habit), "status", quote(c.Status),
			"streak", number(s.Streak), "invited", boolean(c.isInvited(who)), "todo", array(todo)))
	}
	return object("address", quote(who.String()), "name", quote(p.Name), "days", number(p.Days), "best", number(p.Best),
		"wins", number(p.Wins), "badges", array(won), "circles", array(mine))
}

func circleData(c *Circle) string {
	t := c.now()
	s, standing := c.asOf(t), c.standing(t)
	week, score := standing.thisWeek(t)

	var members, invited, past, missed []string
	for _, m := range standing.Members {
		members = append(members, object("address", quote(m.Who.String()), "name", quote(nameOf(m.Who)), "run", number(m.Run),
			"since", number(int(m.Since)), "owes", boolean(c.Status == Active && s.owes(m.Who, t)),
			"today", markData(&s.Today, m), "yesterday", markData(&s.Yesterday, m)))
	}
	for _, who := range c.Invited {
		invited = append(invited, object("address", quote(who.String()), "name", quote(nameOf(who))))
	}
	for _, r := range standing.Past {
		past = append(past, object("from", number(int(r.From)), "to", number(int(r.To)), "days", number(r.Days)))
	}
	for _, m := range standing.Log {
		var why []string
		for _, f := range m.Faults {
			why = append(why, object("address", quote(f.Who.String()), "name", quote(nameOf(f.Who)), "why", quote(f.Why)))
		}
		missed = append(missed, object("day", number(int(m.Day)), "days", number(int(m.Days)), "shielded", boolean(m.Shielded),
			"lost", number(m.Lost), "people", array(why)))
	}
	return object("id", number(c.ID), "habit", quote(c.Habit), "status", quote(c.Status), "founder", quote(c.Founder.String()),
		"zone", quote(c.Rules.zone()), "offset", number(c.Rules.Offset), "grace", number(c.Rules.Grace), "misses", number(c.Rules.Misses),
		"day", number(int(t.Day)), "seconds", number(int(t.Secs)),
		"streak", number(standing.Streak), "best", number(standing.Best), "began", number(int(standing.Began)),
		"shields", number(standing.Shields), "counts", boolean(c.Status == Active && s.ready(&s.Today)),
		"danger", boolean(c.Status == Active && s.inDanger(t)),
		"challenge", object("name", quote(week.Name), "how", quote(week.How), "goal", number(week.Goal), "score", number(score), "wins", number(standing.Wins)),
		"recent", quote(standing.Recent), "until", number(int(standing.Until)),
		"members", array(members), "invited", array(invited), "past", array(past), "missed", array(missed))
}

func markData(d *day, m member) string {
	if m.Since > d.Num {
		return "null"
	}
	k := d.markOf(m.Who)
	if k == nil {
		return object("state", quote("absent"))
	}
	state := "pending"
	switch k.state() {
	case confirmed:
		state = "confirmed"
	case disputed:
		state = "disputed"
	}
	var votes []string
	for _, v := range k.Votes {
		votes = append(votes, object("by", quote(v.By.String()), "yes", boolean(v.Yes), "reason", quote(v.Reason)))
	}
	return object("state", quote(state), "note", quote(k.Note), "votes", array(votes))
}

// object takes names and values in turn.
func object(pairs ...string) string {
	out := "{"
	for i := 0; i+1 < len(pairs); i += 2 {
		if i > 0 {
			out += ","
		}
		out += `"` + pairs[i] + `":` + pairs[i+1]
	}
	return out + "}"
}

func array(items []string) string { return "[" + strings.Join(items, ",") + "]" }

func number(n int) string { return strconv.Itoa(n) }

func boolean(b bool) string { return strconv.FormatBool(b) }

func quote(s string) string {
	const hex = "0123456789abcdef"
	out := `"`
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			out += `\` + string(r)
		case r < 0x20:
			out += `\u00` + string(hex[r>>4]) + string(hex[r&15])
		default:
			out += string(r)
		}
	}
	return out + `"`
}
