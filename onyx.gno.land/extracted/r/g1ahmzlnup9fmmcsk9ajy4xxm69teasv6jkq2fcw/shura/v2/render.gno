package shura

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// pkgPath is this realm's path. The deploy script rewrites it together with
// gnomod.toml, so links stay right even when another realm calls Notice.
const pkgPath = "gno.land/r/g1ahmzlnup9fmmcsk9ajy4xxm69teasv6jkq2fcw/shura/v2"

var self = strings.TrimPrefix(pkgPath, "gno.land")

func caseURL(id int) string  { return self + ":case/" + strconv.Itoa(id) }
func roomURL(n string) string { return self + ":room/" + n }

// Render serves every page. Routes: "", room/<name>, case/<id>, guide.
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "api/"):
		return renderAPI(strings.TrimPrefix(path, "api/"))
	case strings.HasPrefix(path, "room/"):
		return renderRoom(strings.TrimPrefix(path, "room/"))
	case strings.HasPrefix(path, "case/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "case/"))
		if err != nil {
			return notFound("That case number is not valid.")
		}
		return renderCase(id)
	}
	return notFound("This page does not exist.")
}

// --- home ---

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Shura\n\n")
	b.WriteString("### No one decides alone.\n\n")
	b.WriteString("On most apps, one person can make a post disappear, and nobody can appeal. ")
	b.WriteString("Shura is moderation any Gno app can plug in. A report opens a **public case**, ")
	b.WriteString("the members of a room **decide together**, and the author can **appeal** to people who did not judge the first time.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("**1. Report**\n\nA report opens a case. Nothing disappears yet.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**2. Decide**\n\nMembers vote to hide or keep. The room sets how many votes decide.\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("**3. Appeal**\n\nThe author can appeal. Whoever judged first cannot judge again.\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("> [!TIP]\n> **Try it in two minutes.** Write on [the Wall](" + self + "/wall), report a post, ")
	b.WriteString("then join the [tavern](" + roomURL("tavern") + ") room and vote on a case.\n\n")

	waiting := collect(allOrder, func(c *Case) bool { return c.Status == StatusOpen || c.Status == StatusAppealed }, 8)
	b.WriteString("## Waiting for a vote\n\n")
	if len(waiting) == 0 {
		b.WriteString("Nothing to review right now.\n\n")
	} else {
		writeCaseList(&b, waiting, true)
	}

	b.WriteString("## Rooms\n\n")
	if len(roomOrder) == 0 {
		b.WriteString("No rooms yet. Start the first one below.\n\n")
	} else {
		b.WriteString("| Room | How it decides | Members | Cases |\n|---|---|---|---|\n")
		for i := len(roomOrder) - 1; i >= 0; i-- {
			r := mustRoom(roomOrder[i])
			b.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %d | %d |\n",
				r.Name, roomURL(r.Name), ruleShort(r), r.members.Size(), len(r.cases)))
		}
		b.WriteString("\n")
	}

	decided := collect(allOrder, func(c *Case) bool { return c.Status != StatusOpen && c.Status != StatusAppealed }, 6)
	if len(decided) > 0 {
		b.WriteString("## Recent decisions\n\n")
		writeCaseList(&b, decided, false)
	}

	b.WriteString("## Start a room\n\n")
	b.WriteString("A room starts in **Solo** mode: you decide, in public. When you are ready, move it to **Council** ")
	b.WriteString("(members you appoint) or **Open** (anyone can join). A room never moves back.\n\n")
	b.WriteString("<gno-form exec=\"NewRoom\">\n")
	b.WriteString("<gno-input name=\"name\" placeholder=\"room name: a-z, 0-9 and -\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"about\" placeholder=\"What this room moderates (optional)\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("---\n\n")
	b.WriteString("[Plug Shura into your app](" + self + ":guide) · [Read the code](" + self + "$source) · ")
	b.WriteString("Nothing is ever deleted: Shura only changes what an app shows. No tokens, no stakes.\n")
	return b.String()
}

