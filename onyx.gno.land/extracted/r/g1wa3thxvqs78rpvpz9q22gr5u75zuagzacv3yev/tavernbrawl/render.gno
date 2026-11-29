package tavernbrawl

// render.gno is the tavern's only frontend: gnoweb calls Render with the path
// after the realm's colon and shows the Markdown that comes back.

import (
	"strconv"
	"strings"

	"chain/runtime"
	"chain/runtime/unsafe"
)

// Render is the gnoweb entry point.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case path == "help":
		return renderHelp()
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "fighter/"):
		return renderFighter(strings.TrimPrefix(path, "fighter/"))
	case strings.HasPrefix(path, "log/"):
		return renderLog(strings.TrimPrefix(path, "log/"))
	case strings.HasPrefix(path, "boss/"):
		return renderBoss(strings.TrimPrefix(path, "boss/"))
	default:
		return "# Lost in the cellar\n\nThere is no page at `" + safe(path) + "`.\n\n[Back to the tavern](" + base() + ")\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TavernBrawl\n\n")
	b.WriteString("**A provably-fair brawl pit that lives inside gnoweb.** No frontend, no oracle, no tokens: ")
	b.WriteString("a fighter's sheet, the three cellar bosses, the ladder and every replay are Gno state.\n\n")
	b.WriteString("`" + strconv.Itoa(FighterCount()) + " fighters` · `" + strconv.Itoa(BattleCount()) + " bouts` · `" +
		n(goldWon) + " gold won`\n\n")

	b.WriteString("## Take a stool\n\n")
	b.WriteString("1. [Register a fighter](" + funcURL("Register") + ") — a name of 3 to 24 characters, one per address.\n")
	b.WriteString("2. [Challenge the Cellar Rat](" + funcURLArg("FightBoss", "bossID", "1") +
		") — win the purse, unlock the next boss.\n")
	b.WriteString("3. Duel anyone from the ladder — open a fighter and hit **Duel**.\n\n")
	b.WriteString("New here? [Read how the dice work](" + base() + ":help).\n\n")

	b.WriteString("## The cellar\n\n")
	if len(fighters) == 0 {
		b.WriteString("*The bosses are alone down there. Somebody should register.*\n\n")
	}
	b.WriteString("| Boss | HP | ATK | DEF | Purse | First clear |\n")
	b.WriteString("|---|---:|---:|---:|---:|---:|\n")
	for i, boss := range bosses {
		link := "[" + boss.Name + "](" + base() + ":boss/" + strconv.Itoa(i+1) + ")"
		b.WriteString("| " + link + " | " + strconv.Itoa(boss.HP) + " | " + strconv.Itoa(boss.ATK) +
			" | " + strconv.Itoa(boss.DEF) + " | " + strconv.Itoa(boss.Purse) + " gold | +" +
			strconv.Itoa(boss.XP) + " XP |\n")
	}
	b.WriteString("\n")

	b.WriteString("## The ladder\n\n")
	b.WriteString(leaderboardTable(10))
	b.WriteString("\n[Full ladder](" + base() + ":leaderboard)\n\n")

	b.WriteString("## Latest bouts\n\n")
	b.WriteString(recentTable(8))
	b.WriteString("\n")

	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# The ladder\n\n")
	b.WriteString("*Ranked by duels won, then bosses beaten, then gold.*\n\n")
	b.WriteString(leaderboardTable(50))
	b.WriteString("\n[Back to the tavern](" + base() + ")\n")
	return b.String()
}

func leaderboardTable(limit int) string {
	list := ladder()
	var b strings.Builder
	if len(list) == 0 {
		return "*No fighters yet. The ladder is a blank page.*\n"
	}
	b.WriteString("| # | Fighter | Lvl | Record | Bosses | Gold | Streak |\n")
	b.WriteString("|---:|---|---:|---:|---:|---:|---:|\n")
	shown := 0
	for i, f := range list {
		if i >= limit {
			break
		}
		shown++
		streak := "—"
		if f.Streak > 1 {
			streak = "W" + strconv.Itoa(f.Streak)
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + f.Name + "](" + base() + ":fighter/" + f.Owner.String() +
			") | " + strconv.Itoa(levelOf(f.XP)) + " | " + strconv.Itoa(f.Wins) + "–" + strconv.Itoa(f.Losses) +
			" | " + strconv.Itoa(f.BossesBeaten) + "/" + strconv.Itoa(len(bosses)) + " | " + n(f.Gold) +
			" | " + streak + " |\n")
	}
	if len(list) > shown {
		b.WriteString("\n*" + strconv.Itoa(len(list)-shown) + " more on the full ladder.*\n")
	}
	return b.String()
}

