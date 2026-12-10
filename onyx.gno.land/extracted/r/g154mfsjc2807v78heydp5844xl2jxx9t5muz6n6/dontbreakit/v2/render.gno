package dontbreakit

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	listSize = 20 // circles shown in a list
	topSize  = 10 // places on a leaderboard
	runSize  = 5  // past streaks shown
)

// Render draws the home page and the pages "new", "find", "top", "c/<id>",
// "u/<address>" and "c/<id>/dispute/<day>/<address>". The pages "data/home",
// "data/c/<id>" and "data/u/<address>" are JSON.
func Render(path string) string {
	path, query := split(path, "?")
	switch {
	case path == "":
		return renderHome()
	case path == "new":
		return renderNew()
	case path == "find":
		return renderFind(query)
	case path == "top":
		return renderTop()
	case strings.HasPrefix(path, "data/"):
		return renderData(path[len("data/"):])
	case strings.HasPrefix(path, "c/"):
		return renderCircle(path[2:])
	case strings.HasPrefix(path, "u/"):
		return renderUser(path[2:])
	}
	return notFound("This page does not exist.")
}

func renderHome() string {
	out := "# Don't Break It\n\n"
	out += banner() + "\n\n"
	out += "Share a habit with friends, family or your team. Everyone checks in every day, and if the circle misses a day, everyone loses the streak.\n\n"
	out += button(home+":new", "Start a circle", "") + " " + button(home+":find", "My circles", "outline") + " " + button(home+":top", "Leaderboard", "outline") + "\n\n"
	out += columns(
		card("1. Make a circle", "Pick a habit, invite 1 to 7 people and agree on the rules."),
		card("2. Check in daily", "Say what you did before the day ends in your timezone."),
		card("3. Confirm each other", "A check-in counts once someone confirms it. If it looks wrong, dispute it."),
		card("4. Earn shields", "Seven days in a row earns a shield. It saves one missed day."),
		card("5. Collect badges", "They belong to your wallet, so nobody can take them away."),
		card("6. Win the week", "Every week has a new challenge for your circle."),
	)
	if count == 0 {
		return out + "## Circles\n\nNo circles yet. Yours can be the first.\n"
	}
	var newest []*Circle
	circles.ReverseIterateByOffset(0, listSize, func(_ string, v any) bool {
		newest = append(newest, v.(*Circle))
		return false
	})
	return out + "## Newest circles\n\n" + circleList(newest)
}

func renderNew() string {
	out := "# Start a circle\n\n"
	out += "Your friends get an invite, and the streak starts when the first one joins. **The rules cannot be changed later.** After you submit, find it under [My circles](" + home + ":find).\n\n"
	out += "<gno-form exec=\"NewCircle\">\n"
	out += input("habit", "What will you do every day?", "For example: Read 10 pages", "")
	out += input("friends", "Who is in? Wallet addresses, with commas between them.", "g1..., g1...", "")
	out += input("timezone", "Your timezone, as hours from UTC. For example: +1 or -5.", "+1", "")
	out += input("grace", "Grace time: hours after midnight to check in for the day before (0 to 12).", "Hours", "3")
	out += input("misses", "How many people may miss a day without breaking the streak (0 to 3).", "People", "0")
	out += "</gno-form>\n\n"
	return out + back()
}

func renderFind(query string) string {
	for _, pair := range strings.Split(query, "&") {
		name, value := split(pair, "=")
		if name == "address" && value != "" {
			return renderUser(value)
		}
	}
	return "# My circles\n\n" + findForm() + back()
}

func findForm() string {
	return "<gno-form path=\"find\">\n" + input("address", "", "Your wallet address, g1...", "") + "</gno-form>\n\n"
}