// --- room ---

func renderRoom(name string) string {
	v := rooms.Get(name)
	if v == nil {
		return notFound("There is no room named " + sanitize.InlineText(name) + ".")
	}
	r := v.(*Room)
	var b strings.Builder
	b.WriteString("[Shura](" + self + ") / " + r.Name + "\n\n")
	b.WriteString("# " + r.Name + "\n\n")
	if r.About != "" {
		b.WriteString(sanitize.InlineText(r.About) + "\n\n")
	}
	b.WriteString("**" + r.Mode.String() + "** · " + ruleLong(r) + " · owner " + who(r.Owner) + "\n\n")

	switch r.Mode {
	case Solo:
		b.WriteString("> [!NOTE]\n> This room is **Solo**: its owner decides alone, and every decision is public. ")
		b.WriteString("Appeals go back to the owner. A room becomes fairer when it moves to Council or Open.\n\n")
	case Council:
		b.WriteString("> [!NOTE]\n> This room is a **Council**: the owner appoints members, and " + strconv.Itoa(r.Quorum) + " matching votes decide. ")
		b.WriteString("Members never judge their own content or a report they made.\n\n")
	case Open:
		if r.Vouches > 0 {
			b.WriteString("> [!TIP]\n> This room is **Open**: anyone can join. Newcomers vote after " + strconv.Itoa(r.Vouches) + " vouch(es) from members, so one person can't vote with many addresses. " + strconv.Itoa(r.Quorum) + " matching votes decide. ")
		} else {
			b.WriteString("> [!TIP]\n> This room is **Open**: anyone can join and vote. " + strconv.Itoa(r.Quorum) + " matching votes decide. ")
		}
		b.WriteString("Members never judge their own content or a report they made.\n\n")
		b.WriteString("<gno-form exec=\"Join\">\n<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n</gno-form>\n\n")
	}

	b.WriteString("## Rules\n\n")
	if len(r.Rules) == 0 {
		b.WriteString("This room has no written rules yet. Reports must explain themselves.\n\n")
	} else {
		for i, rule := range r.Rules {
			b.WriteString(strconv.Itoa(i+1) + ". " + sanitize.InlineText(rule) + "\n")
		}
		b.WriteString("\n")
	}

	st := r.stats()
	b.WriteString("## Transparency report\n\n")
	b.WriteString("<gno-columns>\n")
	b.WriteString(ufmt.Sprintf("**%d** cases\n\n%d waiting\n", st.cases, st.open))
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString(ufmt.Sprintf("**%d** hidden\n\n**%d** kept\n", st.hidden, st.kept))
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString(ufmt.Sprintf("**%d** appeals\n\n%d restored, %d upheld\n", st.appeals, st.restored, st.upheld))
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString(ufmt.Sprintf("**%d** blocks\n\naverage time to decide\n", st.avgBlocks))
	b.WriteString("</gno-columns>\n\n")

	waiting := collect(r.cases, func(c *Case) bool { return c.Status == StatusOpen || c.Status == StatusAppealed }, 20)
	b.WriteString("## Waiting for a vote\n\n")
	if len(waiting) == 0 {
		b.WriteString("Nothing to review right now.\n\n")
	} else {
		writeCaseList(&b, waiting, true)
	}

	decided := collect(r.cases, func(c *Case) bool { return c.Status != StatusOpen && c.Status != StatusAppealed }, 20)
	if len(decided) > 0 {
		b.WriteString("## Decided\n\n")
		writeCaseList(&b, decided, false)
	}

	b.WriteString("## Members\n\n")
	b.WriteString("Every member's record is public. *Overturned* counts hide votes that an appeal later reversed.\n\n")
	b.WriteString("| Member | Votes | Hid | Overturned | Vouched by |\n|---|---|---|---|---|\n")
	pending := 0
	r.members.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Member)
		by := ""
		for i, x := range m.Vouchers {
			if i > 0 {
				by += ", "
			}
			by += who(x)
		}
		if m.Pending {
			pending++
			by += ufmt.Sprintf(" *(needs %d more to vote)*", r.Vouches-len(m.Vouchers))
		}
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %d | %s |\n", who(m.Addr), m.Votes, m.Hides, m.Overturned, by))
		return false
	})
	b.WriteString("\n")
	if pending > 0 {
		b.WriteString("**Vouch for a newcomer** you know is a real, separate person. Your vouch stays on your record.\n\n<gno-form exec=\"Vouch\">\n")
		b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"member\" placeholder=\"g1... address\" required=\"true\" />\n</gno-form>\n\n")
	}

	b.WriteString("<gno-details summary=\"Room history\">\n\n")
	writeEntries(&b, r.history, true)
	b.WriteString("</gno-details>\n\n")

	b.WriteString("<gno-details summary=\"Owner tools\">\n\n")
	if r.Mode != Open {
		b.WriteString("**Write the rules** (one per line, up to 10; they freeze when the room opens)\n\n<gno-form exec=\"SetRules\">\n")
		b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-textarea name=\"rules\" placeholder=\"No scams or phishing\" rows=\"5\" required=\"true\" />\n</gno-form>\n\n")
		b.WriteString("**Add a member**\n\n<gno-form exec=\"AddMember\">\n")
		b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"member\" placeholder=\"g1... address\" required=\"true\" />\n</gno-form>\n\n")
		b.WriteString("**Vouches newcomers need before voting** (0 to 3; freezes when the room opens)\n\n<gno-form exec=\"SetVouches\">\n")
		b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"n\" type=\"number\" placeholder=\"vouches (now " + strconv.Itoa(r.Vouches) + ")\" required=\"true\" />\n</gno-form>\n\n")
		b.WriteString("**Move the room forward** (it never moves back)\n\n<gno-form exec=\"Graduate\">\n")
		b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
		if r.Mode == Solo {
			b.WriteString("<gno-select name=\"mode\" value=\"council\" description=\"New mode\" />\n")
		}
		b.WriteString("<gno-select name=\"mode\" value=\"open\" />\n")
		b.WriteString("<gno-input name=\"quorum\" type=\"number\" placeholder=\"votes that decide (2 to 9)\" required=\"true\" />\n</gno-form>\n\n")
	} else {
		b.WriteString("This room is Open: no one owns its decisions anymore.\n\n")
	}
	b.WriteString("</gno-details>\n")
	return b.String()
}