func recentTable(limit int) string {
	if len(logs) == 0 {
		return "*No bouts yet. The floor is swept and waiting.*\n"
	}
	var b strings.Builder
	b.WriteString("| Bout | Kind | Winner | Loser | Rounds | When |\n")
	b.WriteString("|---:|---|---|---|---:|---|\n")
	start := 0
	if len(logs) > limit {
		start = len(logs) - limit
	}
	for _, l := range logs[start:] {
		b.WriteString("| [" + strconv.FormatUint(l.ID, 10) + "](" + base() + ":log/" + strconv.FormatUint(l.ID, 10) +
			") | " + l.Kind + " | **" + l.Winner + "** | " + l.Loser + " | " + strconv.Itoa(l.Rounds) +
			" | " + ago(l.Height) + " |\n")
	}
	return b.String()
}

func renderFighter(raw string) string {
	addr := address(raw)
	f, ok := fighters[addr]
	if !ok {
		return "# No such fighter\n\n`" + safe(raw) + "` has never set foot in this tavern.\n\n[Back to the tavern](" + base() + ")\n"
	}

	var b strings.Builder
	level := levelOf(f.XP)
	b.WriteString("# " + f.Name + "\n\n")
	b.WriteString("`" + f.Owner.String() + "` · **level " + strconv.Itoa(level) + "** · joined " + ago(f.JoinedAt) + "\n\n")

	b.WriteString("**Record:** " + strconv.Itoa(f.Wins) + "–" + strconv.Itoa(f.Losses) +
		" · **boss clears:** " + strconv.Itoa(f.BossWins) +
		" · **gold:** " + n(f.Gold) +
		" · **best streak:** " + strconv.Itoa(f.BestStreak) +
		" · **bouts:** " + strconv.Itoa(f.Fights) + "\n\n")

	// Experience bar.
	b.WriteString("`XP  " + bar(xpIntoLevel(f.XP), 100, 24) + "  " + strconv.Itoa(xpIntoLevel(f.XP)) + "/100`\n\n")
	if level >= MaxLevel {
		b.WriteString("*Max level. The tavern has nothing left to teach.*\n\n")
	}

	// Sheet.
	stats := statsOf(f)
	b.WriteString("## Sheet\n\n")
	b.WriteString("| Stat | Value |\n|---|---:|\n")
	b.WriteString("| Health | " + strconv.Itoa(stats.MaxHP) + " |\n")
	b.WriteString("| Attack | " + strconv.Itoa(stats.ATK) + " |\n")
	b.WriteString("| Defence | " + strconv.Itoa(stats.DEF) + " |\n")
	b.WriteString("| Speed | " + strconv.Itoa(stats.SPD) + " |\n\n")

	// Boss progress.
	b.WriteString("## The cellar\n\n")
	b.WriteString("| Boss | Status | Action |\n|---|---|---|\n")
	for i, boss := range bosses {
		id := i + 1
		status := "locked"
		action := "—"
		mask := uint8(1) << uint(i)
		switch {
		case f.BossMask&mask != 0:
			status = "beaten"
		case id == f.BossesBeaten+1:
			status = "**next**"
			action = "[Challenge](" + funcURLArg("FightBoss", "bossID", strconv.Itoa(id)) + ")"
		}
		b.WriteString("| [" + boss.Name + "](" + base() + ":boss/" + strconv.Itoa(id) + ") | " + status + " | " + action + " |\n")
	}
	b.WriteString("\n")

	// Duel invitation.
	b.WriteString("## Call them out\n\n")
	b.WriteString("[Duel " + f.Name + "](" + funcURLArg("Duel", "opponent", f.Owner.String()) + ") — both fighters must be within " +
		strconv.Itoa(MaxLevelGap) + " levels.\n\n")

	// Their bouts.
	b.WriteString("## Their bouts\n\n")
	b.WriteString(fighterLogTable(f, 8))
	b.WriteString("\n[Back to the tavern](" + base() + ")\n")
	return b.String()
}

