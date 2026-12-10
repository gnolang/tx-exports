package dontbreakit

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	listSize = 20  // pacts shown in a list
	topSize  = 5   // pacts on the leaderboard
	topScan  = 100 // newest pacts considered for the leaderboard
)

// Render draws the home page and the pages "new", "find", "p/<id>" and "u/<address>".
func Render(path string) string {
	path, query := split(path, "?")
	switch {
	case path == "":
		return renderHome()
	case path == "new":
		return renderNew()
	case path == "find":
		return renderFind(query)
	case strings.HasPrefix(path, "p/"):
		return renderPact(path[2:])
	case strings.HasPrefix(path, "u/"):
		return renderUser(path[2:])
	}
	return notFound("This page does not exist.")
}

func renderHome() string {
	out := "# Don't Break It\n\n"
	out += banner() + "\n\n"
	out += "Pick a habit with a friend and check in every day. If one of you misses a day, you both lose the streak.\n\n"
	out += button(home+":new", "Start a pact", "") + " " + button(home+":find", "My pacts", "outline") + "\n\n"
	out += columns(
		card("1. Invite a friend", "Choose a habit and enter your friend's wallet address."),
		card("2. Check in daily", "Say what you did, every day before midnight UTC."),
		card("3. Confirm each other", "A day counts once you both confirm. You have until the end of the next day."),
		card("4. Earn shields", "Seven days together earns a shield. It saves one missed day."),
	)
	if count == 0 {
		return out + "## Pacts\n\nNo pacts yet. Yours can be the first.\n"
	}
	if top := longest(); len(top) > 0 {
		out += "## Longest streaks\n\n" + pactList(top)
	}
	var newest []Pact
	pacts.ReverseIterateByOffset(0, listSize, func(_ string, v any) bool {
		newest = append(newest, v.(*Pact).asOf(today()))
		return false
	})
	return out + "## Newest pacts\n\n" + pactList(newest)
}

func renderNew() string {
	out := "# Start a pact\n\n"
	out += "Your friend gets an invite, and the streak can start the day they accept. After you submit, find it under [My pacts](" + home + ":find).\n\n"
	out += "<gno-form exec=\"NewPact\">\n"
	out += "<gno-input name=\"friend\" placeholder=\"Friend's wallet address, g1...\" required=\"true\" />\n"
	out += "<gno-input name=\"habit\" placeholder=\"Habit, for example: Read 10 pages\" required=\"true\" />\n"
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
	return "# My pacts\n\n" + findForm() + back()
}

func findForm() string {
	return "<gno-form path=\"find\">\n" +
		"<gno-input name=\"address\" placeholder=\"Your wallet address, g1...\" required=\"true\" />\n" +
		"</gno-form>\n\n"
}

func renderUser(raw string) string {
	who := address(raw)
	if !who.IsValid() {
		return "# My pacts\n\nThat is not a valid wallet address.\n\n" + findForm() + back()
	}
	out := "# Pacts of " + short(raw) + "\n\n"
	list := pactsOf(raw, listSize)
	if len(list) == 0 {
		return out + "No pacts yet.\n\n" + button(home+":new", "Start a pact", "") + "\n\n" + back()
	}
	for _, p := range list {
		out += "- " + title(p) + ". " + todo(p, who) + " Partner: " + person(p.friendOf(who)) + "\n"
	}
	return out + "\n" + back()
}

// todo says what someone has to do next in a pact.
func todo(p Pact, who address) string {
	switch {
	case p.Status == Ended:
		return "Nothing to do."
	case p.Status == Waiting && who == p.B:
		return "**Answer the invite.**"
	case p.Status == Waiting:
		return "Waiting for an answer."
	case p.awaits(who) && !p.markOf(&p.Today, who).In:
		return "**Check in and confirm your friend.**"
	case p.awaits(who):
		return "**Confirm your friend.**"
	case !p.markOf(&p.Today, who).In:
		return "**Check in today.**"
	}
	return "Done for today."
}

func renderPact(raw string) string {
	id, err := strconv.Atoi(raw)
	if err != nil || !pacts.Has(key(id)) {
		return notFound("There is no pact here.")
	}
	p := mustGet(id).asOf(today())
	out := "# " + sanitize.InlineText(p.Habit) + "\n\n"
	switch p.Status {
	case Waiting:
		out += renderInvite(p)
	case Ended:
		out += "This pact has ended. " + person(p.EndedBy) + " left it. The best streak was " + plural(p.Best, "day") + ".\n\n"
	default:
		out += renderActive(p)
	}
	return out + back()
}

func renderInvite(p Pact) string {
	out := person(p.A) + " invited " + person(p.B) + ". The streak can start once they accept.\n\n"
	out += button(call(p, "Accept"), "Accept", "") + " " + button(call(p, "Leave"), "Decline", "outline") + "\n\n"
	return out + "Only " + person(p.B) + " can accept. Send them the link to this page.\n\n"
}

