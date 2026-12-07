package susucircle

import (
	"strconv"
	"strings"
	"time"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// How many rows each home-page list shows.
const (
	homeListLimit      = 20
	recentlyDoneLimit  = 5
	recentlyDoneWindow = 100 // how far back to look for finished circles
)

// defaultRoundMinutes pre-fills the "start a circle" form: a weekly susu.
const defaultRoundMinutes = "10080"

// Render serves three pages:
//
//	""            home: what a susu is, open and running circles
//	"c/{id}"      one circle: members, the live pot, deadline, round history
//	"u/{address}" one member: reliability, seats, what they owe and collected
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "c/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "c/"), 10, 64)
		if err != nil {
			return renderNotFound("That isn't a circle number.")
		}
		c, ok := getCircle(id)
		if !ok {
			return renderNotFound("There is no circle #" + strconv.FormatUint(id, 10) + " yet.")
		}
		return renderCircle(c)
	case strings.HasPrefix(path, "u/"):
		a := address(strings.TrimPrefix(path, "u/"))
		if !a.IsValid() {
			return renderNotFound("That isn't a valid gno.land address.")
		}
		return renderMember(a)
	}
	return renderNotFound("This page doesn't exist.")
}

func renderNotFound(msg string) string {
	return "# Not found\n\n" + msg + "\n\n[← Back to SusuCircle](" + webPath + ")\n"
}

func gnot(amount int64) string { return susu.FormatUgnot(amount) }

