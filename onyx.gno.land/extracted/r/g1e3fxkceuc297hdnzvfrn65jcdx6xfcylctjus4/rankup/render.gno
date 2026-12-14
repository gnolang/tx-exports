package rankup

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// baseFor returns a relative link to this realm's page that works at any
// deploy path: gnoweb serves sub-pages as /r/<ns>/rankup:<path>, so each "/"
// in the render path adds one directory level.
func baseFor(path string) string {
	depth := strings.Count(path, "/")
	if depth == 0 {
		return "./rankup"
	}
	return strings.Repeat("../", depth) + "rankup"
}

const boxWidth = 40 // inner width of System windows

// Render shows the RankUp System windows on gnoweb. It never writes state.
func Render(path string) string {
	path = strings.Trim(path, "/")
	base := baseFor(path)
	switch {
	case path == "":
		return renderHome(base)
	case path == "help":
		return renderHelp(base)
	case strings.HasPrefix(path, "hunter/"):
		h := getHunter(address(strings.TrimPrefix(path, "hunter/")))
		if h == nil {
			return renderError("Hunter not found. They may not have awakened yet.", base)
		}
		return renderHunter(h, base)
	case strings.HasPrefix(path, "guild/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "guild/"))
		if err != nil {
			return renderError("Gate not found.", base)
		}
		g := getGuild(id)
		if g == nil {
			return renderError("Gate not found.", base)
		}
		return renderGuild(g, base)
	}
	return renderError("Gate not found.", base)
}

// ---------- drawing helpers ----------

func runeLen(s string) int { return len([]rune(s)) }

func padRight(s string, w int) string {
	n := runeLen(s)
	if n > w {
		r := []rune(s)
		return string(r[:w])
	}
	return s + strings.Repeat(" ", w-n)
}

// box draws a System window. Only fixed text and validated names
// (letters, digits, space, - _ .) are ever placed inside it.
func box(title string, lines []string) string {
	top := "╔" + strings.Repeat("═", boxWidth+2) + "╗\n"
	mid := "╠" + strings.Repeat("═", boxWidth+2) + "╣\n"
	bot := "╚" + strings.Repeat("═", boxWidth+2) + "╝\n"
	out := "```\n" + top
	out += "║ " + padRight(center(title, boxWidth), boxWidth) + " ║\n"
	out += mid
	for _, l := range lines {
		out += "║ " + padRight(l, boxWidth) + " ║\n"
	}
	out += bot + "```\n"
	return out
}

func center(s string, w int) string {
	n := runeLen(s)
	if n >= w {
		return s
	}
	left := (w - n) / 2
	return strings.Repeat(" ", left) + s
}

// bar draws a progress bar like [██████░░░░].
func bar(cur, max, width int) string {
	if max <= 0 {
		max = 1
	}
	if cur < 0 {
		cur = 0
	}
	if cur > max {
		cur = max
	}
	filled := cur * width / max
	return "[" + strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + "]"
}

func itoa(n int) string { return strconv.Itoa(n) }

func link(text, url string) string { return "[" + text + "](" + url + ")" }

func hunterLink(h *Hunter, base string) string {
	return link(h.Name, base+":hunter/"+h.Addr.String())
}

func guildLink(g *Guild, base string) string {
	return link(g.Name, base+":guild/"+itoa(g.ID))
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func renderError(msg, base string) string {
	return "# ⚠️ RankUp\n\n" + box("[ SYSTEM ] ERROR", []string{msg}) +
		"\n" + link("← Return to the Hunter Association", base) + "\n"
}

// ---------- home ----------

func renderHome(base string) string {
	out := "# ⚔️ RankUp — The Hunter System\n\n"
	out += box("[ SYSTEM ] NOTICE", []string{
		"You have awakened as an E-Rank Hunter.",
		"",
		"Complete your daily quests.",
		"Clear the Gate.",
		"Rise to S-Rank.",
	})
	out += "\n> Your real-life to-do list, run by an anime-inspired Hunter System. " +
		"Every task you finish is a quest: gain XP and stats, keep your streak, " +
		"and team up in a Guild to defeat Gate bosses like the *Procrastination Ogre*. " +
		"No website — this page *is* the app.\n\n"

	out += "## 📊 World Status\n\n"
	out += "| Hunters | Guilds | Quests done | Gates cleared | Echoes extracted |\n"
	out += "|:-:|:-:|:-:|:-:|:-:|\n"
	out += "| " + itoa(hunters.Size()) + " | " + itoa(guilds.Size()) + " | " + itoa(totalCompleted) +
		" | " + itoa(totalGates) + " | " + itoa(totalEchoes) + " |\n\n"

	out += "## 🗡️ Start your journey\n\n"
	out += "1. " + link("⚡ **Awaken**", txlink.Call("Awaken", "name", "", "class", "")) +
		" — pick a name and a class: `0` Fighter (STR) · `1` Mage (INT) · `2` Assassin (AGI) · `3` Healer (VIT) · `4` Ranger (SEN)\n"
	out += "2. " + link("📜 **Add a quest**", txlink.Call("AddQuest", "title", "", "difficulty", "", "stat", "")) +
		" — any real task. Difficulty `1`/`2`/`3`, stat `0`-`4`\n"
	out += "3. ✅ **Complete it** from your Hunter page — XP, stats and streak go up\n"
	out += "4. " + link("🛡️ **Create a Guild**", txlink.Call("CreateGuild", "name", "")) + " or " +
		link("**join one**", txlink.Call("JoinGuild", "guildID", "")) +
		" — your quests now damage the Gate boss\n"
	out += "5. " + link("🎁 **Claim the Daily Quest**", txlink.Call("ClaimDailyReward")) +
		" after 3 quests in a day\n\n"
	out += "Find your Hunter page: add `:hunter/<your-g1-address>` to this page's URL · Full rules: " + link("help", base+":help") + "\n\n"

	out += "## 🏆 Top Hunters\n\n"
	top := topHunters(10)
	if len(top) == 0 {
		out += "*No Hunters yet. The System is waiting for you.*\n\n"
	} else {
		out += "| # | Hunter | Class | Lv | Rank | XP | Streak | Title |\n"
		out += "|:-:|---|---|:-:|:-:|--:|:-:|---|\n"
		for i, h := range top {
			out += "| " + itoa(i+1) + " | " + hunterLink(h, base) + " | " + classNames[h.Class] + " | " +
				itoa(h.Level()) + " | " + h.Rank() + " | " + itoa(h.XP) + " | 🔥" + itoa(h.Streak) +
				" | " + h.Title() + " |\n"
		}
		out += "\n"
	}

	out += "## 🛡️ Top Guilds\n\n"
	gtop := topGuilds(10)
	if len(gtop) == 0 {
		out += "*No Guilds yet. " + link("Found the first one", txlink.Call("CreateGuild", "name", "")) + ".*\n"
	} else {
		out += "| # | Guild | Members | Gates cleared | Current Gate | Total damage |\n"
		out += "|:-:|---|:-:|:-:|---|--:|\n"
		for i, g := range gtop {
			out += "| " + itoa(i+1) + " | " + guildLink(g, base) + " | " + itoa(len(g.Members)) + "/" + itoa(MaxGuildMembers) +
				" | " + itoa(g.GatesCleared) + " | " + g.GateRank() + "-Rank · " + g.BossName() +
				" | " + itoa(g.TotalDamage) + " |\n"
		}
	}
	return out
}

func topHunters(n int) []*Hunter {
	var top []*Hunter
	hunters.Iterate("", "", func(_ string, v any) bool {
		h := v.(*Hunter)
		i := len(top)
		for i > 0 && top[i-1].XP < h.XP {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = h
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

func guildBetter(a, b *Guild) bool {
	if a.GatesCleared != b.GatesCleared {
		return a.GatesCleared > b.GatesCleared
	}
	return a.TotalDamage > b.TotalDamage
}

func topGuilds(n int) []*Guild {
	var top []*Guild
	guilds.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Guild)
		i := len(top)
		for i > 0 && guildBetter(g, top[i-1]) {
			i--
		}
		if i < n {
			top = append(top, nil)
			copy(top[i+1:], top[i:])
			top[i] = g
			if len(top) > n {
				top = top[:n]
			}
		}
		return false
	})
	return top
}

// ---------- hunter ----------

func statusLines(h *Hunter) []string {
	lv := h.Level()
	need := XPForLevel(lv+1) - XPForLevel(lv)
	got := h.XP - XPForLevel(lv)
	s := h.Stats
	return []string{
		"Hunter : " + h.Name,
		"Class  : " + padRight(classNames[h.Class], 9) + " Rank : " + h.Rank(),
		"Level  : " + itoa(lv),
		"Title  : " + h.Title(),
		"XP " + bar(got, need, 12) + " " + itoa(got) + "/" + itoa(need),
		"",
		"STR " + padRight(itoa(s[StatSTR]), 5) + " INT " + padRight(itoa(s[StatINT]), 5) + " AGI " + itoa(s[StatAGI]),
		"VIT " + padRight(itoa(s[StatVIT]), 5) + " SEN " + padRight(itoa(s[StatSEN]), 5) + " Echoes " + itoa(h.EchoCount),
		"",
		"Streak " + padRight(itoa(h.Streak), 4) + " Best " + itoa(h.BestStreak) + "   Quests " + itoa(h.QuestsDone),
	}
}

func renderHunter(h *Hunter, base string) string {
	day := today()
	todayCount := 0
	if h.TodayDay == day {
		todayCount = h.TodayCount
	}
	out := "# ⚔️ " + h.Name + " — " + h.Rank() + "-Rank Hunter\n\n"
	out += box("[ SYSTEM ] STATUS", statusLines(h))

	// Daily Quest window
	dq := []string{
		"Complete " + itoa(DailyQuestTarget) + " quests today (UTC).",
		"Progress " + bar(minInt(todayCount, DailyQuestTarget), DailyQuestTarget, 9) + " " +
			itoa(minInt(todayCount, DailyQuestTarget)) + "/" + itoa(DailyQuestTarget),
		"Reward: +30 XP, all stats +1",
	}
	claimed := h.ClaimedDay == day
	if claimed {
		dq = append(dq, "Status: CLAIMED. Return tomorrow.")
	} else if todayCount >= DailyQuestTarget {
		dq = append(dq, "Status: COMPLETE! Claim your reward.")
	} else {
		dq = append(dq, "Status: In progress.")
	}
	out += "\n" + box("[ SYSTEM ] DAILY QUEST", dq)
	if !claimed && todayCount >= DailyQuestTarget {
		out += "\n👉 " + link("🎁 **Claim Daily Quest reward**", txlink.Call("ClaimDailyReward")) + "\n"
	}

	// Guild
	out += "\n## 🛡️ Guild\n\n"
	if h.GuildID == 0 {
		out += "Solo Hunter — your quests deal no Gate damage. " +
			link("Create a Guild", txlink.Call("CreateGuild", "name", "")) + " or " +
			link("join one", txlink.Call("JoinGuild", "guildID", "")) + ".\n"
	} else if g := getGuild(h.GuildID); g != nil {
		out += guildLink(g, base) + " · Gate " + g.GateRank() + "-Rank · " + g.BossName() +
			" " + bar(g.BossHP()-g.Damage, g.BossHP(), 10) + " " + itoa(g.BossHP()-g.Damage) + "/" + itoa(g.BossHP()) + " HP\n"
	}

	// Open quests
	out += "\n## 📜 Quest Log (" + itoa(len(h.OpenQuests)) + "/" + itoa(MaxOpenQuests) + ")\n\n"
	out += link("➕ Add a quest", txlink.Call("AddQuest", "title", "", "difficulty", "", "stat", "")) + "\n\n"
	if len(h.OpenQuests) == 0 {
		out += "*No open quests. The System awaits your next task.*\n"
	} else {
		out += "| ID | Quest | Difficulty | Stat | Action |\n|:-:|---|:-:|:-:|---|\n"
		for _, id := range h.OpenQuests {
			q := getQuest(id)
			if q == nil {
				continue
			}
			out += "| " + itoa(q.ID) + " | " + sanitize.TableCell(q.Title) + " | " + stars(q.Difficulty) +
				" | " + statNames[q.Stat] + " | " +
				link("✅ Complete", txlink.Call("CompleteQuest", "questID", itoa(q.ID), "proof", "")) + " · " +
				link("✖ Abandon", txlink.Call("AbandonQuest", "questID", itoa(q.ID))) + " |\n"
		}
	}

	// Recent completed
	out += "\n## ✅ Recently Cleared\n\n"
	if len(h.RecentDone) == 0 {
		out += "*Nothing cleared yet.*\n"
	} else {
		out += "| ID | Quest | Stat | XP | Proof | Witnesses |\n|:-:|---|:-:|--:|---|:-:|\n"
		for i := len(h.RecentDone) - 1; i >= 0; i-- {
			q := getQuest(h.RecentDone[i])
			if q == nil {
				continue
			}
			out += "| " + itoa(q.ID) + " | " + sanitize.TableCell(q.Title) + " | " + statNames[q.Stat] +
				" | +" + itoa(q.Damage) + " | " + proofCell(q.Proof) + " | 👁 " + itoa(len(q.Witnesses)) + " |\n"
		}
	}

	// Echoes and titles
	out += "\n## 👻 Echo Collection (" + itoa(h.EchoCount) + ")\n\n"
	if len(h.Echoes) == 0 {
		out += "*Clear a Gate with your Guild to extract your first Echo.*\n"
	} else {
		for i := len(h.Echoes) - 1; i >= 0; i-- {
			out += "- " + h.Echoes[i] + "\n"
		}
	}
	out += "\n## 🏅 Titles\n\n"
	for _, t := range h.Titles() {
		out += "`" + t + "` "
	}
	out += "\n\n---\n" + link("← Hunter Association", base) + " · " + link("Rules", base+":help") + "\n"
	return out
}

func stars(d int) string { return strings.Repeat("★", d) + strings.Repeat("☆", 3-d) }

func proofCell(p string) string {
	if p == "" {
		return "—"
	}
	return sanitize.TableCell(p)
}

// ---------- guild ----------

func renderGuild(g *Guild, base string) string {
	hp := g.BossHP()
	left := hp - g.Damage
	out := "# 🛡️ " + g.Name + "\n\n"
	out += box("[ SYSTEM ] "+g.GateRank()+"-RANK GATE", []string{
		"Boss : " + g.BossName(),
		"Level: " + itoa(g.BossLevel) + "   Gates cleared: " + itoa(g.GatesCleared),
		"HP " + bar(left, hp, 16) + " " + itoa(left) + "/" + itoa(hp),
		"",
		"Each quest a member clears hits it!",
	})
	out += "\n" + link("🤝 Join this Guild", txlink.Call("JoinGuild", "guildID", itoa(g.ID))) +
		" (" + itoa(len(g.Members)) + "/" + itoa(MaxGuildMembers) + " members) · " +
		link("Leave Guild", txlink.Call("LeaveGuild")) + "\n"

	out += "\n## 👥 Members\n\n"
	if len(g.Members) == 0 {
		out += "*This Guild is empty.*\n"
	} else {
		out += "| Hunter | Class | Lv | Rank | Streak | Echoes |\n|---|---|:-:|:-:|:-:|:-:|\n"
		for _, m := range g.Members {
			h := getHunter(m)
			if h == nil {
				continue
			}
			out += "| " + hunterLink(h, base) + " | " + classNames[h.Class] + " | " + itoa(h.Level()) + " | " +
				h.Rank() + " | 🔥" + itoa(h.Streak) + " | " + itoa(h.EchoCount) + " |\n"
		}
	}

	out += "\n## ⚔️ Latest Hits\n\n"
	if len(g.Recent) == 0 {
		out += "*No damage yet. Complete a quest to strike first.*\n"
	} else {
		out += "| Hunter | Quest | Damage | Proof | Witness |\n|---|---|--:|---|---|\n"
		for i := len(g.Recent) - 1; i >= 0; i-- {
			q := getQuest(g.Recent[i])
			if q == nil {
				continue
			}
			owner := getHunter(q.Owner)
			name := shortAddr(q.Owner)
			if owner != nil {
				name = hunterLink(owner, base)
			}
			out += "| " + name + " | " + sanitize.TableCell(q.Title) + " | " + itoa(q.Damage) + " | " +
				proofCell(q.Proof) + " | " +
				link("👁 "+itoa(len(q.Witnesses)), txlink.Call("WitnessQuest", "questID", itoa(q.ID))) + " |\n"
		}
	}
	out += "\n---\n" + link("← Hunter Association", base) + " · " + link("Rules", base+":help") + "\n"
	return out
}

// ---------- help ----------

func renderHelp(base string) string {
	out := "# 📖 RankUp — System Rules\n\n"
	out += box("[ SYSTEM ] MANUAL", []string{
		"Turn real tasks into quests.",
		"Grow stronger every day.",
	})
	out += "\n## Classes and stats\n\n| Class | Affinity stat (+5 damage) | Good for |\n|---|:-:|---|\n"
	for c := 0; c < numClasses; c++ {
		st := classAffinity[c]
		out += "| `" + itoa(c) + "` " + classNames[c] + " | " + statNames[st] + " | " + statHints[st] + " |\n"
	}
	out += "\n## Quest damage = XP\n\n| Part | Value |\n|---|---|\n"
	out += "| Difficulty 1 / 2 / 3 | 10 / 25 / 50 |\n"
	out += "| Quest stat matches your class | +5 |\n"
	out += "| Echo power | +1 per Echo, max +10 |\n"
	out += "| Streak bonus (first quest of the UTC day) | +2 per streak day, max +10 |\n"
	out += "\nCompleting a quest also raises its stat by its difficulty.\n"
	out += "\n## Levels and ranks\n\nTotal XP to reach level L = **50 × L × (L−1)**.\n\n"
	out += "| Rank | E | D | C | B | A | S |\n|---|:-:|:-:|:-:|:-:|:-:|:-:|\n"
	out += "| Level | 1 | 3 | 5 | 8 | 12 | 18 |\n"
	out += "| Total XP | 0 | 300 | 1,000 | 2,800 | 6,600 | 15,300 |\n"
	out += "\n## Daily Quest\n\nComplete **3 quests** in one UTC day, then " +
		link("claim", txlink.Call("ClaimDailyReward")) + ": **+30 XP and +1 to all stats**. Missing a day only resets your streak.\n"
	out += "\n## Guilds, Gates and Echoes\n\n"
	out += "- A Guild has up to 8 Hunters. Every quest a member completes damages the Guild's Gate boss.\n"
	out += "- Boss HP = **150 × boss level × max(2, members)**. Gates cycle E → D → C → B → A → S, and bosses keep getting stronger.\n"
	out += "- When the boss falls, **every member gets +25 XP and an Echo** named after the boss (e.g. *Echo of the Deadline Dragon*).\n"
	out += "- Guild mates can **witness** each other's completed quests (+5 XP to the owner, once per member per quest). It's social proof, not verification.\n"
	out += "\n## Fair-play limits\n\n- Max 20 open quests · max 10 completions per UTC day · Daily Quest reward once per day\n"
	out += "- Quests are self-reported: RankUp is a tool for honest Hunters.\n"
	out += "\n## Commands\n\n| Action | Function |\n|---|---|\n"
	out += "| " + link("Awaken", txlink.Call("Awaken", "name", "", "class", "")) + " | `Awaken(name, class)` |\n"
	out += "| " + link("Add quest", txlink.Call("AddQuest", "title", "", "difficulty", "", "stat", "")) + " | `AddQuest(title, difficulty, stat)` |\n"
	out += "| " + link("Complete quest", txlink.Call("CompleteQuest", "questID", "", "proof", "")) + " | `CompleteQuest(questID, proof)` |\n"
	out += "| " + link("Abandon quest", txlink.Call("AbandonQuest", "questID", "")) + " | `AbandonQuest(questID)` |\n"
	out += "| " + link("Claim Daily Quest", txlink.Call("ClaimDailyReward")) + " | `ClaimDailyReward()` |\n"
	out += "| " + link("Create Guild", txlink.Call("CreateGuild", "name", "")) + " | `CreateGuild(name)` |\n"
	out += "| " + link("Join Guild", txlink.Call("JoinGuild", "guildID", "")) + " | `JoinGuild(guildID)` |\n"
	out += "| " + link("Leave Guild", txlink.Call("LeaveGuild")) + " | `LeaveGuild()` |\n"
	out += "| " + link("Witness quest", txlink.Call("WitnessQuest", "questID", "")) + " | `WitnessQuest(questID)` |\n"
	out += "\n---\n" + link("← Hunter Association", base) + "\n"
	return out
}