func renderActive(p Pact) string {
	out := streakCard(p) + "\n\n"
	if p.Today.Closed {
		out += "**Today counts.** Come back tomorrow.\n\n"
	} else {
		out += timeLeft() + " left to check in today.\n\n"
	}
	if !p.Yesterday.Closed {
		out += "> [!WARNING]\n> Yesterday is not confirmed yet. Confirm it before the day ends, or the streak breaks.\n\n"
		out += "## Yesterday\n\n" + dayTable(p, p.Yesterday)
	}
	out += "## Today\n\n" + dayTable(p, p.Today)

	if p.awaits(p.A) || p.awaits(p.B) {
		out += "## Confirm your friend\n\nOnly confirm if they really did it.\n\n"
		out += button(call(p, "Confirm"), "Yes, they did it", "") + "\n\n"
	}
	if !p.Today.bothIn() {
		out += "## Check in\n\n<gno-form exec=\"CheckIn\">\n"
		out += "<gno-input name=\"id\" value=\"" + strconv.Itoa(p.ID) + "\" placeholder=\"Pact number\" readonly=\"true\" />\n"
		out += "<gno-input name=\"note\" placeholder=\"What did you do? For example: Read chapter 3\" required=\"true\" />\n"
		out += "</gno-form>\n\n"
	}

	out += "## Progress\n\n" + columns(
		card("Best streak", plural(p.Best, "day")),
		card("Shields", strconv.Itoa(p.Shields)+" of "+strconv.Itoa(maxShields)+". "+nextShield(p)),
	)
	if p.Breaks > 0 {
		out += "The last streak ended at " + plural(p.LostStreak, "day") + ". " + blame(p) + " missed a day.\n\n"
	}
	return out + "[Leave this pact](" + call(p, "Leave") + ")\n\n"
}

func dayTable(p Pact, d day) string {
	out := "| Partner | Check-in | Status |\n|---|---|---|\n"
	return out + row(p.A, d.A) + row(p.B, d.B) + "\n"
}

func row(who address, m mark) string {
	note, state := "", "Not yet"
	if m.In {
		note, state = sanitize.TableCell(m.Note), "Needs confirming"
	}
	if m.Confirmed {
		state = "**Confirmed**"
	}
	return "| " + person(who) + " | " + note + " | " + state + " |\n"
}

// longest returns the best live streaks, longest first.
func longest() []Pact {
	var top []Pact
	pacts.ReverseIterateByOffset(0, topScan, func(_ string, v any) bool {
		p := v.(*Pact).asOf(today())
		if p.Streak == 0 || p.Status != Active {
			return false
		}
		i := len(top)
		top = append(top, p)
		for ; i > 0 && top[i-1].Streak < p.Streak; i-- {
			top[i] = top[i-1]
		}
		top[i] = p
		if len(top) > topSize {
			top = top[:topSize]
		}
		return false
	})
	return top
}

func pactList(list []Pact) string {
	out := ""
	for _, p := range list {
		out += "- " + title(p) + ". " + person(p.A) + " and " + person(p.B) + "\n"
	}
	return out + "\n"
}

// title links to a pact and says how it is going.
func title(p Pact) string {
	state := p.Status
	switch p.Status {
	case Waiting:
		state = "invite sent"
	case Active:
		state = plural(p.Streak, "day")
	}
	return "**[" + sanitize.InlineText(p.Habit) + "](" + home + ":p/" + strconv.Itoa(p.ID) + ")**, " + state
}

func call(p Pact, fn string) string { return txlink.Call(fn, "id", strconv.Itoa(p.ID)) }

func columns(cards ...string) string {
	return "<gno-columns>\n" + strings.Join(cards, "<gno-columns-sep>\n") + "</gno-columns>\n\n"
}

func card(title, text string) string {
	return "<gno-frame>\n**" + title + "**\n\n" + text + "\n</gno-frame>\n"
}

func button(href, label, variant string) string {
	return `<gno-button href="` + href + `" label="` + label + `" variant="` + variant + `" />`
}

func back() string { return "[Back to all pacts](" + home + ")\n" }

func notFound(why string) string { return "# Page not found\n\n" + why + "\n\n" + back() }

func nextShield(p Pact) string {
	if p.Shields == maxShields {
		return "That is the most you can hold."
	}
	return "The next one is " + plural(shieldEvery-p.Streak%shieldEvery, "day") + " away."
}

func blame(p Pact) string {
	switch p.BrokenBy {
	case "a":
		return person(p.A)
	case "b":
		return person(p.B)
	}
	return "Both of you"
}

func timeLeft() string {
	minutes := int(86400-time.Now().Unix()%86400) / 60
	if minutes >= 60 {
		return plural(minutes/60, "hour")
	}
	return plural(minutes, "minute")
}

func plural(n int, unit string) string {
	if n != 1 {
		unit += "s"
	}
	return strconv.Itoa(n) + " " + unit
}

func person(a address) string {
	return "[" + short(a.String()) + "](" + home + ":u/" + a.String() + ")"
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