func renderUser(raw string) string {
	who := address(raw)
	if !who.IsValid() {
		return "# My circles\n\nThat is not a valid wallet address.\n\n" + findForm() + back()
	}
	p := recordOf(who)
	out := "# " + short(raw) + "\n\n"
	if p.Name != "" {
		out = "# " + sanitize.InlineText(p.Name) + "\n\n" + short(raw) + "\n\n"
	}
	out += "## Circles\n\n"
	list := append(invitesOf(who), circlesOf(who)...)
	for _, c := range list {
		out += "- " + title(c) + ". " + todo(c, who) + "\n"
	}
	if len(list) == 0 {
		out += "No circles yet.\n\n" + button(home+":new", "Start a circle", "")
	}
	out += "\n\n## Records\n\n" + columns(
		card("Longest streak", plural(p.Best, "check-in")),
		card("All check-ins that counted", strconv.Itoa(p.Days)),
		card("Weekly challenges won", strconv.Itoa(p.Wins)),
	)
	out += "## Badges\n\n" + medals(p) + "\n\n"
	for _, e := range p.Badges {
		out += "- **" + badgeNamed(e.ID).Name + ":** earned on " + date(e.Day) + " with " + link(mustGet(e.Circle)) + "\n"
	}
	for _, b := range badges {
		if !p.has(b.ID) {
			out += "- " + b.Name + ": " + b.How + "\n"
		}
	}
	out += "\nRecords only count days that are over, so a new day shows up after the next day ends. Any other app on gno.land can check them.\n\n"
	out += "## Is this you?\n\nPick the name that your friends will see.\n\n<gno-form exec=\"SetName\">\n" + input("name", "", "Your name", "") + "</gno-form>\n\n"
	return out + back()
}

func renderTop() string {
	out := "# Leaderboard\n\n## Circles\n\n"
	list := bestCircles(topSize)
	for i, c := range list {
		s := c.standing(c.now())
		out += strconv.Itoa(i+1) + ". **" + link(c) + "**, " + plural(s.Best, "day")
		if c.Status == Active && s.Streak == s.Best {
			out += " and still going"
		}
		out += "\n"
	}
	if len(list) == 0 {
		out += "No streaks yet. Yours can be the first.\n"
	}
	out += "\n## People\n\n"
	ranked := bestPeople(topSize)
	for i, who := range ranked {
		p := recordOf(who)
		out += strconv.Itoa(i+1) + ". " + person(who) + ", " + plural(p.Best, "check-in") + " in one streak, " + plural(len(p.Badges), "badge") + "\n"
	}
	if len(ranked) == 0 {
		out += "Nobody yet.\n"
	}
	out += "\nThis is for fun. There are no prizes, because one person can own several wallets.\n\n"
	return out + back()
}

// todo says what someone has to do next in a circle.
func todo(c *Circle, who address) string {
	if list := steps(c, who); len(list) > 0 {
		return "**To do:** " + strings.Join(list, ", ") + "."
	}
	switch c.Status {
	case Ended:
		return "Nothing to do."
	case Forming:
		return "Waiting for someone to join."
	}
	return "Done for today."
}

// steps lists what someone has to do next in a circle.
func steps(c *Circle, who address) []string {
	if c.Status == Ended {
		return nil
	}
	if c.isInvited(who) {
		return []string{"answer the invite"}
	}
	if c.Status != Active || !c.isMember(who) {
		return nil
	}
	t := c.now()
	s := c.asOf(t)
	var list []string
	if s.owes(who, t) {
		list = append(list, "check in for yesterday")
	}
	if indexOf(s.roster(&s.Today), who) < 0 {
		list = append(list, "start tomorrow")
	} else if s.Today.markOf(who) == nil {
		list = append(list, "check in today")
	}
	if n := len(s.unjudged(who)); n > 0 {
		list = append(list, "confirm "+plural(n, "check-in"))
	}
	return list
}

func renderCircle(path string) string {
	raw, rest := split(path, "/")
	id, err := strconv.Atoi(raw)
	if err != nil || !circles.Has(key(id)) {
		return notFound("There is no circle here.")
	}
	c := mustGet(id)
	if strings.HasPrefix(rest, "dispute/") {
		return renderDispute(c, rest[len("dispute/"):])
	}
	out := "# " + sanitize.InlineText(c.Habit) + "\n\n"
	switch c.Status {
	case Forming:
		out += renderInvite(c)
	case Ended:
		out += "This circle has ended. Its best streak was " + plural(c.Best, "day") + ".\n\n"
		out += "It was shared by " + people(c) + ".\n\n" + renderHistory(*c)
	default:
		out += renderActive(c)
	}
	return out + back()
}