// --- case ---

func renderCase(id int) string {
	v := cases.Get(padID(id))
	if v == nil {
		return notFound("There is no case #" + strconv.Itoa(id) + ".")
	}
	c := v.(*Case)
	r := mustRoom(c.Room)
	var b strings.Builder

	b.WriteString("[Shura](" + self + ") / [" + r.Name + "](" + roomURL(r.Name) + ") / Case #" + c.idString() + "\n\n")
	b.WriteString("# Case #" + c.idString() + ": " + c.Status.String() + "\n\n")
	b.WriteString(statusAlert(r, c))

	// What was reported.
	b.WriteString("## What was reported\n\n")
	if c.Excerpt != "" {
		b.WriteString(sanitize.Blockquote(c.Excerpt) + "\n\n")
	}
	if t := r.ruleText(c.Rule); t != "" {
		b.WriteString("**Breaks rule " + strconv.Itoa(c.Rule) + ":** " + sanitize.InlineText(t) + "\n\n")
	}
	b.WriteString("**Reason:** " + sanitize.InlineText(c.Reason) + "\n\n")
	b.WriteString("Reported by " + who(c.Reporters[0]))
	if n := len(c.Reporters) - 1; n > 0 {
		b.WriteString(ufmt.Sprintf(" and %d more", n))
	}
	if c.Author != "" {
		b.WriteString(" · written by " + who(c.Author))
	}
	b.WriteString(" · at block " + strconv.FormatInt(c.Opened, 10) + "\n\n")
	b.WriteString("In `" + code(c.App) + "`, item `" + code(c.Item) + "`")
	if c.Link != "" && strings.HasPrefix(c.Link, "/") {
		b.WriteString(" · [see it in the app](" + c.Link + ")")
	}
	b.WriteString("\n\n")

	// First decision.
	need := r.needed(c, false)
	b.WriteString("## Decision\n\n")
	b.WriteString(ufmt.Sprintf("Hide **%d** · Keep **%d** · **%d** matching votes decide\n\n",
		count(c.First, "hide"), count(c.First, "keep"), need))
	writeBallots(&b, c.First)

	// Precedent.
	if prec, ph, ps := r.precedent(c, 5); len(prec) > 0 {
		b.WriteString(ufmt.Sprintf("## Precedent\n\nEarlier, under rule %d, this room hid **%d** and kept **%d**:\n\n", c.Rule, ph, ps))
		writeCaseList(&b, prec, false)
	}

	// Appeal.
	if c.AppealBy != "" {
		b.WriteString("## Appeal\n\n")
		b.WriteString(who(c.AppealBy) + " appealed: " + sanitize.InlineText(c.AppealWhy) + "\n\n")
		b.WriteString(ufmt.Sprintf("Restore **%d** · Uphold **%d** · **%d** matching votes decide. ",
			count(c.Second, "restore"), count(c.Second, "uphold"), r.needed(c, true)))
		if r.Mode != Solo {
			b.WriteString("Members who voted the first time sit this one out.")
		}
		b.WriteString("\n\n")
		if c.Status == StatusAppealed && r.Mode != Solo {
			if free := r.eligibleForAppeal(c); free < r.Quorum {
				b.WriteString(ufmt.Sprintf("> [!WARNING]\n> **This appeal needs more judges.** %d member(s) can judge it, and %d votes are needed. ", free, r.Quorum))
				if r.Mode == Open {
					b.WriteString("[Join " + r.Name + "](" + roomURL(r.Name) + ") to help decide it.\n\n")
				} else {
					b.WriteString("The owner can add members.\n\n")
				}
			}
		}
		writeBallots(&b, c.Second)
	}

	// Actions.
	b.WriteString(actions(r, c))

	b.WriteString("## Timeline\n\n")
	writeEntries(&b, c.Timeline, false)
	return b.String()
}