// plural writes "1 payout" or "3 payouts".
func plural(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🫙 SusuCircle\n\n")
	b.WriteString("_Save together, collect in turn._ A rotating savings circle, the way West Africa has saved for generations, with this realm as the trusted collector.\n\n")

	b.WriteString("| Circles | Waiting in pots | Paid out to members |\n|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(circles.Size()) + " | " + gnot(held) + " | " +
		gnot(paidOutTotal) + " in " + plural(payoutCount, "payout") + " |\n\n")

	b.WriteString("## How a susu works\n\n")
	b.WriteString("1. **Agree the terms.** Someone opens a circle: how many people, and how much each pays per round.\n")
	b.WriteString("2. **Fill the seats.** Your seat number is the round in which you collect.\n")
	b.WriteString("3. **Pay every round.** Each member sends the same contribution to the realm.\n")
	b.WriteString("4. **Collect your pot.** The moment the last member pays, the whole pot goes to that round's member, automatically.\n")
	b.WriteString("5. **Pay on time.** Each round has a deadline. Late payments still count but are marked late. If a round is still short after its deadline, anyone can resolve it: everyone who paid that round is refunded, non-payers are marked as defaulted, and the circle closes.\n\n")
	b.WriteString("After the last round everyone has paid in and taken out exactly the same amount, with no collector to trust and no interest.\n\n")
	b.WriteString(startLink("➕ Start a circle"))
	b.WriteString(" · Rules: 3 to 12 members, at least 0.001 GNOT each round, 1 minute to 92 days to fund each round (`roundMinutes`; 10080 is a week). Set `inviteOnly` to pick who may join.\n\n")

	b.WriteString("## 🟢 Open circles, seats available\n\n")
	if openIdx.Size() == 0 {
		b.WriteString("_No circle is taking members right now. Start one above!_\n\n")
	} else {
		b.WriteString("| Circle | Seats taken | Pays in per round | Pot per round | Organiser | |\n|---|---|---|---|---|---|\n")
		openIdx.ReverseIterateByOffset(0, homeListLimit, func(_ string, v any) bool {
			c := v.(*circle)
			b.WriteString("| " + circleLink(c) +
				" | " + susu.ProgressBar(len(c.members), c.size) + " " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.size) +
				" | " + gnot(c.contribution) +
				" | " + gnot(susu.PotSize(c.size, c.contribution)) +
				" | " + who(c.organiser) +
				" | " + joinCell(c) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## 🔄 Running circles\n\n")
	if activeIdx.Size() == 0 {
		b.WriteString("_No circle is running a round right now._\n\n")
	} else {
		b.WriteString("| Circle | Round | Paid this round | Pot so far | Collects this round | Due |\n|---|---|---|---|---|---|\n")
		activeIdx.ReverseIterateByOffset(0, homeListLimit, func(_ string, v any) bool {
			c := v.(*circle)
			to, _ := c.recipient()
			b.WriteString("| " + circleLink(c) +
				" | " + strconv.Itoa(c.round) + " of " + strconv.Itoa(c.size) +
				" | " + susu.ProgressBar(c.paidCount, c.size) + " " + strconv.Itoa(c.paidCount) + "/" + strconv.Itoa(c.size) +
				" | " + gnot(c.pot()) + " of " + gnot(susu.PotSize(c.size, c.contribution)) +
				" | " + who(to) + " | " + dueIn(c) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	done := 0
	var finished strings.Builder
	circles.ReverseIterateByOffset(0, recentlyDoneWindow, func(_ string, v any) bool {
		c := v.(*circle)
		switch c.status {
		case susu.StatusCompleted:
			finished.WriteString("- 🏁 " + circleLink(c) + ": " + strconv.Itoa(c.size) + " members each collected " +
				gnot(susu.PotSize(c.size, c.contribution)) + "\n")
			done++
		case susu.StatusDefaulted:
			finished.WriteString("- ⏰ " + circleLink(c) + ": round " + strconv.Itoa(c.resolved.round) +
				" missed its deadline; " + plural(len(c.refunds), "payment") + " refunded, " +
				plural(len(c.resolved.defaulters), "member") + " marked as defaulted\n")
			done++
		}
		return done >= recentlyDoneLimit
	})
	if done > 0 {
		b.WriteString("## Recently finished\n\n" + finished.String() + "\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("**Your circles:** open `" + webPath + ":u/<your address>`. ")
	b.WriteString("Every action is a normal transaction you sign yourself in gnoweb, Adena or `gnokey`.\n\n")
	b.WriteString("_SusuCircle is an independent community project. It is not affiliated with or endorsed by gno.land or its teams. Testnet coins only._\n")
	return b.String()
}

func renderCircle(c *circle) string {
	var b strings.Builder
	b.WriteString("[← All circles](" + webPath + ")\n\n")
	b.WriteString("# 🫙 " + susu.EscapeMarkdown(c.name) + "\n\n")
	b.WriteString(c.status.Emoji() + " **" + strings.ToUpper(c.status.String()) + "** · circle #" + c.num() +
		" · organised by " + who(c.organiser))
	if c.inviteOnly {
		b.WriteString(" · 🔒 invite only")
	}
	b.WriteString("\n\n")

	full := susu.PotSize(c.size, c.contribution)
	b.WriteString("| Each member pays | Time to pay each round | Members | Each member collects |\n|---|---|---|---|\n")
	b.WriteString("| " + gnot(c.contribution) + " | " + susu.FormatDuration(time.Duration(c.roundMinutes)*time.Minute) +
		" | " + strconv.Itoa(len(c.members)) + " of " + strconv.Itoa(c.size) +
		" | " + gnot(full) + " |\n\n")

	switch c.status {
	case susu.StatusOpen:
		b.WriteString("## Filling up: " + plural(c.size-len(c.members), "seat") + " left\n\n")
		b.WriteString(susu.ProgressBar(len(c.members), c.size) + "\n\n")
		b.WriteString("Round 1 starts as soon as the last seat is taken. Whoever joins next collects in round " +
			strconv.Itoa(len(c.members)+1) + ".\n\n")
		if c.inviteOnly {
			b.WriteString(actionLink("🙋 Take a seat (invited only)", "Join", "", "id", c.num()))
		} else {
			b.WriteString(actionLink("🙋 Take a seat", "Join", "", "id", c.num()))
		}
		b.WriteString(" · " + actionLink("Leave", "Leave", "", "id", c.num()) + " · " +
			actionLink("Cancel (organiser)", "Cancel", "", "id", c.num()) + "\n\n")
		if c.inviteOnly {
			renderInvites(&b, c)
		}
	case susu.StatusActive:
		to, _ := c.recipient()
		b.WriteString("## Round " + strconv.Itoa(c.round) + " of " + strconv.Itoa(c.size) + "\n\n")
		b.WriteString("**Pot:** " + susu.ProgressBar(c.paidCount, c.size) + " " + gnot(c.pot()) + " of " + gnot(full) +
			" (" + strconv.Itoa(c.paidCount) + "/" + strconv.Itoa(c.size) + " paid)\n\n")
		b.WriteString("**Collects this round:** " + who(to) + "\n\n")
		now := time.Now()
		overdue := susu.IsLate(now, c.deadline)
		if overdue {
			b.WriteString("**⏰ Overdue:** this round was due " + utc(c.deadline) + ", " +
				susu.FormatDuration(now.Sub(c.deadline)) + " ago.\n\n")
		} else {
			b.WriteString("**Pay by:** " + utc(c.deadline) + " (" + susu.FormatDuration(c.deadline.Sub(now)) + " left)\n\n")
		}
		b.WriteString("Waiting on " + plural(c.size-c.paidCount, "more payment") +
			". The pot is paid out automatically with the last one.\n\n")
		b.WriteString(actionLink("💸 Pay "+gnot(c.contribution)+" for round "+strconv.Itoa(c.round),
			"Deposit", strconv.FormatInt(c.contribution, 10)+susu.Denom, "id", c.num()))
		if len(c.history) == 0 {
			b.WriteString(" · " + actionLink("Cancel and refund (organiser)", "Cancel", "", "id", c.num()))
		}
		b.WriteString("\n\n")
		if overdue {
			b.WriteString("> Late payments still count, and the last one still pays the pot. If the round stays short, **anyone** can " +
				actionLink("⚖️ resolve it", "ResolveRound", "", "id", c.num()) +
				": every payment made this round goes back to whoever made it, anyone who has not paid is marked as defaulted, and the circle closes.\n\n")
		}
	case susu.StatusCompleted:
		b.WriteString("## 🏁 Complete\n\nEvery member paid " + gnot(c.contribution) + " in each of " + strconv.Itoa(c.size) +
			" rounds and collected " + gnot(full) + " once.\n\n")
	case susu.StatusCancelled:
		b.WriteString("## ⛔ Cancelled\n\nThe organiser closed this circle before anyone collected.")
		if len(c.refunds) == 0 {
			b.WriteString(" No coins were held, so nothing needed refunding.\n\n")
		} else {
			b.WriteString(" These contributions were returned:\n\n| Member | Refunded |\n|---|---|\n")
			for _, r := range c.refunds {
				b.WriteString("| " + who(r.member) + " | " + gnot(r.amount) + " |\n")
			}
			b.WriteString("\n")
		}
	case susu.StatusDefaulted:
		r := c.resolved
		b.WriteString("## ⏰ Closed after a missed deadline\n\n")
		b.WriteString("Round " + strconv.Itoa(r.round) + " was due " + utc(r.deadline) + " and was still short when " +
			who(r.by) + " resolved it at block " + strconv.FormatInt(r.height, 10) + " (" + utc(r.at) + ").\n\n")
		if len(c.refunds) == 0 {
			b.WriteString("Nobody had paid into that round, so nothing needed refunding.\n\n")
		} else {
			b.WriteString("| Refunded | Amount |\n|---|---|\n")
			for _, rf := range c.refunds {
				b.WriteString("| " + who(rf.member) + " | " + gnot(rf.amount) + " |\n")
			}
			b.WriteString("\n")
		}
		b.WriteString("**Defaulted:** ")
		for i, d := range r.defaulters {
			if i > 0 {
				b.WriteString(", ")
			}
			b.WriteString(who(d))
		}
		b.WriteString(". Earlier rounds were paid out in full and stay with their recipients.\n\n")
	}

	b.WriteString("## Members\n\n| Seat | Member | Reliability | Collects in | This round | Collected |\n|---|---|---|---|---|---|\n")
	for i, m := range c.members {
		round, _ := susu.PayoutRound(i, c.size)
		this := "–"
		if c.status == susu.StatusActive {
			switch {
			case c.paid[i] && c.late[i]:
				this = "🐢 paid late"
			case c.paid[i]:
				this = "✅ paid"
			case susu.IsLate(time.Now(), c.deadline):
				this = "⚠️ overdue"
			default:
				this = "⏳ due"
			}
		}
		if c.status == susu.StatusDefaulted {
			this = "–"
			for _, rf := range c.refunds {
				if rf.member == m {
					this = "↩️ refunded"
				}
			}
			for _, d := range c.resolved.defaulters {
				if d == m {
					this = "❌ defaulted"
				}
			}
		}
		got := "–"
		for _, p := range c.history {
			if p.recipient == m {
				got = "💰 " + gnot(p.amount)
			}
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + who(m) + " | " + badge(m) + " | round " + strconv.Itoa(round) +
			" | " + this + " | " + got + " |\n")
	}
	for i := len(c.members); i < c.size && c.status == susu.StatusOpen; i++ {
		b.WriteString("| " + strconv.Itoa(i+1) + " | _free seat_ | – | round " + strconv.Itoa(i+1) + " | – | – |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Round history\n\n")
	if len(c.history) == 0 {
		b.WriteString("_No pot has been paid out yet._\n")
	} else {
		b.WriteString("| Round | Paid to | Amount | Block | When (UTC) |\n|---|---|---|---|---|\n")
		for _, p := range c.history {
			b.WriteString("| " + strconv.Itoa(p.round) + " | " + who(p.recipient) + " | " + gnot(p.amount) +
				" | " + strconv.FormatInt(p.height, 10) + " | " + p.at.UTC().Format("2006-01-02 15:04") + " |\n")
		}
	}
	return b.String()
}

func renderMember(a address) string {
	var b strings.Builder
	b.WriteString("[← All circles](" + webPath + ")\n\n")
	b.WriteString("# Circles of " + label(a) + "\n\n")
	b.WriteString("`" + a.String() + "`\n\n")
	renderReliability(&b, a)

	ids := circlesOf(a)
	if len(ids) == 0 {
		b.WriteString("_Not in any circle yet._ " + startLink("Start one") +
			" or take a seat in an open circle on the [home page](" + webPath + ").\n")
		return b.String()
	}

	var paidIn, collected, due int64
	b.WriteString("| Circle | Status | Seat | Collects in | Now |\n|---|---|---|---|---|\n")
	for _, id := range ids {
		c := mustGetCircle(uint64(id))
		idx := c.memberIndex(a)
		if idx < 0 {
			continue
		}
		round, _ := susu.PayoutRound(idx, c.size)
		now := "–"
		switch c.status {
		case susu.StatusOpen:
			now = "waiting for " + strconv.Itoa(c.size-len(c.members)) + " more"
		case susu.StatusActive:
			if c.paid[idx] && c.late[idx] {
				now = "🐢 paid round " + strconv.Itoa(c.round) + " late"
			} else if c.paid[idx] {
				now = "✅ paid round " + strconv.Itoa(c.round)
			} else {
				now = "⏳ " + actionLink("pay "+gnot(c.contribution), "Deposit",
					strconv.FormatInt(c.contribution, 10)+susu.Denom, "id", c.num())
				due += c.contribution
				now += " · " + dueIn(c)
			}
			if idx == c.round-1 {
				now += " · 🎯 collects this round"
			}
		case susu.StatusDefaulted:
			now = "round " + strconv.Itoa(c.resolved.round) + " resolved"
			for _, d := range c.resolved.defaulters {
				if d == a {
					now = "❌ defaulted in round " + strconv.Itoa(c.resolved.round)
				}
			}
		}
		// Every finished round took one contribution from each member.
		paidIn += int64(len(c.history)) * c.contribution
		if c.status == susu.StatusActive && c.paid[idx] {
			paidIn += c.contribution
		}
		for _, p := range c.history {
			if p.recipient == a {
				collected += p.amount
			}
		}
		b.WriteString("| " + circleLink(c) + " | " + c.status.Emoji() + " " + c.status.String() +
			" | " + strconv.Itoa(idx+1) + " of " + strconv.Itoa(c.size) + " | round " + strconv.Itoa(round) + " | " + now + " |\n")
	}
	b.WriteString("\n**Paid in:** " + gnot(paidIn) + " · **Collected:** " + gnot(collected) + " · **Due now:** " + gnot(due) + "\n")
	return b.String()
}

// startLink pre-fills gnoweb's form for a new public, weekly circle.
func startLink(text string) string {
	return actionLink(text, "CreateCircle", "", "name", "", "size", "5", "contribution", "1000000",
		"roundMinutes", defaultRoundMinutes, "inviteOnly", "false")
}

// joinCell is the home page's join column: a link for public circles.
func joinCell(c *circle) string {
	if c.inviteOnly {
		return "🔒 invite only"
	}
	return actionLink("Take a seat", "Join", "", "id", c.num())
}

// dueIn says how long the current round has left, or that it is overdue.
func dueIn(c *circle) string {
	now := time.Now()
	if susu.IsLate(now, c.deadline) {
		return "⏰ overdue " + susu.FormatDuration(now.Sub(c.deadline))
	}
	return "in " + susu.FormatDuration(c.deadline.Sub(now))
}

func utc(t time.Time) string { return t.UTC().Format("2006-01-02 15:04") + " UTC" }

// badge is a member's reliability score as shown in tables.
func badge(a address) string {
	r := peekRecord(a)
	return susu.ReliabilityBadge(r.score())
}

func renderInvites(b *strings.Builder, c *circle) {
	b.WriteString("### 🔒 Invite list\n\n")
	b.WriteString("Only these addresses can take a seat. The organiser can " +
		actionLink("invite", "Invite", "", "id", c.num(), "addr", "") + " or " +
		actionLink("uninvite", "Uninvite", "", "id", c.num(), "addr", "") +
		" people while the circle is filling up.\n\n")
	if len(c.invited) == 0 {
		b.WriteString("_Nobody has been invited yet._\n\n")
		return
	}
	b.WriteString("| Invited | Reliability | Seat |\n|---|---|---|\n")
	for _, a := range c.invited {
		seat := "not joined yet"
		if idx := c.memberIndex(a); idx >= 0 {
			seat = "✅ seat " + strconv.Itoa(idx+1)
		}
		b.WriteString("| " + who(a) + " | " + badge(a) + " | " + seat + " |\n")
	}
	b.WriteString("\n")
}

func renderReliability(b *strings.Builder, a address) {
	r := peekRecord(a)
	b.WriteString("## Reliability: " + susu.ReliabilityBadge(r.score()) + "\n\n")
	if r.score() == susu.NoScore {
		b.WriteString("_No payments yet. A score appears after the first round this address pays into._\n\n")
		return
	}
	b.WriteString("| ✅ On time | 🐢 Late | ❌ Defaulted | Circles started |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(r.onTime) + " | " + strconv.Itoa(r.late) + " | " + strconv.Itoa(r.defaulted) +
		" | " + strconv.Itoa(r.circles) + " |\n\n")
	b.WriteString("_On time counts 1, late ½, a default 0, over every contribution this address has owed in any circle._\n\n")
}