func renderInvite(c *Circle) string {
	out := person(c.Founder) + " started this circle. The streak begins when someone joins.\n\n"
	out += button(call(c, "Join"), "Join", "") + " " + button(call(c, "Leave"), "Decline", "outline") + "\n\n"
	return out + renderRules(c, "Joining means you agree to this") + renderPeople(c)
}

func renderActive(c *Circle) string {
	t := c.now()
	s := c.asOf(t)
	standing := c.standing(t)

	out := streakCard(s, standing) + "\n\n"
	if s.ready(&s.Today) {
		out += "**Today counts.** "
	}
	out += clock(86400-t.Secs) + " left today (" + c.Rules.zone() + ").\n\n"

	if s.inDanger(t) {
		out += "> [!WARNING]\n> Yesterday does not count yet. " + explain(s.faults(&s.Yesterday))
		out += "It can still be saved until today ends."
		if c.inGrace(t) {
			out += " Check-ins for yesterday stay open for another " + clock(int64(c.Rules.Grace)*3600-t.Secs) + "."
		}
		out += "\n\n"
	}

	out += "## Today\n\n" + dayList(&s, &s.Today, "today")
	if !s.exempt(&s.Yesterday) {
		out += "## Yesterday\n\n" + dayList(&s, &s.Yesterday, "yesterday")
	}
	out += "Confirm a check-in only if you believe it.\n\n" + button(call(c, "ConfirmAll"), "Confirm everyone", "outline") + "\n\n"

	out += "## Check in\n\n<gno-form exec=\"CheckIn\">\n"
	out += "<gno-input name=\"id\" value=\"" + strconv.Itoa(c.ID) + "\" placeholder=\"Circle number\" readonly=\"true\" />\n"
	out += input("note", "", "What did you do? For example: Read chapter 3", "")
	out += "</gno-form>\n\n"

	week, score := standing.thisWeek(t)
	if score > week.Goal {
		score = week.Goal
	}
	out += "## Progress\n\n" + columns(
		card("This week: "+week.Name, week.How+" "+strconv.Itoa(score)+" of "+plural(week.Goal, "day")+" so far. Challenges won: "+strconv.Itoa(standing.Wins)+"."),
		card("Best streak", plural(standing.Best, "day")),
		card("Shields", strconv.Itoa(standing.Shields)+" of "+strconv.Itoa(maxShields)+". "+nextShield(standing)),
	)
	out += renderHistory(standing)
	return out + renderRules(c, "The rules you agreed to") + renderPeople(c)
}

// renderHistory shows the calendar, the streaks that ended and why days were missed.
func renderHistory(c Circle) string {
	out := ""
	if c.Recent != "" {
		out += "## Last four weeks\n\n" + calendar(c.Recent) + "\n\nGreen days counted. Gold days were saved by a shield. Red days were missed.\n\n"
	}
	if len(c.Log) > 0 {
		out += "## Missed days\n\n"
		for i := len(c.Log) - 1; i >= 0; i-- {
			out += "- " + explainMiss(c.Log[i]) + "\n"
		}
		out += "\n"
	}
	if len(c.Past) > 0 {
		out += "## Past streaks\n\n"
		for i := len(c.Past) - 1; i >= 0 && i >= len(c.Past)-runSize; i-- {
			r := c.Past[i]
			out += "- " + plural(r.Days, "day") + ", " + dates(r.From, r.To) + "\n"
		}
		out += "\n"
	}
	return out
}

