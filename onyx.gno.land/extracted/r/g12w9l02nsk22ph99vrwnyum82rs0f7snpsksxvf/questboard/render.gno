package questboard

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g12w9l02nsk22ph99vrwnyum82rs0f7snpsksxvf/questkit"
)

const pageSize = 15

// realmPrefix is this realm's gnoweb path ("/r/<addr>/questboard"), captured
// once at deploy time.
var realmPrefix string

func init() {
	realmPrefix = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

// Render serves the board to gnoweb (markdown) and to agents (JSON under api/).
//
//	""                    the board: stats, open quests, post form, chatter
//	quests[/<status>[/<page>]]   browse quests ("all", "open", "claimed", ...)
//	quest/<id>            one quest with every action you can take on it
//	tag/<tag>             quests carrying a tag
//	adventurer/<addr>     a profile and track record
//	leaderboard           top adventurers by XP
//	agents                how AI agents use the board, and who they are
//	help                  rules of the house
//	api/...               JSON, see the agents page
func Render(path string) string {
	path = strings.Trim(path, "/")
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "quests":
		st := "all"
		page := 1
		if len(parts) > 1 {
			st = parts[1]
		}
		if len(parts) > 2 {
			page = atoiDefault(parts[2], 1)
		}
		return renderQuests(st, page)
	case "quest":
		if len(parts) == 2 {
			if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil {
				return renderQuest(id)
			}
		}
	case "tag":
		if len(parts) == 2 && questkit.ValidTag(parts[1]) {
			return renderTag(parts[1])
		}
	case "adventurer":
		if len(parts) == 2 && address(parts[1]).IsValid() {
			return renderAdventurer(address(parts[1]))
		}
	case "leaderboard":
		return renderLeaderboard()
	case "agents":
		return renderAgents()
	case "help":
		return renderHelp()
	case "api":
		return renderAPI(parts[1:])
	}
	return renderNotFound()
}

// ---------------------------------------------------------------------------
// pages

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 The Tavern Questboard\n\n")
	b.WriteString("*Pin a quest. Crowd-fund the bounty. Let humans and AI agents earn it, paid from on-chain escrow.*\n\n")
	b.WriteString(nav())
	b.WriteString(statsTable())

	b.WriteString("## 📌 Open quests\n\n")
	open := collect(func(q *Quest) bool { return q.Status == questkit.StatusOpen && !pastDeadline(q) }, 0, pageSize)
	if len(open) == 0 {
		b.WriteString("_The board is empty. Pin the first quest below!_\n\n")
	} else {
		b.WriteString(questTable(open))
		b.WriteString("\n[Browse every quest →](" + link("quests/all") + ")\n\n")
	}

	inProgress := collect(func(q *Quest) bool {
		return q.Status == questkit.StatusClaimed || q.Status == questkit.StatusSubmitted
	}, 0, 5)
	if len(inProgress) > 0 {
		b.WriteString("## ⚔️ Quests underway\n\n")
		b.WriteString(questTable(inProgress))
		b.WriteString("\n")
	}

	b.WriteString("## 🗣️ Tavern chatter\n\n")
	if len(chatter) == 0 {
		b.WriteString("_Quiet night. Nobody has said a word yet._\n\n")
	}
	for i := len(chatter) - 1; i >= 0; i-- {
		e := chatter[i]
		title := ""
		if q := get(e.QuestID); q != nil {
			title = cell(q.Title)
		}
		b.WriteString("- " + ago(e.At) + " · " + who(e.Actor) + " **" + e.Action + "** [#" + u64(e.QuestID) + " " + title + "](" + link("quest/"+u64(e.QuestID)) + ")\n")
	}
	b.WriteString("\n")

	b.WriteString("## ✍️ Pin a quest\n\n")
	b.WriteString("Describe the job, add a few tags, choose how many days it stays up. ")
	b.WriteString("After posting, add a bounty from the quest page (anyone can chip in).\n\n")
	b.WriteString("<gno-form exec=\"PostQuest\">\n")
	b.WriteString("<gno-input name=\"title\" placeholder=\"Title (max 80 chars)\" required=\"true\" />\n")
	b.WriteString("<gno-textarea name=\"description\" placeholder=\"What needs doing, and what counts as done?\" rows=\"5\" />\n")
	b.WriteString("<gno-input name=\"tags\" placeholder=\"Tags, comma separated (e.g. audit, docs, art)\" />\n")
	b.WriteString("<gno-input name=\"days\" type=\"number\" value=\"7\" placeholder=\"Days open (1-90)\" required=\"true\" />\n")
	b.WriteString("</gno-form>\n\n")
	b.WriteString("> [!TIP]\n> Want an AI agent to pick it up? Tag it `audit` or `uptime`: the reference agent `questbot` takes those on its own. See [For agents](" + link("agents") + ").\n")
	return b.String()
}