func fighterLogTable(f *Fighter, limit int) string {
	shown := 0
	var b strings.Builder
	b.WriteString("| Bout | Kind | Result | Opponent | Rounds | When |\n")
	b.WriteString("|---:|---|---|---|---:|---|\n")
	for i := len(logs) - 1; i >= 0 && shown < limit; i-- {
		l := logs[i]
		if l.AAddr != f.Owner && l.BAddr != f.Owner {
			continue
		}
		shown++
		result := "lost"
		if l.Winner == f.Name {
			result = "**won**"
		}
		opponent := l.A
		if l.A == f.Name {
			opponent = l.B
		}
		b.WriteString("| [" + strconv.FormatUint(l.ID, 10) + "](" + base() + ":log/" + strconv.FormatUint(l.ID, 10) +
			") | " + l.Kind + " | " + result + " | " + opponent + " | " + strconv.Itoa(l.Rounds) +
			" | " + ago(l.Height) + " |\n")
	}
	if shown == 0 {
		return "*No bouts yet. The first one is free.*\n"
	}
	return b.String()
}

func renderBoss(raw string) string {
	id, err := strconv.Atoi(raw)
	if err != nil || id < 1 || id > len(bosses) {
		return "# No such boss\n\nThe cellar holds " + strconv.Itoa(len(bosses)) + " bosses.\n\n[Back to the tavern](" + base() + ")\n"
	}
	boss := bosses[id-1]
	var b strings.Builder
	b.WriteString("# " + boss.Name + "\n\n")
	b.WriteString("> " + boss.Taunt + "\n\n")
	b.WriteString("| HP | ATK | DEF | SPD | Purse | First clear |\n")
	b.WriteString("|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(boss.HP) + " | " + strconv.Itoa(boss.ATK) + " | " + strconv.Itoa(boss.DEF) +
		" | " + strconv.Itoa(boss.SPD) + " | " + strconv.Itoa(boss.Purse) + " gold | +" + strconv.Itoa(boss.XP) + " XP |\n\n")
	b.WriteString("[Challenge " + boss.Name + "](" + funcURLArg("FightBoss", "bossID", strconv.Itoa(id)) +
		") · [Back to the tavern](" + base() + ")\n\n")
	if id < len(bosses) {
		b.WriteString("*Beating this one opens " + bosses[id].Name + ".*\n")
	}
	return b.String()
}

func renderLog(raw string) string {
	id, err := strconv.ParseUint(raw, 10, 64)
	if err != nil {
		return "# No such bout\n\n[Back to the tavern](" + base() + ")\n"
	}
	var found *BattleLog
	for _, l := range logs {
		if l.ID == id {
			found = l
			break
		}
	}
	if found == nil {
		return "# That bout has left the building\n\nOnly the last " + strconv.Itoa(MaxLogs) +
			" bouts are kept for replay.\n\n[Back to the tavern](" + base() + ")\n"
	}

	var b strings.Builder
	b.WriteString("# Bout " + strconv.FormatUint(found.ID, 10) + "\n\n")
	b.WriteString("**" + found.A + "** vs **" + found.B + "** · " + found.Kind + " · " + ago(found.Height) + "\n\n")
	b.WriteString("Winner: **" + found.Winner + "** in " + strconv.Itoa(found.Rounds) + " rounds.\n\n")
	b.WriteString("## Blow by blow\n\n")
	b.WriteString("```\n")
	for _, line := range found.Lines {
		b.WriteString(line + "\n")
	}
	b.WriteString("```\n\n")
	b.WriteString("The seed of this bout is public: `" + strconv.FormatInt(found.Height, 10) + "|" + found.A + "|" + found.B +
		"|bout` — the engine in `combat.gno` turns it into the same swings for anyone.\n\n")
	b.WriteString("[Back to the tavern](" + base() + ")\n")
	return b.String()
}