// dayList shows how everyone is doing on a day.
func dayList(c *Circle, d *day, when string) string {
	out := ""
	for _, who := range c.roster(d) {
		out += "- " + person(who) + ": "
		m := d.markOf(who)
		if m == nil {
			out += "not yet\n"
			continue
		}
		out += sanitize.InlineText(m.Note) + ". "
		confirm := "[Confirm](" + txlink.Call("Confirm", "id", strconv.Itoa(c.ID), "who", who.String(), "day", when) + ")"
		dispute := "[Dispute](" + disputePath(c, when, who) + ")"
		switch m.state() {
		case pending:
			out += "Needs confirming. " + confirm + " " + dispute
		case confirmed:
			out += "**Confirmed** " + dispute
		case disputed:
			out += "**Disputed.** " + reasons(m) + confirm
		}
		out += "\n"
	}
	return out + "\n"
}

func reasons(m *mark) string {
	out := ""
	for _, v := range m.Votes {
		if !v.Yes {
			out += person(v.By) + " says: " + sanitize.InlineText(v.Reason) + ". "
		}
	}
	return out
}

func renderDispute(c *Circle, path string) string {
	when, raw := split(path, "/")
	who := address(raw)
	if (when != "today" && when != "yesterday") || !c.isMember(who) {
		return notFound("There is no check-in here.")
	}
	out := "# Dispute a check-in\n\n"
	out += "This votes against what " + person(who) + " did " + when + ". A check-in needs more people for it than against it. They can check in again to fix it, and you can take this back by confirming.\n\n"
	out += "<gno-form exec=\"Dispute\">\n"
	out += "<gno-input name=\"id\" value=\"" + strconv.Itoa(c.ID) + "\" placeholder=\"Circle number\" readonly=\"true\" />\n"
	out += "<gno-input name=\"who\" value=\"" + who.String() + "\" placeholder=\"Person\" readonly=\"true\" />\n"
	out += "<gno-input name=\"day\" value=\"" + when + "\" placeholder=\"Day\" readonly=\"true\" />\n"
	out += input("reason", "", "What is wrong with it?", "")
	out += "</gno-form>\n\n"
	return out + "[Back to the circle](" + home + ":c/" + strconv.Itoa(c.ID) + ")\n"
}

func renderRules(c *Circle, heading string) string {
	out := "## " + heading + "\n\n"
	out += "- **Habit:** " + sanitize.InlineText(c.Habit) + "\n"
	out += "- **Timezone:** " + c.Rules.zone() + ". Days end at midnight.\n"
	if c.Rules.Grace == 0 {
		out += "- **Grace time:** none.\n"
	} else {
		out += "- **Grace time:** " + plural(c.Rules.Grace, "hour") + " after midnight to check in for the day before.\n"
	}
	if c.Rules.Misses == 0 {
		out += "- **A day counts when:** everyone is confirmed.\n"
	} else {
		out += "- **A day counts when:** all but " + strconv.Itoa(c.Rules.Misses) + " are confirmed, and at least two people.\n"
	}
	out += "- **Confirming and disputing:** until the end of the next day.\n"
	return out + "\nNobody can change these rules.\n\n"
}

func renderPeople(c *Circle) string {
	out := "## People\n\n" + people(c) + ".\n\n"
	if len(c.Invited) > 0 {
		out += "Invited: "
		for i, who := range c.Invited {
			if i > 0 {
				out += ", "
			}
			out += person(who)
		}
		out += ". Send them the link to this page.\n\n"
		if c.Status == Active {
			out += button(call(c, "Join"), "Join", "outline") + "\n\n"
		}
	}
	if c.size() < maxMembers {
		out += "The founder can add people:\n\n<gno-form exec=\"Invite\">\n"
		out += "<gno-input name=\"id\" value=\"" + strconv.Itoa(c.ID) + "\" placeholder=\"Circle number\" readonly=\"true\" />\n"
		out += input("friend", "", "Wallet address, g1...", "")
		out += "</gno-form>\n\n"
	}
	return out + "[Leave this circle](" + call(c, "Leave") + ")\n\n"
}

// people names the members, the founder included.
func people(c *Circle) string {
	out := ""
	for i, m := range c.Members {
		if i > 0 {
			out += ", "
		}
		out += person(m.Who)
		if m.Who == c.Founder {
			out += " (founder)"
		}
	}
	return out
}