func statusAlert(r *Room, c *Case) string {
	switch c.Status {
	case StatusOpen:
		left := r.needed(c, false)
		return "> [!NOTE]\n> **Under review.** The content is still visible. It takes " + strconv.Itoa(left) +
			" matching votes to hide or keep it.\n\n"
	case StatusHidden:
		if c.Board {
			return "> [!WARNING]\n> **Hidden on the board after a vote.** boards2 cannot un-hide threads yet, so this decision is final.\n\n"
		}
		return "> [!WARNING]\n> **Hidden after a vote.** Nothing was deleted. The author can appeal once.\n\n"
	case StatusKept:
		return "> [!SUCCESS]\n> **Kept.** The room reviewed this report and kept the content.\n\n"
	case StatusAppealed:
		return "> [!NOTE]\n> **Appeal under review.** The content stays hidden until a fresh panel decides.\n\n"
	case StatusRestored:
		return "> [!SUCCESS]\n> **Restored on appeal.** The first decision was reversed, and it counts on the record of those who voted to hide.\n\n"
	}
	return "> [!CAUTION]\n> **Hidden, confirmed on appeal.** This case is closed.\n\n"
}

func actions(r *Room, c *Case) string {
	var b strings.Builder
	switch c.Status {
	case StatusOpen:
		b.WriteString("## Your vote\n\n")
		b.WriteString(voteHint(r) + "\n\n")
		b.WriteString(voteForm(r, c, "hide", "keep"))
		if c.Author != "" {
			b.WriteString("<gno-details summary=\"Are you the author? Reply to the report\">\n\n")
			b.WriteString(replyForm(r, c))
			b.WriteString("</gno-details>\n\n")
		}
	case StatusHidden:
		if !c.Board {
			b.WriteString("## Appeal\n\n")
			b.WriteString("If you wrote this, you can ask the room to look again. People who voted the first time will not judge your appeal.\n\n")
			b.WriteString("<gno-form exec=\"Appeal\">\n")
			b.WriteString("<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n")
			b.WriteString("<gno-input name=\"caseID\" type=\"number\" placeholder=\"Case\" value=\"" + c.idString() + "\" readonly=\"true\" />\n")
			b.WriteString("<gno-textarea name=\"reason\" placeholder=\"Why was the decision wrong?\" rows=\"3\" required=\"true\" />\n")
			b.WriteString("</gno-form>\n\n")
		}
	case StatusAppealed:
		b.WriteString("## Your vote on the appeal\n\n")
		b.WriteString(voteHint(r) + " You cannot vote if you voted the first time.\n\n")
		b.WriteString(voteForm(r, c, "restore", "uphold"))
		if c.Author != "" {
			b.WriteString("<gno-details summary=\"Are you the author? Add a reply\">\n\n")
			b.WriteString(replyForm(r, c))
			b.WriteString("</gno-details>\n\n")
		}
	}
	return b.String()
}

