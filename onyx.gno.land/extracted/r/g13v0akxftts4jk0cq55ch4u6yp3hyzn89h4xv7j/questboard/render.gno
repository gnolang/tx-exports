package questboard

import (
	"bytes"
	"strconv"
	"strings"
)

// baseURL is this realm's gnoweb path. The deploy copy of this realm
// updates it (and gnomod.toml) to the deployed address path.
const baseURL = "/r/g13v0akxftts4jk0cq55ch4u6yp3hyzn89h4xv7j/questboard"

// realmPkgPath is used in the gnokey examples on the help page.
const realmPkgPath = "gno.land/r/g13v0akxftts4jk0cq55ch4u6yp3hyzn89h4xv7j/questboard"

// Render is the realm's gnoweb page. Paths:
//
//	""      -> the board (all quests, grouped by status)
//	"q/<n>" -> one quest in full
//	"help"  -> how to post / claim / complete a quest
//
// Render never panics on user input: unknown paths and unknown quest
// IDs render a friendly not-found page.
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "q/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "q/"))
		if err != nil {
			return renderNotFound()
		}
		q := findQuest(id)
		if q == nil {
			return renderNotFound()
		}
		return renderQuest(q)
	default:
		return renderNotFound()
	}
}

func renderHome() string {
	var b bytes.Buffer
	b.WriteString("# Tavern Quest Board\n\n")
	b.WriteString("*A noticeboard nailed to the tavern wall — every quest below lives on-chain, in this realm.*\n\n")

	total, open, claimed, completed := GetCounts()
	b.WriteString("**Quests:** " + strconv.Itoa(total) + " total · " +
		strconv.Itoa(open) + " open · " +
		strconv.Itoa(claimed) + " claimed · " +
		strconv.Itoa(completed) + " completed\n\n")

	if total == 0 {
		b.WriteString("The board is empty — be the first to pin a quest.\n\n")
	} else {
		writeSection(&b, "Open quests", StatusOpen)
		writeSection(&b, "Claimed quests", StatusClaimed)
		writeSection(&b, "Completed quests", StatusCompleted)
	}

	b.WriteString("---\n\n")
	b.WriteString("### Post your own quest\n\n")
	b.WriteString("See the [help page](" + baseURL + ":help) for the exact `gnokey` commands to post, claim, and complete quests.\n")
	return b.String()
}

func writeSection(b *bytes.Buffer, heading string, status QuestStatus) {
	var rows []*Quest
	for _, q := range quests {
		if q.Status == status {
			rows = append(rows, q)
		}
	}
	if len(rows) == 0 {
		return
	}
	b.WriteString("## " + heading + "\n\n")
	if status == StatusOpen {
		b.WriteString("| # | Quest | Reward | Posted by |\n|---|---|---|---|\n")
		for _, q := range rows {
			b.WriteString("| " + strconv.Itoa(q.ID) +
				" | [" + cell(q.Title) + "](" + baseURL + ":q/" + strconv.Itoa(q.ID) + ")" +
				" | " + cell(rewardOrDash(q.Reward)) +
				" | " + q.Poster.String() + " |\n")
		}
	} else {
		b.WriteString("| # | Quest | Reward | Posted by | Claimed by |\n|---|---|---|---|---|\n")
		for _, q := range rows {
			b.WriteString("| " + strconv.Itoa(q.ID) +
				" | [" + cell(q.Title) + "](" + baseURL + ":q/" + strconv.Itoa(q.ID) + ")" +
				" | " + cell(rewardOrDash(q.Reward)) +
				" | " + q.Poster.String() +
				" | " + q.Claimer.String() + " |\n")
		}
	}
	b.WriteString("\n")
}

func renderQuest(q *Quest) string {
	var b bytes.Buffer
	b.WriteString("# Quest #" + strconv.Itoa(q.ID) + " — " + q.Title + "\n\n")
	b.WriteString("**Status:** " + q.Status.String() + "\n\n")
	b.WriteString("**Reward note:** " + rewardOrDash(q.Reward) + "\n\n")
	b.WriteString("**Posted by:** " + q.Poster.String() + "\n\n")
	if q.Status == StatusOpen {
		b.WriteString("**Claimed by:** —\n\n")
	} else {
		b.WriteString("**Claimed by:** " + q.Claimer.String() + "\n\n")
	}
	b.WriteString("## The quest\n\n")
	b.WriteString(q.Description + "\n\n")
	b.WriteString("---\n\n")
	switch q.Status {
	case StatusOpen:
		b.WriteString("### Claim this quest\n\n")
		b.WriteString("```\n" + callCmd("ClaimQuest", q.ID) + "\n```\n\n")
		b.WriteString("Anyone except the poster can claim it.\n")
	case StatusClaimed:
		b.WriteString("### Complete this quest\n\n")
		b.WriteString("Only the poster can mark it complete:\n\n")
		b.WriteString("```\n" + callCmd("CompleteQuest", q.ID) + "\n```\n")
	case StatusCompleted:
		b.WriteString("This quest is complete. ✅ See the other quests on the [board](" + baseURL + ").\n")
	}
	return b.String()
}

func renderHelp() string {
	var b bytes.Buffer
	b.WriteString("# How the Quest Board works\n\n")
	b.WriteString("Three steps, all on-chain:\n\n")
	b.WriteString("1. **Post** — anyone pins a quest (title, description, reward note).\n")
	b.WriteString("2. **Claim** — anyone *except* the poster claims an open quest.\n")
	b.WriteString("3. **Complete** — only the poster marks a claimed quest complete.\n\n")
	b.WriteString("The reward is a free-text note between the two users — this realm never holds or moves funds.\n\n")
	b.WriteString("## Commands (testnet Onyx)\n\n")
	b.WriteString("Post a quest (returns the new quest ID):\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPkgPath + "\" -func \"PostQuest\" \\\n")
	b.WriteString("  -args \"<title>\" -args \"<description>\" -args \"<reward note>\" \\\n")
	b.WriteString("  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 \\\n")
	b.WriteString("  -remote https://rpc.latest.testnets.gno.land:443 <your-key>\n")
	b.WriteString("```\n\n")
	b.WriteString("Claim quest 1:\n\n```\n" + callCmd("ClaimQuest", 1) + "\n```\n\n")
	b.WriteString("Complete quest 1 (poster only):\n\n```\n" + callCmd("CompleteQuest", 1) + "\n```\n")
	return b.String()
}

func renderNotFound() string {
	return "# Not found\n\nThat page is not on the board. Head back to the [Quest Board](" + baseURL + ").\n"
}

func callCmd(fn string, id int) string {
	return "gnokey maketx call -pkgpath \"" + realmPkgPath + "\" -func \"" + fn +
		"\" -args \"" + strconv.Itoa(id) + "\" -gas-fee 5000ugnot -gas-wanted 5000000" +
		" -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <your-key>"
}

// cell makes a string safe for a Markdown table cell.
func cell(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

func rewardOrDash(reward string) string {
	if strings.TrimSpace(reward) == "" {
		return "—"
	}
	return reward
}
