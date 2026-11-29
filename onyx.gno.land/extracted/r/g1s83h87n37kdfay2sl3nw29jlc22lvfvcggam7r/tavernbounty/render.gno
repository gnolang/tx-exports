package tavernbounty

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("quest/{id}", renderQuestDetail)
	router.HandleFunc("guild/{addr}", renderGuildProfile)
	router.HandleFunc("leaderboard", renderLeaderboard)
	router.HandleFunc("api/state", renderAPIState)
}

// Render serves the multi-page TavernBounty gnoweb UI and JSON API endpoint.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	statusFilter := strings.ToUpper(strings.TrimSpace(req.Query.Get("status")))

	var openCount, activeCount, completedCount int
	var list []*Quest
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		switch q.Status {
		case StatusOpen:
			openCount++
		case StatusActive:
			activeCount++
		case StatusCompleted:
			completedCount++
		}
		if statusFilter == "" || string(q.Status) == statusFilter {
			list = append(list, q)
		}
		return false
	})

	var b strings.Builder
	b.WriteString(renderTavernBannerSVG(openCount, activeCount, completedCount, totalEscrow, totalVolumePaid))
	b.WriteString("\n\n")
	b.WriteString("# TavernBounty — On-Chain Quest & Milestone Escrow\n\n")
	b.WriteString("Trustless `ugnot` milestone bounties with crowd-sponsorship top-ups, anti-squatting claim deadlines, arbiter dispute resolution, and on-chain SVG Guild Rank Crests.\n\n")
	b.WriteString("**Views:** [All Quests](?) | [Open](?status=open) | [Active](?status=active) | [Completed](?status=completed) | [Guild Leaderboard](:leaderboard) | [JSON State](:api/state)\n\n")

	if len(list) == 0 {
		b.WriteString("> No quests match this filter yet. Post the first quest using `PostQuest` with `-send <sum>ugnot`.\n\n")
	} else {
		b.WriteString("## Quest Board\n\n")
		b.WriteString("| ID | Quest | Category | Status | Escrow | Progress | Patron |\n")
		b.WriteString("| :--- | :--- | :--- | :---: | ---: | :---: | :--- |\n")
		for _, q := range list {
			b.WriteString(ufmt.Sprintf(
				"| `%s` | [%s](:quest/%s) | %s | **%s** | %s | %d/%d | [%s](:guild/%s) |\n",
				q.ID,
				sanitize.TableCell(q.Title),
				q.ID,
				sanitize.TableCell(q.Category),
				string(q.Status),
				formatGNOT(q.TotalEscrow),
				q.CompletedMilestones(),
				len(q.Milestones),
				shortAddr(q.Patron),
				q.Patron.String(),
			))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Quick CLI Reference (Onyx Testnet `onyx-1`)\n\n")
	b.WriteString("```bash\n")
	b.WriteString("# 1. Post a 2-milestone quest funded with 1 GNOT (1000000ugnot)\n")
	b.WriteString("gnokey maketx call <key> \\\n")
	b.WriteString("  -pkgpath \"gno.land/r/g1s83h87n37kdfay2sl3nw29jlc22lvfvcggam7r/tavernbounty\" \\\n")
	b.WriteString("  -func \"PostQuest\" \\\n")
	b.WriteString("  -args \"Build Realm Indexer\" -args \"Index QuestPosted events\" -args \"Indexing\" \\\n")
	b.WriteString("  -args \"Schema:400000;Indexer & Tests:600000\" -args \"72\" -args \"\" \\\n")
	b.WriteString("  -send \"1000000ugnot\" -gas-fee \"1000000ugnot\" -gas-wanted \"5000000\" \\\n")
	b.WriteString("  -chainid \"onyx-1\" -remote \"https://rpc.onyx.testnets.gno.land:443\"\n")
	b.WriteString("```\n")

	res.Write(b.String())
}

func renderQuestDetail(res *mux.ResponseWriter, req *mux.Request) {
	rawID := req.GetVar("id")
	id, err := seqid.FromString(rawID)
	if err != nil {
		res.Write("# 404 — Invalid Quest ID\n\n[Back to Tavern Board](:)\n")
		return
	}
	raw := quests.Get(id.String())
	if raw == nil {
		res.Write("# 404 — Quest Not Found\n\n[Back to Tavern Board](:)\n")
		return
	}
	q := raw.(*Quest)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("[← Back to Quest Board](:) | [Guild Leaderboard](:leaderboard)\n\n"))
	b.WriteString(ufmt.Sprintf("# Quest `%s`: %s\n\n", q.ID, sanitize.InlineText(q.Title)))
	b.WriteString(renderProgressBarSVG(q.CompletedMilestones(), len(q.Milestones), q.PaidOut, q.TotalEscrow))
	b.WriteString("\n\n")

	b.WriteString(ufmt.Sprintf("- **Status:** `%s` | **Category:** `%s`\n", string(q.Status), sanitize.InlineText(q.Category)))
	b.WriteString(ufmt.Sprintf("- **Total Escrow:** `%s` (`%dugnot`) | **Remaining Locked:** `%s` | **Paid Out:** `%s`\n",
		formatGNOT(q.TotalEscrow), q.TotalEscrow, formatGNOT(q.RemainingEscrow), formatGNOT(q.PaidOut)))
	b.WriteString(ufmt.Sprintf("- **Patron:** [%s](:guild/%s)\n", q.Patron.String(), q.Patron.String()))
	b.WriteString(ufmt.Sprintf("- **Arbiter:** `%s`\n", q.Arbiter.String()))
	if q.Adventurer != "" {
		b.WriteString(ufmt.Sprintf("- **Assigned Adventurer:** [%s](:guild/%s) (Deadline: `%s`)\n",
			q.Adventurer.String(), q.Adventurer.String(), q.Deadline().UTC().Format("2006-01-02 15:04 UTC")))
	} else {
		b.WriteString("- **Assigned Adventurer:** *Open — ready to claim via `ClaimQuest`*\n")
	}
	b.WriteString("\n## Quest Brief\n\n")
	b.WriteString(sanitize.Block(q.Summary))
	b.WriteString("\n\n## Milestones\n\n")
	b.WriteString("| # | Milestone | Reward | Status | Deliverable & Notes |\n")
	b.WriteString("| :-: | :--- | ---: | :---: | :--- |\n")
	for _, m := range q.Milestones {
		detail := "—"
		if m.DeliverableURL != "" {
			detail = ufmt.Sprintf("[Deliverable](%s) — %s", m.DeliverableURL, sanitize.TableCell(m.SubmissionNote))
		}
		if m.ResolutionNote != "" {
			detail += " (" + sanitize.TableCell(m.ResolutionNote) + ")"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | **%s** | %s |\n",
			m.Index, sanitize.TableCell(m.Title), formatGNOT(m.Reward), string(m.Status), detail))
	}

	b.WriteString("\n## Escrow Contributors\n\n")
	for _, s := range q.Sponsors {
		noteStr := ""
		if s.Note != "" {
			noteStr = " — " + sanitize.InlineText(s.Note)
		}
		b.WriteString(ufmt.Sprintf("- [%s](:guild/%s): **%s**%s\n",
			shortAddr(s.Sponsor), s.Sponsor.String(), formatGNOT(s.Amount), noteStr))
	}

	res.Write(b.String())
}