func voteHint(r *Room) string {
	switch r.Mode {
	case Solo:
		return "This room is Solo: only its owner can vote."
	case Council:
		return "Council members can vote, except the author and the reporters."
	}
	return "Members can vote, except the author and the reporters. Not a member? [Join " + r.Name + "](" + roomURL(r.Name) + ") first, it takes one click."
}

func voteForm(r *Room, c *Case, yes, no string) string {
	s := "<gno-form exec=\"Vote\">\n"
	s += "<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n"
	s += "<gno-input name=\"caseID\" type=\"number\" placeholder=\"Case\" value=\"" + c.idString() + "\" readonly=\"true\" />\n"
	s += "<gno-select name=\"choice\" value=\"" + yes + "\" description=\"Your vote\" />\n"
	s += "<gno-select name=\"choice\" value=\"" + no + "\" />\n"
	s += "<gno-input name=\"note\" placeholder=\"Why? (public, optional)\" />\n"
	s += "</gno-form>\n\n"
	return s
}

func replyForm(r *Room, c *Case) string {
	s := "<gno-form exec=\"Reply\">\n"
	s += "<gno-input name=\"room\" placeholder=\"Room\" value=\"" + r.Name + "\" readonly=\"true\" />\n"
	s += "<gno-input name=\"caseID\" type=\"number\" placeholder=\"Case\" value=\"" + c.idString() + "\" readonly=\"true\" />\n"
	s += "<gno-textarea name=\"text\" placeholder=\"Your side, in public\" rows=\"3\" required=\"true\" />\n"
	s += "</gno-form>\n\n"
	return s
}

// --- guide ---

func renderGuide() string {
	return "[Shura](" + self + ") / Guide\n\n" +
		"# Plug Shura into your app\n\n" +
		"Your app keeps its content. Shura keeps the cases. Three steps:\n\n" +
		"**1. Let people report.** Call `Flag` from your realm. Shura records your realm's path, so reports cannot be faked for another app.\n\n" +
		"```go\nimport \"gno.land" + self + "\"\n\n" +
		"func Report(cur realm, id string, rule int, reason string) {\n" +
		"\tp := mustGet(id)\n" +
		"\tshura.Flag(cross(cur), \"tavern\", id, p.Author, p.Text, \"/r/you/app:\"+id, cur.Previous().Address(), rule, reason)\n}\n```\n\n" +
		"**2. Respect the decision in Render.**\n\n" +
		"```go\nif shura.IsHidden(\"tavern\", myPath, id) {\n\tout += shura.Notice(\"tavern\", myPath, id) // \"Hidden by tavern after a vote: case #4\"\n\tcontinue\n}\n```\n\n" +
		"**3. Pick a room.** Use a shared room such as [tavern](" + roomURL("tavern") + ") or start your own from the [home page](" + self + ").\n\n" +
		"## boards2\n\n" +
		"A board can hand its flags to a room. Flags then open cases, and the board's own hide action runs only after the room votes to hide. " +
		"A transaction cannot carry an interface value, so the board owner installs the policy from a `gnokey maketx run` script:\n\n" +
		"```go\nfunc main(cur realm) {\n\tp := shura.BoardPolicy(cross(cur), \"tavern\", boardOwner)\n\tboards2.SetPermissions(cross(cur), boardID, p)\n}\n```\n\n" +
		"## The rules Shura keeps\n\n" +
		"- Hidden is not deleted. Apps show a notice that links to the case.\n" +
		"- No one decides alone, unless a room says publicly that it is Solo.\n" +
		"- Every report, vote and note is public, with its block height.\n" +
		"- Nobody judges their own content or a report they made.\n" +
		"- Appeals go to members who did not vote the first time.\n" +
		"- Rooms move forward only: Solo, then Council, then Open.\n"
}