// explain says why a day does not count, with one sentence per reason.
func explain(faults []fault) string {
	out := ""
	for _, why := range []string{absent, pending, disputed} {
		var who []string
		for _, f := range faults {
			if f.Why == why {
				who = append(who, person(f.Who))
			}
		}
		if len(who) > 0 {
			out += strings.Join(who, ", ") + " " + why + ". "
		}
	}
	return out
}

func explainMiss(m miss) string {
	out := "**" + dates(m.Day, m.Day+m.Days-1) + ":** " + explain(m.Faults)
	if m.Shielded {
		return out + plural(int(m.Days), "shield") + " saved the streak."
	}
	return out + "The streak of " + plural(m.Lost, "day") + " ended."
}

func circleList(list []*Circle) string {
	out := ""
	for _, c := range list {
		out += "- " + title(c) + ", " + plural(len(c.Members), "person") + "\n"
	}
	return out + "\n"
}

// title links to a circle and says how it is going.
func title(c *Circle) string {
	state := c.Status
	if c.Status == Active {
		s := c.standing(c.now())
		state = plural(s.Streak, "day")
	}
	return "**" + link(c) + "**, " + state
}

func link(c *Circle) string {
	return "[" + sanitize.InlineText(c.Habit) + "](" + home + ":c/" + strconv.Itoa(c.ID) + ")"
}

func call(c *Circle, fn string) string { return txlink.Call(fn, "id", strconv.Itoa(c.ID)) }

func disputePath(c *Circle, when string, who address) string {
	return home + ":c/" + strconv.Itoa(c.ID) + "/dispute/" + when + "/" + who.String()
}

// input draws a required form field. Its text is always ours, never a user's.
func input(name, description, placeholder, value string) string {
	out := `<gno-input name="` + name + `" placeholder="` + placeholder + `" required="true"`
	if description != "" {
		out += ` description="` + description + `"`
	}
	if value != "" {
		out += ` value="` + value + `"`
	}
	return out + " />\n"
}

func columns(cards ...string) string {
	return "<gno-columns>\n" + strings.Join(cards, "<gno-columns-sep>\n") + "</gno-columns>\n\n"
}

func card(title, text string) string {
	return "<gno-frame>\n**" + title + "**\n\n" + text + "\n</gno-frame>\n"
}

func button(href, label, variant string) string {
	return `<gno-button href="` + href + `" label="` + label + `" variant="` + variant + `" />`
}

func back() string { return "[Back to all circles](" + home + ")\n" }

func notFound(why string) string { return "# Page not found\n\n" + why + "\n\n" + back() }

func nextShield(c Circle) string {
	if c.Shields == maxShields {
		return "That is the most you can hold."
	}
	return "The next one is " + plural(shieldEvery-c.Streak%shieldEvery, "day") + " away."
}

func date(day int64) string { return time.Unix(day*86400, 0).UTC().Format("Jan 2") }

func dates(from, to int64) string {
	if from == to {
		return date(from)
	}
	return date(from) + " to " + date(to)
}

func clock(secs int64) string {
	if minutes := int(secs) / 60; minutes < 60 {
		return plural(minutes, "minute")
	}
	return plural(int(secs)/3600, "hour")
}

func plural(n int, unit string) string {
	if n != 1 {
		if unit == "person" {
			unit = "people"
		} else {
			unit += "s"
		}
	}
	return strconv.Itoa(n) + " " + unit
}

func person(a address) string {
	label := short(a.String())
	if name := nameOf(a); name != "" {
		label = sanitize.InlineText(name)
	}
	return "[" + label + "](" + home + ":u/" + a.String() + ")"
}

func nameOf(a address) string {
	if v := records.Get(a.String()); v != nil {
		return v.(*Person).Name
	}
	return ""
}

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "..." + a[len(a)-4:]
}

// split cuts s at the first sep. The second part is empty if there is none.
func split(s, sep string) (string, string) {
	if i := strings.Index(s, sep); i >= 0 {
		return s[:i], s[i+len(sep):]
	}
	return s, ""
}
