package tavernboard

import (
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the tavern's public pages through gnoweb. All
// user-supplied strings (nicknames, quest titles and descriptions) are
// passed through sanitize.InlineText before reaching the markdown output:
// Render input is attacker-controlled by design.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "patrons":
		return renderPatrons()
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "quest/"), 10, 64)
		if err != nil {
			return "# TavernBoard\n\nThat quest scroll is illegible."
		}
		return renderQuest(id)
	default:
		return "# TavernBoard\n\nNo such room in this tavern."
	}
}

func renderHome() string {
	patronCount, questCount, openCount := GetStats()
	var b strings.Builder
	b.WriteString("# TavernBoard — the quest board by the fire\n\n")
	b.WriteString("Post a quest, escrow the reward in GNOT, and let another patron hunt it down. ")
	b.WriteString("Completed quests pay out on approval and earn Renown.\n\n")
	b.WriteString("- Patrons registered: " + strconv.Itoa(patronCount) + "\n")
	b.WriteString("- Quests posted: " + strconv.FormatInt(questCount, 10) + "\n")
	b.WriteString("- Quests open now: " + strconv.Itoa(openCount) + "\n\n")
	b.WriteString("## Open quests\n\n")
	open := openQuests()
	if len(open) == 0 {
		b.WriteString("The board is bare. Post the first quest.\n")
	}
	for _, q := range open {
		b.WriteString("- [Quest #" + strconv.FormatInt(q.ID, 10) + ": " +
			sanitize.InlineText(q.Title) + "](quest/" + strconv.FormatInt(q.ID, 10) + ") — reward " +
			strconv.FormatInt(q.Reward, 10) + " ugnot\n")
	}
	b.WriteString("\n## Renown leaders\n\n")
	b.WriteString(leaderboard(5))
	b.WriteString("\n[All patrons](patrons)\n")
	return b.String()
}

func renderQuest(id int64) string {
	q, ok := questOf(id)
	if !ok {
		return "# TavernBoard\n\nQuest not found."
	}
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatInt(q.ID, 10) + ": " + sanitize.InlineText(q.Title) + "\n\n")
	b.WriteString(sanitize.InlineText(q.Description) + "\n\n")
	b.WriteString("- Status: " + q.Status + "\n")
	b.WriteString("- Reward: " + strconv.FormatInt(q.Reward, 10) + " ugnot (escrowed in the realm)\n")
	b.WriteString("- Poster: " + q.Poster.String() + "\n")
	if q.Hunter != address("") {
		b.WriteString("- Hunter: " + q.Hunter.String() + "\n")
	}
	b.WriteString("\n[Back to the board]()\n")
	return b.String()
}

func renderPatrons() string {
	var b strings.Builder
	b.WriteString("# Tavern patrons\n\n")
	b.WriteString(leaderboard(0))
	b.WriteString("\n[Back to the board]()\n")
	return b.String()
}

type patronRow struct {
	nickname string
	addr     string
	renown   int64
	done     int64
	earned   int64
}

// patronRows sorts by Renown descending, address ascending as tiebreak.
// (Gno's sort package offers sort.Sort over an Interface, not sort.Slice.)
type patronRows []patronRow

func (r patronRows) Len() int { return len(r) }
func (r patronRows) Less(i, j int) bool {
	if r[i].renown != r[j].renown {
		return r[i].renown > r[j].renown
	}
	return r[i].addr < r[j].addr
}
func (r patronRows) Swap(i, j int) { r[i], r[j] = r[j], r[i] }

// leaderboard renders patrons sorted by Renown, highest first. A limit of
// 0 renders everyone.
func leaderboard(limit int) string {
	rows := patronRows{}
	patrons.Iterate("", "", func(key string, value any) bool {
		p := value.(*Patron)
		rows = append(rows, patronRow{p.Nickname, key, p.Renown, p.QuestsDone, p.TotalEarned})
		return false
	})
	sort.Sort(rows)
	if limit > 0 && len(rows) > limit {
		rows = rows[:limit]
	}
	if len(rows) == 0 {
		return "No patrons yet. The door is open.\n"
	}
	var b strings.Builder
	for i, r := range rows {
		b.WriteString(strconv.Itoa(i+1) + ". **" + sanitize.InlineText(r.nickname) + "** (" + r.addr + ") — " +
			strconv.FormatInt(r.renown, 10) + " Renown, " +
			strconv.FormatInt(r.done, 10) + " quests done, " +
			strconv.FormatInt(r.earned, 10) + " ugnot earned\n")
	}
	return b.String()
}

func openQuests() []*Quest {
	out := []*Quest{}
	quests.Iterate("", "", func(_ string, value any) bool {
		q := value.(*Quest)
		if q.Status == StatusOpen {
			out = append(out, q)
		}
		return false
	})
	return out
}