func renderHelp() string {
	pkg := "gno.land" + base()
	var b strings.Builder
	b.WriteString("# How TavernBrawl works\n\n")
	b.WriteString("TavernBrawl is a realm, not a website. Every action is a Gno transaction and every page is `Render()`. ")
	b.WriteString("Nothing here holds coins: gold is a score kept in this realm's state, and losing a brawl costs nothing.\n\n")

	b.WriteString("## The loop\n\n")
	b.WriteString("1. `Register(name)` — one fighter per address; stats are seeded from your address and the block you join on.\n")
	b.WriteString("2. `FightBoss(bossID)` — three bosses, in order. The first clear pays XP, every win pays gold.\n")
	b.WriteString("3. `Duel(opponent)` — both fighters must be registered and within " + strconv.Itoa(MaxLevelGap) + " levels.\n\n")

	b.WriteString("## The dice\n\n")
	b.WriteString("Each bout's seed is `height|fighterA|fighterB|boutNumber`. The engine hashes it with FNV-1a and drives a xorshift64 ")
	b.WriteString("generator; a swing is `ATK + roll(ATK/2+1) - DEF/2`, at least 1, with a 1-in-8 clean hit for 150%. ")
	b.WriteString("Thirty rounds at most; if both stand, the higher share of health wins.\n\n")
	b.WriteString("Because the seed is on-chain and the engine is pure, every replay in `log/<id>` can be checked by anyone: ")
	b.WriteString("same seed, same swings. There is no oracle and no house edge.\n\n")

	b.WriteString("## Levels\n\n")
	b.WriteString("XP comes from boss clears and duels. Level = 1 + XP/100, capped at " + strconv.Itoa(MaxLevel) + ". ")
	b.WriteString("Each level adds 12 health, 2 attack and 1 defence; speed is fixed at birth.\n\n")

	b.WriteString("## From a terminal\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkg + "\" -func \"Register\" \\\n")
	b.WriteString("  -args \"Kael\" -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n")
	b.WriteString("  -broadcast -chainid \"onyx-1\" -remote \"https://rpc.onyx.testnets.gno.land:443\" YOUR_KEY\n")
	b.WriteString("```\n\n")
	b.WriteString("[Back to the tavern](" + base() + ")\n")
	return b.String()
}

// --- formatting ---------------------------------------------------------

func ladder() []*Fighter {
	list := make([]*Fighter, 0, len(fighters))
	for _, f := range fighters {
		list = append(list, f)
	}
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && better(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

func better(a, b *Fighter) bool {
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.BossesBeaten != b.BossesBeaten {
		return a.BossesBeaten > b.BossesBeaten
	}
	if a.Gold != b.Gold {
		return a.Gold > b.Gold
	}
	return a.Name < b.Name
}

func base() string {
	p := unsafe.CurrentRealm().PkgPath()
	if p == "" {
		return "/r/tavernbrawl"
	}
	if strings.HasPrefix(p, "gno.land/") {
		p = p[len("gno.land/"):]
	}
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	return p
}

func funcURL(name string) string {
	return base() + "$help&func=" + name
}

func funcURLArg(name, key, value string) string {
	return funcURL(name) + "&" + key + "=" + urlValue(value)
}

func urlValue(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.' || c == '~' {
			b.WriteByte(c)
		} else {
			b.WriteString("%")
			b.WriteString(string("0123456789ABCDEF"[c>>4]))
			b.WriteString(string("0123456789ABCDEF"[c&15]))
		}
	}
	return b.String()
}

// safe keeps URL-path text from injecting Markdown or HTML.
func safe(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == ' ' || c == '-' || c == '_' || c == '.' || c == '/' {
			b.WriteByte(c)
		} else {
			b.WriteByte('?')
		}
	}
	return b.String()
}

func n(v int) string {
	s := strconv.Itoa(v)
	neg := strings.HasPrefix(s, "-")
	if neg {
		s = s[1:]
	}
	var out strings.Builder
	if neg {
		out.WriteString("-")
	}
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			out.WriteString(",")
		}
		out.WriteString(s[i : i+1])
	}
	return out.String()
}

func bar(value, max, width int) string {
	filled := 0
	if max > 0 {
		filled = value * width / max
	}
	if filled > width {
		filled = width
	}
	if filled < 0 {
		filled = 0
	}
	return "[" + strings.Repeat("#", filled) + strings.Repeat("-", width-filled) + "]"
}

func ago(height int64) string {
	now := runtime.ChainHeight()
	if now <= height {
		return "this block"
	}
	diff := now - height
	if diff == 1 {
		return "1 block ago"
	}
	return strconv.FormatInt(diff, 10) + " blocks ago"
}