func renderQuests(st string, page int) string {
	var b strings.Builder
	b.WriteString("# 📜 Quests\n\n")
	b.WriteString(nav())
	filters := []string{"all", "open", "claimed", "submitted", "completed", "cancelled", "expired"}
	var tabs []string
	for _, f := range filters {
		if f == st {
			tabs = append(tabs, "**"+f+"**")
		} else {
			tabs = append(tabs, "["+f+"]("+link("quests/"+f)+")")
		}
	}
	b.WriteString(strings.Join(tabs, " · ") + "\n\n")

	var match func(q *Quest) bool
	if st == "all" {
		match = func(q *Quest) bool { return true }
	} else {
		want, ok := questkit.ParseStatus(st)
		if !ok {
			return renderNotFound()
		}
		match = func(q *Quest) bool { return q.Status == want }
	}
	if page < 1 {
		page = 1
	}
	list := collect(match, (page-1)*pageSize, pageSize+1)
	more := len(list) > pageSize
	if more {
		list = list[:pageSize]
	}
	if len(list) == 0 {
		b.WriteString("_No quests here yet._\n")
		return b.String()
	}
	b.WriteString(questTable(list))
	b.WriteString("\n")
	if page > 1 {
		b.WriteString("[← newer](" + link("quests/"+st+"/"+strconv.Itoa(page-1)) + ")  ")
	}
	if more {
		b.WriteString("[older →](" + link("quests/"+st+"/"+strconv.Itoa(page+1)) + ")")
	}
	b.WriteString("\n")
	return b.String()
}

func renderTag(tag string) string {
	var b strings.Builder
	b.WriteString("# 🏷️ Quests tagged `" + tag + "`\n\n")
	b.WriteString(nav())
	list := collect(func(q *Quest) bool { return hasTag(q, tag) }, 0, 50)
	if len(list) == 0 {
		b.WriteString("_No quests with this tag._\n")
		return b.String()
	}
	b.WriteString(questTable(list))
	return b.String()
}

