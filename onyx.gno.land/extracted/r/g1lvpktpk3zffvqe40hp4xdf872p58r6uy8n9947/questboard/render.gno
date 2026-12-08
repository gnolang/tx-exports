package questboard

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render serves the tavern board as Markdown for gnoweb.
// Paths: "" (board), "quest/<id>", "leaderboard", "adventurer/<addr>", "help".
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "quest/"))
		if err != nil {
			return "# Tavern Quest Board\n\nBad quest id.\n\n[Back to the board](:)"
		}
		return renderQuest(id)
	case strings.HasPrefix(path, "adventurer/"):
		return renderAdventurer(address(strings.TrimPrefix(path, "adventurer/")))
	default:
		return "# Tavern Quest Board\n\nUnknown page.\n\n[Back to the board](:)"
	}
}

func sanitize(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return s
}

func nameOf(addr address) string {
	i := findAdventurer(addr)
	if i < 0 {
		return addr.String()
	}
	return adventurers[i].Name
}

func blocksLeft(q Quest) int64 {
	left := q.DeadlineHeight - runtime.ChainHeight()
	if left < 0 {
		return 0
	}
	return left
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Tavern Quest Board\n\n")
	b.WriteString("Post a quest, escrow points, and let another adventurer earn them. ")
	b.WriteString("Join free, claim work, submit proof, get paid on approval.\n\n")
	b.WriteString("- Adventurers: **" + strconv.Itoa(len(adventurers)) + "**\n")
	b.WriteString("- Quests posted: **" + strconv.Itoa(len(quests)) + "**\n")
	b.WriteString("- Open right now: **" + strconv.Itoa(OpenQuestCount()) + "**\n\n")
	b.WriteString("[Join the tavern]($help&func=Join) · ")
	b.WriteString("[Post a quest]($help&func=PostQuest) · ")
	b.WriteString("[Leaderboard](:leaderboard) · ")
	b.WriteString("[How it works](:help)\n\n")

	b.WriteString("## Open quests\n\n")
	open := 0
	for i := range quests {
		q := quests[i]
		if q.Status != StatusOpen || isExpired(q) {
			continue
		}
		open++
		b.WriteString("- [#" + strconv.Itoa(q.ID) + " " + sanitize(q.Title) + "](:quest/" + strconv.Itoa(q.ID) + ")")
		b.WriteString(" — **" + strconv.Itoa(q.Reward) + " pts** by " + sanitize(nameOf(q.Poster)))
		b.WriteString(" · " + strconv.FormatInt(blocksLeft(q), 10) + " blocks left\n")
	}
	if open == 0 {
		b.WriteString("No open quests right now. Post the first one!\n")
	}

	b.WriteString("\n## In progress\n\n")
	busy := 0
	for i := range quests {
		q := quests[i]
		if q.Status != StatusClaimed && q.Status != StatusSubmitted {
			continue
		}
		busy++
		b.WriteString("- [#" + strconv.Itoa(q.ID) + " " + sanitize(q.Title) + "](:quest/" + strconv.Itoa(q.ID) + ")")
		b.WriteString(" — " + q.Status + " by " + sanitize(nameOf(q.Hunter)) + "\n")
	}
	if busy == 0 {
		b.WriteString("Nothing in progress.\n")
	}

	b.WriteString("\n## Recently completed\n\n")
	done := 0
	for i := len(quests) - 1; i >= 0 && done < 5; i-- {
		q := quests[i]
		if q.Status != StatusDone {
			continue
		}
		done++
		b.WriteString("- [#" + strconv.Itoa(q.ID) + " " + sanitize(q.Title) + "](:quest/" + strconv.Itoa(q.ID) + ")")
		b.WriteString(" — " + sanitize(nameOf(q.Hunter)) + " earned **" + strconv.Itoa(q.Reward) + " pts**\n")
	}
	if done == 0 {
		b.WriteString("No completed quests yet.\n")
	}
	return b.String()
}

