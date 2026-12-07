package questboard

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	router   *mux.Router
	homeLink string
)

func init() {
	homeLink = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("quest/{id}", renderQuest)
	router.HandleFunc("u/{addr}", renderProfile)
	router.HandleFunc("leaderboard", renderLeaderboard)
	router.HandleFunc("archive", renderArchive)
	router.HandleFunc("post", renderPost)
	router.HandleFunc("help", renderHelp)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# 🕯️ Nothing here\n\nThe innkeeper shrugs. Try the " + link("notice board", "") + ".\n")
	})
}

func Render(path string) string {
	return router.Render(path)
}

func link(text, sub string) string {
	if sub == "" {
		return "[" + text + "](" + homeLink + ")"
	}
	return "[" + text + "](" + homeLink + ":" + sub + ")"
}

func questLink(q *Quest) string {
	return "[" + sanitize.InlineText(q.Title) + "](" + homeLink + ":quest/" + strconv.Itoa(int(q.ID)) + ")"
}

func shortAddr(who address) string {
	s := who.String()
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func userLink(who address) string {
	return "[" + shortAddr(who) + "](" + homeLink + ":u/" + who.String() + ")"
}

func gnot(ugnot int64) string {
	whole := ugnot / ugnotPerGNOT
	frac := ugnot % ugnotPerGNOT
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+ugnotPerGNOT, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func humanDuration(d time.Duration) string {
	if d < 0 {
		d = -d
	}
	days := int(d / (24 * time.Hour))
	hours := int((d % (24 * time.Hour)) / time.Hour)
	minutes := int((d % time.Hour) / time.Minute)
	switch {
	case days > 0:
		return ufmt.Sprintf("%dd %dh", days, hours)
	case hours > 0:
		return ufmt.Sprintf("%dh %dm", hours, minutes)
	}
	return ufmt.Sprintf("%dm", minutes)
}

func whenText(q *Quest, now time.Time) string {
	switch q.PhaseAt(now) {
	case PhaseOpen:
		return "closes in " + humanDuration(q.Deadline.Sub(now))
	case PhaseJudging:
		return "patron picks a winner, " + humanDuration(q.Deadline.Add(awardGrace).Sub(now)) + " left"
	case PhaseRefundable:
		return "expired, refundable"
	}
	return q.ClosedAt.UTC().Format("2006-01-02")
}

func phaseBadge(p Phase) string {
	switch p {
	case PhaseOpen:
		return "🟢 Open"
	case PhaseJudging:
		return "⚖️ Judging"
	case PhaseRefundable:
		return "⌛ Refundable"
	case PhaseAwarded:
		return "🏅 Awarded"
	case PhaseCancelled:
		return "🚫 Cancelled"
	case PhaseRefunded:
		return "↩️ Refunded"
	}
	return string(p)
}

func collectQuests(filter func(q *Quest) bool) []*Quest {
	var out []*Quest
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if filter(q) {
			out = append(out, q)
		}
		return false
	})
	return out
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func questTable(list []*Quest, now time.Time) string {
	var b strings.Builder
	b.WriteString("| # | Quest | Reward | Status |\n")
	b.WriteString("|---|-------|-------:|--------|\n")
	for _, q := range list {
		b.WriteString(ufmt.Sprintf("| %s | %s | **%s** | %s · %s · %s, %s |\n",
			strconv.Itoa(int(q.ID)), questLink(q), gnot(q.Pot), phaseBadge(q.PhaseAt(now)), whenText(q, now),
			plural(len(q.Backings), "backer", "backers"), plural(len(q.Submissions), "entry", "entries")))
	}
	return b.String()
}

func sortedProfiles() []*Profile {
	var list []*Profile
	profiles.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Profile)
		if p.XP > 0 {
			list = append(list, p)
		}
		return false
	})
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && ranksAbove(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

func ranksAbove(a, b *Profile) bool {
	if a.XP != b.XP {
		return a.XP > b.XP
	}
	return a.Earned > b.Earned
}

func leaderboardTable(limit int) string {
	list := sortedProfiles()
	if len(list) == 0 {
		return "*No heroes yet. Win the first quest and your name goes on the wall.*\n"
	}
	var b strings.Builder
	b.WriteString("| Rank | Adventurer | Title | XP | Quests won | Earned |\n")
	b.WriteString("|-----:|------------|-------|---:|-----------:|-------:|\n")
	for i, p := range list {
		if limit > 0 && i >= limit {
			break
		}
		r := rankFor(p.XP)
		b.WriteString(ufmt.Sprintf("| %d | %s | %s %s | %d | %d | %s |\n",
			i+1, userLink(p.Address), r.Badge, r.Title, p.XP, p.QuestsWon, gnot(p.Earned)))
	}
	return b.String()
}

func postLink(label string) string {
	return "[" + label + "](" + txlink.NewLink("PostQuest").AddArgs("days", "7").SetSend("1000000ugnot").URL() + ")"
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	open := collectQuests(func(q *Quest) bool {
		p := q.PhaseAt(now)
		return p == PhaseOpen || p == PhaseJudging
	})
	stale := collectQuests(func(q *Quest) bool { return q.PhaseAt(now) == PhaseRefundable })
	done := collectQuests(func(q *Quest) bool { return q.Status == StatusAwarded })

	res.Write("# 🍺 Questboard\n\n")
	res.Write("*The tavern notice board for crowdfunded on-chain quests.*\n\n")
	res.Write("Pin a quest with a GNOT reward, let anyone chip in to grow the pot, and pay the adventurer who gets it done. ")
	res.Write("Every coin waits in this realm's escrow until the patron awards an entry, and flows back to each backer if the quest is cancelled or goes stale.\n\n")
	res.Write(ufmt.Sprintf("> 📜 **%d** quests on the board · 💰 **%s** in escrow · 🏅 **%s** paid to adventurers · ↩️ **%s** refunded\n\n",
		quests.Size(), gnot(escrowed), gnot(paidOut), gnot(refunded)))
	res.Write(postLink("📜 Post a quest") + " · " + link("🏆 Leaderboard", "leaderboard") + " · " +
		link("📚 Archive", "archive") + " · " + link("❓ How it works", "help") + "\n\n")

	res.Write("## 📌 Open quests\n\n")
	if len(open) == 0 {
		res.Write("*The board is empty. " + postLink("Pin the first quest") + ".*\n\n")
	} else {
		res.Write(questTable(open, now) + "\n")
	}

	if len(stale) > 0 {
		res.Write("## ⌛ Waiting for a refund\n\n")
		res.Write("Anyone can trigger the refund; every backer gets their coins back.\n\n")
		res.Write(questTable(stale, now) + "\n")
	}

	res.Write("## 🏅 Recently completed\n\n")
	if len(done) == 0 {
		res.Write("*No quest has been completed yet.*\n\n")
	} else {
		for i, q := range done {
			if i >= recentListLimit {
				break
			}
			res.Write(ufmt.Sprintf("- %s: %s claimed **%s**\n", questLink(q), userLink(q.Winner), gnot(q.Pot)))
		}
		res.Write("\n")
	}

	res.Write("## 🏆 Hall of heroes\n\n")
	res.Write(leaderboardTable(5) + "\n")
}

func renderQuest(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil {
		res.Write("# Quest not found\n\n" + link("← Back to the board", "") + "\n")
		return
	}
	q, ok := getQuest(id)
	if !ok {
		res.Write("# Quest not found\n\n" + link("← Back to the board", "") + "\n")
		return
	}
	now := time.Now()
	phase := q.PhaseAt(now)
	idStr := strconv.Itoa(id)

	res.Write(link("← Back to the board", "") + "\n\n")
	res.Write("# 📜 " + sanitize.InlineText(q.Title) + "\n\n")
	res.Write(ufmt.Sprintf("**%s** · reward **%s** · %s\n\n", phaseBadge(phase), gnot(q.Pot), whenText(q, now)))
	res.Write("| Patron | Posted | Deadline (UTC) | Backers | Entries |\n|---|---|---|---:|---:|\n")
	res.Write(ufmt.Sprintf("| %s | %s | %s | %d | %d |\n\n", userLink(q.Patron),
		q.Created.UTC().Format("2006-01-02 15:04"), q.Deadline.UTC().Format("2006-01-02 15:04"),
		len(q.Backings), len(q.Submissions)))

	if q.Details != "" {
		res.Write("## The task\n\n" + sanitize.Blockquote(q.Details) + "\n\n")
	}

	switch phase {
	case PhaseOpen:
		res.Write("## Take the quest\n\n")
		res.Write("Do the work, then post a link to your proof (a PR, a deployed realm, a doc…). You can update your entry until the deadline.\n\n")
		res.Write("<gno-form exec=\"Submit\">\n")
		res.Write("  <gno-input name=\"id\" type=\"number\" value=\"" + idStr + "\" description=\"Quest number\" />\n")
		res.Write("  <gno-input name=\"proof\" placeholder=\"https://github.com/you/your-pr\" description=\"Link to your proof\" />\n")
		res.Write("  <gno-input name=\"note\" placeholder=\"Short note for the patron (optional)\" />\n")
		res.Write("</gno-form>\n\n")
		res.Write("**Want this done too?** [💰 Add 1 GNOT to the reward](" + txlink.NewLink("Fund").AddArgs("id", idStr).SetSend("1000000ugnot").URL() + ")")
		if len(q.Submissions) == 0 {
			res.Write(" · Patron: [🚫 cancel and refund everyone](" + txlink.NewLink("Cancel").AddArgs("id", idStr).URL() + ")")
		}
		res.Write("\n\n")
	case PhaseJudging:
		res.Write("> ⚖️ Entries are closed. The patron has until " + q.Deadline.Add(awardGrace).UTC().Format("2006-01-02 15:04") +
			" UTC to award one entry. After that anyone can refund the backers.\n\n")
	case PhaseRefundable:
		res.Write("> ⌛ This quest expired without a winner. [↩️ Refund all backers](" + txlink.NewLink("Refund").AddArgs("id", idStr).URL() + ")\n\n")
	case PhaseAwarded:
		res.Write("> 🏅 Won by " + userLink(q.Winner) + ", who received **" + gnot(q.Pot) + "**.\n\n")
	}

	res.Write("## ⚔️ Entries\n\n")
	if len(q.Submissions) == 0 {
		res.Write("*No entries yet.*\n\n")
	} else {
		canAward := phase == PhaseOpen || phase == PhaseJudging
		for _, s := range q.Submissions {
			line := "- " + userLink(s.Adventurer) + ": [proof](" + sanitize.URL(s.Proof) + ")"
			if s.Note != "" {
				line += " — " + sanitize.InlineText(s.Note)
			}
			if q.Status == StatusAwarded && s.Adventurer == q.Winner {
				line += " 🏅"
			}
			if canAward {
				line += " · [award](" + txlink.NewLink("Award").AddArgs("id", idStr, "adventurer", s.Adventurer.String()).URL() + ")"
			}
			res.Write(line + "\n")
		}
		res.Write("\n")
	}

	res.Write("## 💰 Backers\n\n")
	for _, bk := range q.Backings {
		res.Write("- " + userLink(bk.Backer) + ": " + gnot(bk.Amount) + "\n")
	}
	res.Write("\n")
}

func renderProfile(res *mux.ResponseWriter, req *mux.Request) {
	who := address(req.GetVar("addr"))
	res.Write(link("← Back to the board", "") + "\n\n")
	if !who.IsValid() {
		res.Write("# Unknown adventurer\n")
		return
	}
	p, ok := peekProfile(who)
	if !ok {
		p = &Profile{Address: who}
	}
	r := rankFor(p.XP)
	res.Write("# " + r.Badge + " Adventurer " + shortAddr(who) + "\n\n")
	res.Write(sanitize.InlineCode(who.String()) + "\n\n")
	res.Write("**" + r.Title + "** · " + strconv.FormatInt(p.XP, 10) + " XP")
	if next, ok := nextRank(p.XP); ok {
		res.Write(ufmt.Sprintf(" · %d XP to %s %s", next.MinXP-p.XP, next.Badge, next.Title))
	}
	if t := patronTitle(p.Renown); t != "" {
		res.Write(" · 🎗️ " + t)
	}
	res.Write("\n\n")
	res.Write("| Quests won | Earned | Entries | Quests posted | Backed | Renown |\n|---:|---:|---:|---:|---:|---:|\n")
	res.Write(ufmt.Sprintf("| %d | %s | %d | %d | %s | %d |\n\n", p.QuestsWon, gnot(p.Earned), p.Entries, p.QuestsPosted, gnot(p.Backed), p.Renown))

	won := collectQuests(func(q *Quest) bool { return q.Status == StatusAwarded && q.Winner == who })
	posted := collectQuests(func(q *Quest) bool { return q.Patron == who })
	if len(won) > 0 {
		res.Write("## 🏅 Quests won\n\n" + questTable(won, time.Now()) + "\n")
	}
	if len(posted) > 0 {
		res.Write("## 📜 Quests posted\n\n" + questTable(posted, time.Now()) + "\n")
	}
}

func renderLeaderboard(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(link("← Back to the board", "") + "\n\n")
	res.Write("# 🏆 Hall of heroes\n\n")
	res.Write("Adventurers earn **50 XP per quest won plus 1 XP per 0.02 GNOT** of reward. Backers earn renown when the quests they fund are completed.\n\n")
	res.Write(leaderboardTable(0) + "\n")
	res.Write("### Ranks\n\n")
	for _, r := range ranks {
		res.Write(ufmt.Sprintf("- %s **%s**: %d XP\n", r.Badge, r.Title, r.MinXP))
	}
}

func renderArchive(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(link("← Back to the board", "") + "\n\n")
	res.Write("# 📚 Archive\n\n")
	closed := collectQuests(func(q *Quest) bool { return q.Status != StatusOpen })
	if len(closed) == 0 {
		res.Write("*No closed quests yet.*\n")
		return
	}
	res.Write(questTable(closed, time.Now()))
}

func renderPost(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(link("← Back to the board", "") + "\n\n")
	res.Write("# 📜 Post a quest\n\n")
	res.Write("Open the " + postLink("PostQuest action") + " and fill in:\n\n")
	res.Write("- **title**: one line, up to 80 characters\n- **details**: what done looks like, up to 2000 characters\n- **days**: how long adventurers have, 1 to 90\n- **send**: the reward in ugnot, at least 100000ugnot (0.1 GNOT)\n")
}

func renderHelp(res *mux.ResponseWriter, req *mux.Request) {
	res.Write(link("← Back to the board", "") + "\n\n")
	res.Write("# ❓ How Questboard works\n\n")
	res.Write("1. **Post.** A patron calls `PostQuest(title, details, days)` and sends the reward (min 0.1 GNOT). The coins stay in this realm.\n")
	res.Write("2. **Back.** Anyone who wants the same thing calls `Fund(id)` with extra GNOT. The pot grows and every backer is tracked.\n")
	res.Write("3. **Enter.** Adventurers call `Submit(id, proof, note)` with an http(s) link before the deadline. Re-submitting replaces your entry.\n")
	res.Write("4. **Award.** The patron calls `Award(id, adventurer)` up to 3 days after the deadline. The whole pot goes to the winner, who earns XP.\n")
	res.Write("5. **Refund.** With no entries the patron can `Cancel(id)` at any time. If the quest expires without an award, anyone can call `Refund(id)` and each backer gets back exactly what they put in.\n\n")
	res.Write("### Lifecycle\n\n")
	res.Write("```\nOpen\n ├─ Award ───────────────▶ Awarded\n ├─ Cancel (no entries) ─▶ Cancelled\n └─ deadline ─▶ Judging (3 days)\n                 ├─ Award ─────▶ Awarded\n                 └─ no award ──▶ Refundable ─ Refund ─▶ Refunded\n```\n\n")
	res.Write("### For other realms\n\n")
	res.Write("Read-only helpers: `QuestCount()`, `QuestSummary(id)`, `ProfileSummary(addr)`, `Totals()`.\n\n")
	res.Write("Quest ids on this board are sequential; the next one will be **#" + strconv.Itoa(int(questIDs)+1) + "**.\n")
}