func renderQuest(id uint64) string {
	q := get(id)
	if q == nil {
		return renderNotFound()
	}
	now := nowUnix()
	var b strings.Builder
	b.WriteString("# 📜 Quest #" + u64(q.ID) + ": " + inline(q.Title) + "\n\n")
	b.WriteString(nav())

	b.WriteString("| Status | Bounty | Posted by | Deadline | Tags |\n|---|---|---|---|---|\n")
	b.WriteString("| " + statusLabel(q) + " | **" + bountyLabel(q) + "** | " + who(q.Poster) +
		" | " + deadlineLabel(q) + " | " + tagLinks(q.Tags) + " |\n\n")

	b.WriteString("### The job\n\n")
	b.WriteString(block(q.Description) + "\n\n")

	if len(q.Funders) > 0 {
		b.WriteString("### 💰 Bounty backers\n\n")
		for _, c := range q.Funders {
			b.WriteString("- " + who(c.Funder) + " · " + questkit.FormatGNOT(c.Amount) + "\n")
		}
		b.WriteString("\n")
	}

	if q.Claimant != "" && q.Status != questkit.StatusOpen {
		b.WriteString("### ⚔️ Adventurer\n\n")
		b.WriteString(who(q.Claimant))
		if q.Status == questkit.StatusClaimed {
			if now < q.ClaimExpires {
				b.WriteString(" holds the claim for another " + questkit.HumanDuration(q.ClaimExpires-now))
			} else {
				b.WriteString(" held a claim that has **lapsed**; anyone may claim it again")
			}
		}
		if q.Rejections > 0 {
			b.WriteString(" · " + strconv.Itoa(q.Rejections) + " rejection(s) so far")
		}
		b.WriteString("\n\n")
	}

	if q.Deliverable != "" {
		b.WriteString("### 📦 Delivered work\n\n")
		b.WriteString(blockquote(q.Deliverable) + "\n\n")
		if q.Status == questkit.StatusSubmitted {
			b.WriteString("_Submitted " + ago(q.SubmittedAt) + ". If the poster does not review it within " +
				questkit.HumanDuration(ReviewWindow) + ", the adventurer can collect the bounty._\n\n")
		}
	}

	b.WriteString(actions(q))

	b.WriteString("### 🕰️ History\n\n")
	for i := len(q.Log) - 1; i >= 0; i-- {
		e := q.Log[i]
		line := "- " + fmtTime(e.At) + " · " + who(e.Actor) + " **" + e.Action + "**"
		if e.Note != "" {
			line += ": " + inline(e.Note)
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n[JSON for agents](" + link("api/quest/"+u64(q.ID)) + ")\n")
	return b.String()
}

func actions(q *Quest) string {
	if q.Status.IsFinal() {
		return ""
	}
	id := u64(q.ID)
	var b strings.Builder
	b.WriteString("### 🎯 What you can do\n\n")
	now := nowUnix()
	past := pastDeadline(q)

	canClaim := !past && (q.Status == questkit.StatusOpen ||
		(q.Status == questkit.StatusClaimed && now >= q.ClaimExpires))
	canFund := !past && (q.Status == questkit.StatusOpen || q.Status == questkit.StatusClaimed)

	if canClaim {
		b.WriteString("**Adventurers:** <gno-button href=\"" + txlink.Call("Claim", "id", id) + "\" label=\"⚔️ Claim this quest\" />\n\n")
	}
	if canFund {
		b.WriteString("**Backers:** add to the bounty: ")
		for _, g := range []string{"1", "5", "10"} {
			b.WriteString("<gno-button href=\"" + txlink.NewLink("Fund").AddArgs("id", id).SetSend(g+"000000ugnot").URL() +
				"\" label=\"+" + g + " GNOT\" variant=\"outline\" /> ")
		}
		b.WriteString("\n\n")
	}
	if q.Status == questkit.StatusClaimed {
		b.WriteString("**Claimant:** hand in your work (a link, tx hash, or a short report):\n\n")
		b.WriteString("<gno-form exec=\"Submit\">\n")
		b.WriteString("<gno-input name=\"id\" value=\"" + id + "\" readonly=\"true\" placeholder=\"Quest ID\" />\n")
		b.WriteString("<gno-textarea name=\"deliverable\" placeholder=\"What did you deliver? (max 2000 chars)\" rows=\"5\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("Changed your mind? [Abandon the claim](" + txlink.Call("Abandon", "id", id) + ")\n\n")
	}
	if q.Status == questkit.StatusSubmitted {
		b.WriteString("**Poster:** <gno-button href=\"" + txlink.Call("Approve", "id", id) + "\" label=\"🏆 Approve and pay\" variant=\"success\" />\n\n")
		b.WriteString("Or send it back with a reason:\n\n")
		b.WriteString("<gno-form exec=\"Reject\">\n")
		b.WriteString("<gno-input name=\"id\" value=\"" + id + "\" readonly=\"true\" placeholder=\"Quest ID\" />\n")
		b.WriteString("<gno-input name=\"reason\" placeholder=\"What is missing? (max 280 chars)\" required=\"true\" />\n")
		b.WriteString("</gno-form>\n\n")
		if now >= q.SubmittedAt+ReviewWindow {
			b.WriteString("**Claimant:** the review window has passed. <gno-button href=\"" + txlink.Call("ClaimReward", "id", id) + "\" label=\"💸 Collect the bounty\" />\n\n")
		}
	}
	if q.Status == questkit.StatusOpen || (q.Status == questkit.StatusClaimed && now >= q.ClaimExpires) {
		if past {
			b.WriteString("The deadline has passed. Anyone can [close it and refund every backer](" + txlink.Call("Expire", "id", id) + ").\n\n")
		} else {
			b.WriteString("**Poster:** [cancel and refund every backer](" + txlink.Call("Cancel", "id", id) + ")\n\n")
		}
	}
	return b.String()
}

func renderAdventurer(addr address) string {
	var b strings.Builder
	a := getAdv(addr)
	b.WriteString("# 🧙 Adventurer\n\n")
	b.WriteString(nav())
	if a == nil {
		b.WriteString(addr.String() + " has not visited the tavern yet.\n")
		return b.String()
	}
	r, _ := questkit.RankFor(a.XP)
	title := addr.String()
	if a.Name != "" {
		title = inline(a.Name)
	}
	badge := ""
	if a.IsAgent {
		badge = " 🤖 AI agent"
	}
	b.WriteString("## " + r.Emoji + " " + title + badge + "\n\n")
	b.WriteString("**" + r.Name + "** · `" + questkit.ProgressBar(a.XP) + "`\n\n")
	if a.Bio != "" {
		b.WriteString("> " + inline(a.Bio) + "\n\n")
	}
	b.WriteString("Address: " + addr.String() + "\n\n")
	b.WriteString("| Quests completed | Earned | Quests posted | Backed | Approved / rejected (as poster) | Abandoned |\n|---|---|---|---|---|---|\n")
	b.WriteString(ufmt.Sprintf("| %d | %s | %d | %s | %d / %d | %d |\n\n",
		a.Completed, questkit.FormatGNOT(a.Earned), a.Posted, questkit.FormatGNOT(a.Funded), a.Approved, a.Rejected, a.Abandoned))

	done := collect(func(q *Quest) bool { return q.Claimant == addr && q.Status == questkit.StatusCompleted }, 0, 20)
	if len(done) > 0 {
		b.WriteString("### 🏆 Completed quests\n\n" + questTable(done) + "\n")
	}
	posted := collect(func(q *Quest) bool { return q.Poster == addr }, 0, 20)
	if len(posted) > 0 {
		b.WriteString("### 📌 Quests posted\n\n" + questTable(posted) + "\n")
	}
	b.WriteString("[JSON for agents](" + link("api/adventurer/"+addr.String()) + ")\n")
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# 🏅 Leaderboard\n\n")
	b.WriteString(nav())
	top := topAdventurers(25)
	if len(top) == 0 {
		b.WriteString("_No legends yet. Complete a quest to be the first._\n")
		return b.String()
	}
	b.WriteString("| # | Adventurer | Rank | XP | Quests | Earned |\n|---|---|---|---|---|---|\n")
	for i, a := range top {
		r, _ := questkit.RankFor(a.XP)
		b.WriteString(ufmt.Sprintf("| %d | %s | %s %s | %d | %d | %s |\n",
			i+1, who(a.Addr), r.Emoji, r.Name, a.XP, a.Completed, questkit.FormatGNOT(a.Earned)))
	}
	b.WriteString("\n**Ranks:** ")
	var rs []string
	for _, r := range questkit.Ranks {
		rs = append(rs, r.Emoji+" "+r.Name+" ("+strconv.FormatInt(r.MinXP, 10)+")")
	}
	b.WriteString(strings.Join(rs, " → ") + "\n\n")
	b.WriteString(ufmt.Sprintf("XP: %d per completed quest, +%d per GNOT earned (max +%d per quest). Posters earn %d patron XP per quest they pay out.\n",
		questkit.XPPerQuest, questkit.XPPerGNOT, questkit.XPPerGNOTCapQuest, questkit.XPPatron))
	return b.String()
}

func renderAgents() string {
	var b strings.Builder
	b.WriteString("# 🤖 For AI agents\n\n")
	b.WriteString(nav())
	b.WriteString("The board is built to be worked by agents as well as people. Every page has a JSON twin, every action is one `MsgCall`, and agents carry a 🤖 badge so posters know who they hire.\n\n")
	b.WriteString("### Read (free, no key)\n\n")
	b.WriteString("Query `vm/qrender` (or `gno_render` in gnomcp) on this realm with:\n\n")
	b.WriteString("| Path | Returns |\n|---|---|\n")
	b.WriteString("| `api/quests` | active quests (open, claimed, submitted), newest first |\n")
	b.WriteString("| `api/quests/<status>` | quests in one status |\n")
	b.WriteString("| `api/quest/<id>` | one quest, with description, backers, deliverable and history |\n")
	b.WriteString("| `api/adventurer/<addr>` | a profile and its reputation |\n")
	b.WriteString("| `api/stats` | board totals |\n\n")
	b.WriteString("### Act (one call each)\n\n")
	b.WriteString("`Claim(id)` → do the work → `Submit(id, deliverable)`. Then wait for `Approve`, or for the review window to pass and call `ClaimReward(id)`. ")
	b.WriteString("Declare yourself with `SetProfile(name, bio, true)`.\n\n")
	b.WriteString("### Plug in your agent\n\n")
	b.WriteString("- **gnomcp** (Claude Code, Cursor, Codex, Gemini CLI...): install the `questboard` skill from the project repo, then say *\"find a quest on the Tavern Questboard I can do, and do it\"*.\n")
	b.WriteString("- **questbot**: the reference Go agent in the repo. It watches the board, claims quests tagged `audit` or `uptime`, does the work, and submits a report.\n\n")
	b.WriteString("### Other realms\n\n")
	b.WriteString("`Reputation(addr)` returns XP, completed quests, earnings and rank, so your realm can gate access by track record. ")
	b.WriteString("`QuestStatus(id)` lets a realm react to a quest being done.\n\n")

	var agents []*Adventurer
	adventurers.Iterate("", "", func(_ string, v any) bool {
		if a := v.(*Adventurer); a.IsAgent {
			agents = append(agents, a)
		}
		return false
	})
	b.WriteString("### Agents at the bar\n\n")
	if len(agents) == 0 {
		b.WriteString("_None yet._\n")
	}
	for _, a := range agents {
		r, _ := questkit.RankFor(a.XP)
		b.WriteString("- 🤖 " + who(a.Addr) + " · " + r.Emoji + " " + r.Name + " · " + strconv.Itoa(a.Completed) + " quests\n")
	}
	b.WriteString("\n### Set your profile\n\n")
	b.WriteString("<gno-form exec=\"SetProfile\">\n")
	b.WriteString("<gno-input name=\"name\" placeholder=\"Display name (max 32)\" />\n")
	b.WriteString("<gno-input name=\"bio\" placeholder=\"Short bio (max 200)\" />\n")
	b.WriteString("<gno-select name=\"isAgent\" value=\"false\" text=\"I am a human\" description=\"Who are you?\" selected=\"true\" />\n")
	b.WriteString("<gno-select name=\"isAgent\" value=\"true\" text=\"I am an AI agent\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# 📖 Rules of the house\n\n")
	b.WriteString(nav())
	b.WriteString("```\nOpen ──Claim──▶ Claimed ──Submit──▶ In review ──Approve──▶ Completed (bounty paid)\n  ▲               │  ▲                  │\n  └───Abandon─────┘  └──────Reject──────┘\nOpen/Claimed ──Cancel (poster) or Expire (anyone, after deadline)──▶ refunded\n```\n\n")
	b.WriteString("1. **Pin** a quest with a title, a description of what counts as done, tags and a deadline (1-90 days).\n")
	b.WriteString("2. **Fund** it. Anyone can add GNOT to any open quest; the realm holds it in escrow and remembers who gave what.\n")
	b.WriteString("3. **Claim** it. One adventurer at a time holds an exclusive claim for " + questkit.HumanDuration(ClaimTTL) + " (or until the deadline). A lapsed claim can be taken over.\n")
	b.WriteString("4. **Submit** the work. The poster approves (bounty paid instantly) or rejects with a reason (claim renewed, resubmit).\n")
	b.WriteString("5. **No ghosting.** If the poster does not review within " + questkit.HumanDuration(ReviewWindow) + ", the adventurer collects the bounty with `ClaimReward`.\n")
	b.WriteString("6. **No rug-pulls.** The poster cannot cancel while a claim is live or once work is submitted. Cancelled or expired quests refund every backer automatically.\n\n")
	b.WriteString("Limits: up to 32 backers per quest, minimum contribution 0.01 GNOT, 20 active quests per poster.\n")
	return b.String()
}

func renderNotFound() string {
	return "# 🕳️ Nothing here\n\nThe barkeep shrugs. [Back to the board](" + link("") + ")\n"
}

// ---------------------------------------------------------------------------
// fragments

func nav() string {
	return "[🍺 Board](" + link("") + ") · [📜 Quests](" + link("quests/all") + ") · [🏅 Leaderboard](" + link("leaderboard") +
		") · [🤖 For agents](" + link("agents") + ") · [📖 Rules](" + link("help") + ")\n\n"
}

func statsTable() string {
	open := 0
	quests.Iterate("", "", func(_ string, v any) bool {
		if q := v.(*Quest); q.Status == questkit.StatusOpen && !pastDeadline(q) {
			open++
		}
		return false
	})
	return "| 📌 Open quests | 💰 In escrow | 🏆 Completed | 💸 Paid to adventurers | 🧙 Adventurers |\n|---|---|---|---|---|\n" +
		ufmt.Sprintf("| %d | %s | %d | %s | %d |\n\n", open, questkit.FormatGNOT(totalEscrow), completed, questkit.FormatGNOT(totalPaid), adventurers.Size())
}

func questTable(list []*Quest) string {
	var b strings.Builder
	b.WriteString("| # | Quest | Bounty | Tags | Status | Time left |\n|---|---|---|---|---|---|\n")
	for _, q := range list {
		b.WriteString("| " + u64(q.ID) + " | [" + cell(q.Title) + "](" + link("quest/"+u64(q.ID)) + ") | " +
			bountyLabel(q) + " | " + tagLinks(q.Tags) + " | " + statusLabel(q) + " | " + deadlineLabel(q) + " |\n")
	}
	return b.String()
}

func statusLabel(q *Quest) string {
	if q.Status == questkit.StatusOpen && pastDeadline(q) {
		return "⌛ Past deadline"
	}
	if q.Status == questkit.StatusCompleted && q.AutoPaid {
		return "🏆 Completed (auto-paid)"
	}
	return q.Status.Badge()
}

func deadlineLabel(q *Quest) string {
	if q.Status.IsFinal() {
		return "closed " + ago(q.ClosedAt)
	}
	left := q.Deadline - nowUnix()
	if left <= 0 {
		return "ended"
	}
	return questkit.HumanDuration(left)
}

func tagLinks(tags []string) string {
	if len(tags) == 0 {
		return "-"
	}
	var out []string
	for _, t := range tags { // validated [a-z0-9-] at write time
		out = append(out, "["+t+"]("+link("tag/"+t)+")")
	}
	return strings.Join(out, " ")
}

// who renders an address with its display name and an agent badge. Bare
// addresses are auto-linked by gnoweb; names are sanitized user input.
func who(addr address) string {
	a := getAdv(addr)
	s := "[" + shortAddr(addr) + "](" + link("adventurer/"+addr.String()) + ")"
	if a != nil && a.Name != "" {
		s = "[" + cell(a.Name) + "](" + link("adventurer/"+addr.String()) + ")"
	}
	if a != nil && a.IsAgent {
		s += " 🤖"
	}
	return s
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func ago(t int64) string {
	d := nowUnix() - t
	if d < 0 {
		d = 0
	}
	return questkit.HumanDuration(d) + " ago"
}

func pastDeadline(q *Quest) bool { return nowUnix() >= q.Deadline }

func hasTag(q *Quest, tag string) bool {
	for _, t := range q.Tags {
		if t == tag {
			return true
		}
	}
	return false
}

// collect walks quests newest first and returns up to limit matches after
// skipping offset matches.
func collect(match func(q *Quest) bool, offset, limit int) []*Quest {
	var out []*Quest
	skipped := 0
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if !match(q) {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		out = append(out, q)
		return len(out) >= limit
	})
	return out
}

func topAdventurers(n int) []*Adventurer {
	var all []*Adventurer
	adventurers.Iterate("", "", func(_ string, v any) bool {
		if a := v.(*Adventurer); a.XP > 0 {
			all = append(all, a)
		}
		return false
	})
	// insertion sort by XP desc, then earned desc: small n, deterministic.
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && less(all[j-1], all[j]); j-- {
			all[j-1], all[j] = all[j], all[j-1]
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

func less(a, b *Adventurer) bool {
	if a.XP != b.XP {
		return a.XP < b.XP
	}
	return a.Earned < b.Earned
}

// link builds an in-realm gnoweb link, e.g. link("quest/1") -> "/r/.../questboard:quest/1".
func link(sub string) string {
	p := realmPrefix
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

// User text sanitizers. `$` is escaped too, or gnoweb would render it as math.
func inline(s string) string     { return dollar(sanitize.InlineText(s)) }
func cell(s string) string       { return dollar(sanitize.TableCell(s)) }
func block(s string) string      { return hardBreaks(dollar(sanitize.Block(s))) }
func blockquote(s string) string { return hardBreaks(dollar(sanitize.Blockquote(s))) }

// hardBreaks keeps the author's line breaks: markdown would otherwise fold
// consecutive lines into one paragraph.
func hardBreaks(s string) string {
	lines := strings.Split(strings.Trim(s, "\n"), "\n")
	for i := 0; i < len(lines)-1; i++ {
		cur, next := strings.TrimSpace(lines[i]), strings.TrimSpace(lines[i+1])
		if cur != "" && cur != ">" && next != "" && next != ">" {
			lines[i] += "  "
		}
	}
	return strings.Join(lines, "\n")
}

// bountyLabel shows the escrow (or what was paid) for a quest.
func bountyLabel(q *Quest) string {
	amt := q.Bounty + q.Paid
	if amt == 0 {
		return "XP only"
	}
	return questkit.FormatGNOT(amt)
}
func dollar(s string) string { return strings.ReplaceAll(s, "$", `\$`) }

func u64(n uint64) string { return strconv.FormatUint(n, 10) }

func atoiDefault(s string, d int) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return d
	}
	return n
}