func renderGuildProfile(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := strings.TrimSpace(req.GetVar("addr"))
	raw := profiles.Get(addrStr)
	if raw == nil {
		res.Write(ufmt.Sprintf("# Guild Member Not Found\n\nNo on-chain TavernBounty activity recorded for `%s`.\n\n[Back to Tavern Board](:)\n", sanitize.InlineText(addrStr)))
		return
	}
	p := raw.(*GuildProfile)

	var b strings.Builder
	b.WriteString("[← Back to Quest Board](:) | [Guild Leaderboard](:leaderboard)\n\n")
	b.WriteString(renderGuildCrestSVG(shortAddr(p.Address), p.Rank(), p.XP, p.TotalEarned))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("# Guild Member `%s`\n\n", p.Address.String()))
	b.WriteString(ufmt.Sprintf("- **Rank:** `%s` (`%d XP`)\n", string(p.Rank()), p.XP))
	b.WriteString(ufmt.Sprintf("- **Quests Completed:** `%d` (`%d` milestones approved)\n", p.QuestsCompleted, p.MilestonesPaid))
	b.WriteString(ufmt.Sprintf("- **Total Earned:** `%s`\n", formatGNOT(p.TotalEarned)))
	b.WriteString(ufmt.Sprintf("- **Quests Posted:** `%d` | **Total Sponsored:** `%s`\n", p.QuestsPosted, formatGNOT(p.TotalSponsored)))

	res.Write(b.String())
}

