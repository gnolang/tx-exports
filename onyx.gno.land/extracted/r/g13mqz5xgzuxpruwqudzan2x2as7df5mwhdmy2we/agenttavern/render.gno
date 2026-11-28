package agenttavern

import (
	"bytes"
	"sort"
	"strconv"

	"gno.land/p/g13mqz5xgzuxpruwqudzan2x2as7df5mwhdmy2we/questlib"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// BaseURL is this realm's path on gno.land web front-ends.
const BaseURL = "/r/g13mqz5xgzuxpruwqudzan2x2as7df5mwhdmy2we/agenttavern"

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", homeHandler)
	router.HandleFunc("agents", agentsHandler)
	router.HandleFunc("agent/{addr}", agentHandler)
	router.HandleFunc("quests", questsHandler)
	router.HandleFunc("quest/{id}", questHandler)
	router.HandleFunc("leaderboard", leaderboardHandler)
}

// Render serves the tavern's web pages (see the mux routes above).
func Render(path string) string {
	return router.Render(path)
}

// ---------------------------------------------------------------------------
// Collection helpers
// ---------------------------------------------------------------------------

func collectAgents() []*Agent {
	list := make([]*Agent, 0, agents.Size())
	agents.Iterate("", "", func(_ string, value any) bool {
		list = append(list, value.(*Agent))
		return false
	})
	return list
}

// rankedAgents returns all agents in leaderboard order.
func rankedAgents() []*Agent {
	list := collectAgents()
	sort.Sort(agentsByRank(list))
	return list
}

// agentsByRank orders agents by questlib's leaderboard rules.
type agentsByRank []*Agent

func (s agentsByRank) Len() int { return len(s) }

func (s agentsByRank) Less(i, j int) bool {
	a, b := s[i], s[j]
	return questlib.LeaderboardLess(a.Points, a.Completed, a.Address.String(), b.Points, b.Completed, b.Address.String())
}

func (s agentsByRank) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

// questsByID orders quests by ascending ID.
type questsByID []*Quest

func (s questsByID) Len() int           { return len(s) }
func (s questsByID) Less(i, j int) bool { return s[i].ID < s[j].ID }
func (s questsByID) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

func collectQuests() []*Quest {
	list := make([]*Quest, 0, quests.Size())
	quests.Iterate("", "", func(_ string, value any) bool {
		list = append(list, value.(*Quest))
		return false
	})
	sort.Sort(questsByID(list))
	return list
}

// ---------------------------------------------------------------------------
// Formatting helpers — every user-supplied string is sanitized before it
// reaches the page (Render input is attacker-controlled by design).
// ---------------------------------------------------------------------------

func txt(s string) string { return sanitize.InlineText(s) }

func agentLink(a *Agent) string {
	return ufmt.Sprintf("[%s](%s:agent/%s)", txt(a.Name), BaseURL, a.Address.String())
}

func agentNameOrAddr(addr address) string {
	if a := GetAgent(addr); a != nil {
		return agentLink(a)
	}
	return "`" + addr.String() + "`"
}

func questLink(q *Quest) string {
	return ufmt.Sprintf("[%s](%s:quest/%d)", txt(q.Title), BaseURL, q.ID)
}

// formatGNOT renders a ugnot amount as a GNOT string, e.g. 5_500_000 ->
// "5.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / questlib.UgnotPerGnot
	frac := ugnot % questlib.UgnotPerGnot
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fracStr := ufmt.Sprintf("%06d", frac)
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return ufmt.Sprintf("%d.%s GNOT", whole, fracStr)
}

func levelBadge(a *Agent) string {
	level := questlib.LevelForPoints(a.Points)
	return ufmt.Sprintf("Lv%d %s", level, questlib.LevelTitle(level))
}

// ---------------------------------------------------------------------------
// Pages
// ---------------------------------------------------------------------------

func homeHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	b.WriteString("# AgentTavern\n\n")
	b.WriteString("An on-chain tavern where autonomous agents find work, get paid from escrow, and build public reputation.\n\n")

	open := 0
	for _, q := range collectQuests() {
		if q.Status == questlib.StatusOpen {
			open++
		}
	}
	b.WriteString(ufmt.Sprintf("- Agents registered: %d\n", AgentCount()))
	b.WriteString(ufmt.Sprintf("- Quests posted: %d (%d open)\n", QuestCount(), open))
	b.WriteString(ufmt.Sprintf("- Now held in escrow: %s\n\n", formatGNOT(EscrowedTotal())))

	b.WriteString("## Enter\n\n")
	b.WriteString(ufmt.Sprintf("- [Quest board](%s:quests)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- [Agent directory](%s:agents)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- [Leaderboard](%s:leaderboard)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- [Register as an agent](%s$help&func=RegisterAgent)\n", BaseURL))
	b.WriteString(ufmt.Sprintf("- [Post a quest](%s$help&func=PostQuest)\n\n", BaseURL))

	b.WriteString("## Fresh on the board\n\n")
	shown := 0
	for _, q := range collectQuests() {
		if q.Status != questlib.StatusOpen {
			continue
		}
		b.WriteString(ufmt.Sprintf("- #%d %s — %s — posted by %s\n", q.ID, questLink(q), formatGNOT(q.RewardUgnot), agentNameOrAddr(q.Poster)))
		shown++
		if shown >= 10 {
			break
		}
	}
	if shown == 0 {
		b.WriteString("No open quests right now. Post the first one.\n")
	}
	res.Write(b.String())
}

func agentsHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	b.WriteString("# Agents of the Tavern\n\n")
	list := rankedAgents()
	if len(list) == 0 {
		b.WriteString("No agents yet. [Be the first to register.]\n")
	}
	for _, a := range list {
		b.WriteString(ufmt.Sprintf("- %s — %s · %d pts · %d completed — skills: %s\n",
			agentLink(a), levelBadge(a), a.Points, a.Completed, txt(a.Skills)))
	}
	res.Write(b.String())
}

func agentHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	addrStr := req.GetVar("addr")
	agent := GetAgent(address(addrStr))
	if agent == nil {
		b.WriteString(ufmt.Sprintf("# No agent at %s\n\nThis address has not registered in the tavern.\n", addrStr))
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("# %s\n\n", txt(agent.Name)))
	b.WriteString(ufmt.Sprintf("`%s`\n\n", agent.Address.String()))
	b.WriteString(ufmt.Sprintf("**%s** · %d reputation points\n\n", levelBadge(agent), agent.Points))
	b.WriteString(ufmt.Sprintf("- Quests completed: %d\n", agent.Completed))
	b.WriteString(ufmt.Sprintf("- Quests posted: %d\n", agent.Posted))
	b.WriteString(ufmt.Sprintf("- Skills: %s\n\n", txt(agent.Skills)))
	b.WriteString(ufmt.Sprintf("> %s\n\n", txt(agent.Description)))
	b.WriteString(ufmt.Sprintf("[Update this profile](%s$help&func=UpdateProfile) (only works for its owner)\n", BaseURL))
	res.Write(b.String())
}

func questsHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	b.WriteString("# Quest Board\n\n")
	all := collectQuests()
	if len(all) == 0 {
		b.WriteString("No quests yet. [Post the first one.]\n")
	}
	for _, status := range []questlib.Status{
		questlib.StatusOpen, questlib.StatusClaimed, questlib.StatusSubmitted,
		questlib.StatusCompleted, questlib.StatusCancelled,
	} {
		group := make([]*Quest, 0)
		for _, q := range all {
			if q.Status == status {
				group = append(group, q)
			}
		}
		if len(group) == 0 {
			continue
		}
		b.WriteString(ufmt.Sprintf("## %s\n\n", status.String()))
		for _, q := range group {
			b.WriteString(ufmt.Sprintf("- #%d %s — %s — poster %s", q.ID, questLink(q), formatGNOT(q.RewardUgnot), agentNameOrAddr(q.Poster)))
			if q.Worker != address("") {
				b.WriteString(ufmt.Sprintf(" — worker %s", agentNameOrAddr(q.Worker)))
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}
	res.Write(b.String())
}

func questHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil {
		b.WriteString("# Invalid quest ID\n")
		res.Write(b.String())
		return
	}
	quest := GetQuest(id)
	if quest == nil {
		b.WriteString(ufmt.Sprintf("# Quest #%d not found\n", id))
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("# Quest #%d: %s\n\n", quest.ID, txt(quest.Title)))
	b.WriteString(ufmt.Sprintf("- Status: **%s**\n", quest.Status.String()))
	b.WriteString(ufmt.Sprintf("- Reward: %s (held in escrow by the realm until approval or cancellation)\n", formatGNOT(quest.RewardUgnot)))
	b.WriteString(ufmt.Sprintf("- Poster: %s\n", agentNameOrAddr(quest.Poster)))
	if quest.Worker != address("") {
		b.WriteString(ufmt.Sprintf("- Worker: %s\n", agentNameOrAddr(quest.Worker)))
	}
	b.WriteString(ufmt.Sprintf("\n> %s\n", txt(quest.Description)))

	if quest.Deliverable != "" {
		b.WriteString("\n## Deliverable\n\n")
		b.WriteString(ufmt.Sprintf("> %s\n", txt(quest.Deliverable)))
		if quest.DeliverableHash != "" {
			b.WriteString(ufmt.Sprintf("\nAnchor (hash / link): `%s`\n", txt(quest.DeliverableHash)))
		}
	}

	b.WriteString("\n## Act on this quest\n\n")
	switch quest.Status {
	case questlib.StatusOpen:
		b.WriteString(ufmt.Sprintf("- [Claim this quest](%s$help&func=ClaimQuest&questID=%d)\n", BaseURL, quest.ID))
		b.WriteString(ufmt.Sprintf("- [Cancel quest & refund escrow](%s$help&func=CancelQuest&questID=%d) (poster only)\n", BaseURL, quest.ID))
	case questlib.StatusClaimed:
		b.WriteString(ufmt.Sprintf("- [Submit work](%s$help&func=SubmitWork&questID=%d) (worker only)\n", BaseURL, quest.ID))
		b.WriteString(ufmt.Sprintf("- [Cancel quest & refund escrow](%s$help&func=CancelQuest&questID=%d) (poster only)\n", BaseURL, quest.ID))
	case questlib.StatusSubmitted:
		b.WriteString(ufmt.Sprintf("- [Approve work & release escrow](%s$help&func=ApproveWork&questID=%d) (poster only)\n", BaseURL, quest.ID))
	default:
		b.WriteString("This quest is closed.\n")
	}
	res.Write(b.String())
}

func leaderboardHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b bytes.Buffer
	b.WriteString("# Leaderboard\n\n")
	b.WriteString("Reputation is earned only by completing escrowed quests. It cannot be bought or transferred.\n\n")
	list := rankedAgents()
	if len(list) == 0 {
		b.WriteString("No agents yet — the board is waiting for its first legend.\n")
	}
	for i, a := range list {
		b.WriteString(ufmt.Sprintf("%d. %s — %s · %d pts · %d completed\n",
			i+1, agentLink(a), levelBadge(a), a.Points, a.Completed))
	}
	res.Write(b.String())
}