func renderQuest(id int) string {
	i := findQuest(id)
	if i < 0 {
		return "# Tavern Quest Board\n\nQuest not found.\n\n[Back to the board](:)"
	}
	q := quests[i]
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.Itoa(q.ID) + ": " + sanitize(q.Title) + "\n\n")
	b.WriteString(sanitize(q.Desc) + "\n\n")
	b.WriteString("- Status: **" + q.Status + "**\n")
	b.WriteString("- Reward: **" + strconv.Itoa(q.Reward) + " pts** (escrowed)\n")
	b.WriteString("- Poster: [" + sanitize(nameOf(q.Poster)) + "](:adventurer/" + q.Poster.String() + ")\n")
	if q.Hunter != address("") {
		b.WriteString("- Hunter: [" + sanitize(nameOf(q.Hunter)) + "](:adventurer/" + q.Hunter.String() + ")\n")
	}
	b.WriteString("- Deadline: block " + strconv.FormatInt(q.DeadlineHeight, 10))
	b.WriteString(" (" + strconv.FormatInt(blocksLeft(q), 10) + " blocks left)\n")
	if q.Proof != "" {
		b.WriteString("- Proof: " + sanitize(q.Proof) + "\n")
	}
	if q.Rejections > 0 {
		b.WriteString("- Rejections so far: " + strconv.Itoa(q.Rejections) + "\n")
	}
	b.WriteString("\n")
	switch q.Status {
	case StatusOpen:
		b.WriteString("[Claim this quest]($help&func=ClaimQuest&id=" + strconv.Itoa(q.ID) + ") · ")
		b.WriteString("[Cancel (poster)]($help&func=CancelQuest&id=" + strconv.Itoa(q.ID) + ")\n")
	case StatusClaimed:
		b.WriteString("[Submit proof]($help&func=SubmitProof&id=" + strconv.Itoa(q.ID) + ")\n")
	case StatusSubmitted:
		b.WriteString("[Approve (poster)]($help&func=ApproveQuest&id=" + strconv.Itoa(q.ID) + ") · ")
		b.WriteString("[Reject (poster)]($help&func=RejectQuest&id=" + strconv.Itoa(q.ID) + ")\n")
	}
	b.WriteString("\n[Back to the board](:)")
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	if len(adventurers) == 0 {
		b.WriteString("No adventurers yet. [Join the tavern]($help&func=Join)\n\n[Back to the board](:)")
		return b.String()
	}
	// Rank a copy by reputation, then completed quests, then points.
	ranked := make([]Adventurer, len(adventurers))
	copy(ranked, adventurers)
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && better(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	b.WriteString("| # | Adventurer | Reputation | Completed | Points |\n")
	b.WriteString("|---|------------|------------|-----------|--------|\n")
	for i := range ranked {
		a := ranked[i]
		b.WriteString("| " + strconv.Itoa(i+1))
		b.WriteString(" | [" + sanitize(a.Name) + "](:adventurer/" + a.Addr.String() + ")")
		b.WriteString(" | " + strconv.Itoa(a.Reputation))
		b.WriteString(" | " + strconv.Itoa(a.Completed))
		b.WriteString(" | " + strconv.Itoa(a.Points) + " |\n")
	}
	b.WriteString("\n[Back to the board](:)")
	return b.String()
}

func better(a, b Adventurer) bool {
	if a.Reputation != b.Reputation {
		return a.Reputation > b.Reputation
	}
	if a.Completed != b.Completed {
		return a.Completed > b.Completed
	}
	return a.Points > b.Points
}

func renderAdventurer(addr address) string {
	i := findAdventurer(addr)
	if i < 0 {
		return "# Tavern Quest Board\n\nThis address has not joined the tavern.\n\n[Back to the board](:)"
	}
	a := adventurers[i]
	var b strings.Builder
	b.WriteString("# " + sanitize(a.Name) + "\n\n")
	b.WriteString("- Address: `" + a.Addr.String() + "`\n")
	b.WriteString("- Points: **" + strconv.Itoa(a.Points) + "**\n")
	b.WriteString("- Reputation: **" + strconv.Itoa(a.Reputation) + "**\n")
	b.WriteString("- Quests completed: " + strconv.Itoa(a.Completed) + "\n")
	b.WriteString("- Quests posted: " + strconv.Itoa(a.Posted) + "\n\n")
	b.WriteString("## Their quests\n\n")
	n := 0
	for j := range quests {
		q := quests[j]
		if q.Poster != addr && q.Hunter != addr {
			continue
		}
		n++
		role := "hunter"
		if q.Poster == addr {
			role = "poster"
		}
		b.WriteString("- [#" + strconv.Itoa(q.ID) + " " + sanitize(q.Title) + "](:quest/" + strconv.Itoa(q.ID) + ")")
		b.WriteString(" — " + q.Status + " (" + role + ")\n")
	}
	if n == 0 {
		b.WriteString("No quests yet.\n")
	}
	b.WriteString("\n[Back to the board](:) · [Leaderboard](:leaderboard)")
	return b.String()
}

func renderHelp() string {
	return "# How the Tavern Quest Board works\n\n" +
		"1. **Join** with a tavern name. You start with **100 points**.\n" +
		"2. **Post a quest**: title, description, reward, and a deadline in blocks. " +
		"The reward is escrowed from your balance immediately.\n" +
		"3. **Claim** an open quest posted by someone else.\n" +
		"4. **Submit proof** of your work (a link or a short text).\n" +
		"5. The poster **approves** and you are paid the reward plus reputation, " +
		"or **rejects** and you may try again (after 3 rejections the quest reopens).\n" +
		"6. Posters can **cancel** unclaimed quests for a refund. Anyone can " +
		"**expire** a quest past its deadline, refunding the poster.\n\n" +
		"Points are earned only by completing quests, so the board runs on real work, " +
		"not on buying your way up the leaderboard.\n\n" +
		"[Join the tavern]($help&func=Join) · [Post a quest]($help&func=PostQuest)\n\n" +
		"[Back to the board](:)"
}