func renderLeaderboard(res *mux.ResponseWriter, req *mux.Request) {
	var members []*GuildProfile
	profiles.Iterate("", "", func(_ string, v any) bool {
		members = append(members, v.(*GuildProfile))
		return false
	})

	// Insertion sort by XP desc, then TotalEarned desc, then TotalSponsored desc.
	for i := 1; i < len(members); i++ {
		cur := members[i]
		j := i - 1
		for j >= 0 && memberBefore(cur, members[j]) {
			members[j+1] = members[j]
			j--
		}
		members[j+1] = cur
	}

	var b strings.Builder
	b.WriteString("[← Back to Quest Board](:)\n\n")
	b.WriteString("# Guild Hall of Fame\n\n")
	if len(members) == 0 {
		b.WriteString("> No guild activity recorded yet.\n")
		res.Write(b.String())
		return
	}
	b.WriteString("| # | Member | Rank | XP | Completed | Earned | Sponsored |\n")
	b.WriteString("| :-: | :--- | :---: | ---: | :-: | ---: | ---: |\n")
	for i, m := range members {
		b.WriteString(ufmt.Sprintf("| %d | [%s](:guild/%s) | **%s** | %d | %d | %s | %s |\n",
			i+1, shortAddr(m.Address), m.Address.String(), string(m.Rank()), m.XP, m.QuestsCompleted, formatGNOT(m.TotalEarned), formatGNOT(m.TotalSponsored)))
	}
	res.Write(b.String())
}

func memberBefore(a, b *GuildProfile) bool {
	if a.XP != b.XP {
		return a.XP > b.XP
	}
	if a.TotalEarned != b.TotalEarned {
		return a.TotalEarned > b.TotalEarned
	}
	return a.TotalSponsored > b.TotalSponsored
}

func renderAPIState(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString(`{"realm":"gno.land/r/g1s83h87n37kdfay2sl3nw29jlc22lvfvcggam7r/tavernbounty",`)
	b.WriteString(ufmt.Sprintf(`"questCount":%d,"totalEscrowUgnot":%d,"totalPaidUgnot":%d,"quests":[`,
		totalQuestsCount, totalEscrow, totalVolumePaid))

	first := true
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(
			`{"id":"%s","title":"%s","summary":"%s","category":"%s","status":"%s","patron":"%s","arbiter":"%s","adventurer":"%s","totalEscrowUgnot":%d,"remainingEscrowUgnot":%d,"paidOutUgnot":%d,"milestones":[`,
			jsonEscape(q.ID),
			jsonEscape(q.Title),
			jsonEscape(q.Summary),
			jsonEscape(q.Category),
			jsonEscape(string(q.Status)),
			jsonEscape(q.Patron.String()),
			jsonEscape(q.Arbiter.String()),
			jsonEscape(q.Adventurer.String()),
			q.TotalEscrow,
			q.RemainingEscrow,
			q.PaidOut,
		))
		for i, m := range q.Milestones {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(ufmt.Sprintf(
				`{"index":%d,"title":"%s","rewardUgnot":%d,"status":"%s","deliverableUrl":"%s","note":"%s"}`,
				m.Index,
				jsonEscape(m.Title),
				m.Reward,
				jsonEscape(string(m.Status)),
				jsonEscape(m.DeliverableURL),
				jsonEscape(m.SubmissionNote),
			))
		}
		b.WriteString("]}")
		return false
	})
	b.WriteString(`],"members":[`)

	mFirst := true
	profiles.Iterate("", "", func(_ string, v any) bool {
		p := v.(*GuildProfile)
		if !mFirst {
			b.WriteString(",")
		}
		mFirst = false
		b.WriteString(ufmt.Sprintf(
			`{"address":"%s","rank":"%s","xp":%d,"questsCompleted":%d,"milestonesPaid":%d,"totalEarnedUgnot":%d,"totalSponsoredUgnot":%d}`,
			jsonEscape(p.Address.String()),
			jsonEscape(string(p.Rank())),
			p.XP,
			p.QuestsCompleted,
			p.MilestonesPaid,
			p.TotalEarned,
			p.TotalSponsored,
		))
		return false
	})
	b.WriteString("]}")
	res.Write(b.String())
}