// --- shared bits ---

func collect(ids []int, keep func(*Case) bool, max int) []*Case {
	var out []*Case
	for i := len(ids) - 1; i >= 0 && len(out) < max; i-- {
		c := mustCase(ids[i])
		if keep(c) {
			out = append(out, c)
		}
	}
	return out
}

func writeCaseList(b *strings.Builder, cs []*Case, waiting bool) {
	for _, c := range cs {
		r := mustRoom(c.Room)
		line := ufmt.Sprintf("- [**#%d** %s](%s) · %s · %s", c.ID, c.Status.String(), caseURL(c.ID), c.Room, sanitize.InlineText(short(c.Reason, 60)))
		if waiting {
			if c.Status == StatusOpen {
				line += ufmt.Sprintf(" · hide %d, keep %d of %d", count(c.First, "hide"), count(c.First, "keep"), r.needed(c, false))
			} else {
				line += ufmt.Sprintf(" · appeal: restore %d, uphold %d of %d", count(c.Second, "restore"), count(c.Second, "uphold"), r.needed(c, true))
			}
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n")
}

func writeBallots(b *strings.Builder, bs []Ballot) {
	if len(bs) == 0 {
		b.WriteString("No votes yet.\n\n")
		return
	}
	for _, v := range bs {
		line := "- **" + v.Choice + "** · " + who(v.Who)
		if v.Note != "" {
			line += " · " + sanitize.InlineText(v.Note)
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n")
}

func writeEntries(b *strings.Builder, es []Entry, newestFirst bool) {
	for i := range es {
		e := es[i]
		if newestFirst {
			e = es[len(es)-1-i]
		}
		b.WriteString(ufmt.Sprintf("- block %d · %s · %s\n", e.At, who(e.Who), sanitize.InlineText(e.What)))
	}
	b.WriteString("\n")
}

func ruleShort(r *Room) string {
	if r.Mode == Solo {
		return "Solo · owner decides"
	}
	return r.Mode.String() + " · " + strconv.Itoa(r.Quorum) + " votes"
}

func ruleLong(r *Room) string {
	switch r.Mode {
	case Solo:
		return "the owner decides alone"
	case Council:
		return strconv.Itoa(r.Quorum) + " of the appointed members decide"
	}
	return "anyone can join · " + strconv.Itoa(r.Quorum) + " votes decide"
}

// who renders an address as a short link to its profile.
func who(a address) string {
	if a == "" {
		return "Shura"
	}
	s := a.String()
	if len(s) > 14 {
		return "[" + s[:7] + "…" + s[len(s)-4:] + "](/u/" + s + ")"
	}
	return "[" + s + "](/u/" + s + ")"
}

// code makes text safe inside a code span.
func code(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(s, "`", "'"), "\n", " ")
}

func short(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return clip(s, n)
}

func notFound(msg string) string {
	return "[Shura](" + self + ")\n\n# Not found\n\n" + msg + "\n\n[Back to Shura](" + self + ")\n"
}
