package dungeonroll_v2

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// RunState tracks a player's active or completed dungeon run on-chain.
type RunState struct {
	Player     address
	Floor      int
	HP         int
	MaxHP      int
	Potions    int
	FocusReady bool
	Shielded   bool
	Monster    string
	MonsterHP  int
	MonsterMax int
	Score      int
	Turn       int
	Alive      bool
	LastLog    string
}

type LeaderboardEntry struct {
	Player string
	Score  int
	Floor  int
}

const worldBossMaxHP = 250

var (
	runs             = make(map[string]*RunState)
	bestScore        = make(map[string]int)
	bestFloor        = make(map[string]int)
	totalRuns        int
	worldBossHP      = worldBossMaxHP
	worldBossSlays   int
	lastBossSlayer   string
)

var monsterNames = []string{
	"Goblin Scavenger",
	"Crypt Skeleton",
	"Obsidian Gargoyle",
	"Shadow Wraith",
	"Elder Wyrm",
}

// StartRun begins a fresh dungeon run for the calling player.
func StartRun(cur realm) {
	player := cur.Previous().Address()
	key := player.String()

	r := &RunState{
		Player:     player,
		Floor:      1,
		HP:         30,
		MaxHP:      30,
		Potions:    2,
		FocusReady: false,
		Shielded:   false,
		Score:      0,
		Turn:       1,
		Alive:      true,
		LastLog:    "Entered Floor 1! A Goblin Scavenger blocks the gate.",
	}
	spawnMonster(r)
	runs[key] = r
	totalRuns++

	chain.Emit("RunStarted", "player", key, "floor", "1")
}

// TakeAction executes a single player turn: "strike", "guard", "focus", or "heal".
func TakeAction(cur realm, action string) {
	player := cur.Previous().Address()
	key := player.String()
	r, ok := runs[key]
	if !ok || !r.Alive {
		panic("no active run: call StartRun first")
	}
	applyAction(r, key, action)
}

// PlayBatch executes up to 16 moves in one transaction using compact codes:
// 's' = strike, 'g' = guard, 'f' = focus, 'h' = heal (e.g. "fsgs").
func PlayBatch(cur realm, moves string) {
	player := cur.Previous().Address()
	key := player.String()
	r, ok := runs[key]
	if !ok || !r.Alive {
		panic("no active run: call StartRun first")
	}
	seq := strings.ToLower(strings.TrimSpace(moves))
	if len(seq) == 0 || len(seq) > 16 {
		panic("moves length must be between 1 and 16")
	}
	for i := 0; i < len(seq); i++ {
		if !r.Alive {
			break
		}
		var act string
		switch seq[i] {
		case 's':
			act = "strike"
		case 'g':
			act = "guard"
		case 'f':
			act = "focus"
		case 'h':
			act = "heal"
		default:
			panic("invalid move code: use s, g, f, or h")
		}
		applyAction(r, key, act)
	}
}

func applyAction(r *RunState, key string, action string) {
	act := strings.ToLower(strings.TrimSpace(action))
	roll := rollDie(key, r.Turn, 6)
	var logParts []string
	r.Shielded = false
	dealt := 0

	switch act {
	case "strike":
		dmg := 4 + roll
		if r.FocusReady {
			dmg = dmg * 2
			r.FocusReady = false
			logParts = append(logParts, "Focused Strike rolled "+strconv.Itoa(roll)+" for "+strconv.Itoa(dmg)+" CRIT dmg!")
		} else {
			logParts = append(logParts, "Strike rolled "+strconv.Itoa(roll)+" for "+strconv.Itoa(dmg)+" dmg.")
		}
		r.MonsterHP -= dmg
		dealt = dmg
	case "guard":
		r.Shielded = true
		counter := 2 + (roll / 2)
		r.MonsterHP -= counter
		dealt = counter
		logParts = append(logParts, "Raised Shield & countered for "+strconv.Itoa(counter)+" dmg.")
	case "focus":
		r.FocusReady = true
		logParts = append(logParts, "Focused energy — next Strike deals 2x damage!")
	case "heal":
		if r.Potions <= 0 {
			panic("no potions remaining")
		}
		r.Potions--
		healed := 10 + roll
		r.HP += healed
		if r.HP > r.MaxHP {
			r.HP = r.MaxHP
		}
		logParts = append(logParts, "Drank potion (+"+strconv.Itoa(healed)+" HP).")
	default:
		panic("invalid action: must be strike, guard, focus, or heal")
	}

	if dealt > 0 {
		damageWorldBoss(key, dealt)
	}

	if r.MonsterHP <= 0 {
		bonus := r.Floor * 25
		r.Score += bonus
		recordBest(key, r.Score, r.Floor)
		r.Floor++
		r.HP += 4
		if r.HP > r.MaxHP {
			r.HP = r.MaxHP
		}
		spawnMonster(r)
		r.Turn++
		r.LastLog = strings.Join(logParts, " ") + " Monster defeated! (+" + strconv.Itoa(bonus) + " pts) -> Advanced to Floor " + strconv.Itoa(r.Floor) + "!"
		chain.Emit("FloorCleared", "player", key, "floor", strconv.Itoa(r.Floor-1), "score", strconv.Itoa(r.Score))
		return
	}

	enemyRoll := rollDie(key, r.Turn+17, 6)
	enemyDmg := 2 + r.Floor + (enemyRoll / 2)
	if r.Shielded {
		enemyDmg = enemyDmg / 2
	}
	r.HP -= enemyDmg
	logParts = append(logParts, r.Monster+" hit for "+strconv.Itoa(enemyDmg)+" dmg.")

	if r.HP <= 0 {
		r.HP = 0
		r.Alive = false
		recordBest(key, r.Score, r.Floor)
		logParts = append(logParts, "You fell on Floor "+strconv.Itoa(r.Floor)+"! Final Score: "+strconv.Itoa(r.Score))
		chain.Emit("RunEnded", "player", key, "floor", strconv.Itoa(r.Floor), "score", strconv.Itoa(r.Score))
	} else {
		r.Turn++
	}

	r.LastLog = strings.Join(logParts, " ")
}

func damageWorldBoss(player string, dmg int) {
	worldBossHP -= dmg
	if worldBossHP <= 0 {
		worldBossSlays++
		lastBossSlayer = player
		worldBossHP = worldBossMaxHP
		chain.Emit("WorldBossSlain", "slayer", player, "totalSlays", strconv.Itoa(worldBossSlays))
	}
}

// GetRunJSON returns a player's current run state as JSON for vm/qeval.
func GetRunJSON(playerAddr string) string {
	r, ok := runs[strings.TrimSpace(playerAddr)]
	if !ok {
		return ""
	}
	return `{"player":` + strconv.Quote(r.Player.String()) +
		`,"floor":` + strconv.Itoa(r.Floor) +
		`,"hp":` + strconv.Itoa(r.HP) +
		`,"maxHp":` + strconv.Itoa(r.MaxHP) +
		`,"potions":` + strconv.Itoa(r.Potions) +
		`,"focusReady":` + boolStr(r.FocusReady) +
		`,"monster":` + strconv.Quote(r.Monster) +
		`,"monsterHp":` + strconv.Itoa(r.MonsterHP) +
		`,"monsterMax":` + strconv.Itoa(r.MonsterMax) +
		`,"score":` + strconv.Itoa(r.Score) +
		`,"turn":` + strconv.Itoa(r.Turn) +
		`,"alive":` + boolStr(r.Alive) +
		`,"lastLog":` + strconv.Quote(r.LastLog) + `}`
}

// GetWorldJSON returns the shared Tavern World Boss status as JSON for vm/qeval.
func GetWorldJSON() string {
	return `{"bossHp":` + strconv.Itoa(worldBossHP) +
		`,"bossMaxHp":` + strconv.Itoa(worldBossMaxHP) +
		`,"slays":` + strconv.Itoa(worldBossSlays) +
		`,"lastSlayer":` + strconv.Quote(lastBossSlayer) +
		`,"totalRuns":` + strconv.Itoa(totalRuns) + `}`
}

// GetLeaderboardJSON returns top 20 adventurers sorted by score for vm/qeval.
func GetLeaderboardJSON() string {
	entries := topEntries(20)
	var sb strings.Builder
	sb.WriteString("[")
	for i, e := range entries {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"player":` + strconv.Quote(e.Player) + `,"score":` + strconv.Itoa(e.Score) + `,"floor":` + strconv.Itoa(e.Floor) + `}`)
	}
	sb.WriteString("]")
	return sb.String()
}

// Render displays the live DungeonRoll arena, inline SVG status card, and global leaderboard in gnoweb.
func Render(path string) string {
	if strings.HasPrefix(path, "?player=") {
		addr := strings.TrimPrefix(path, "?player=")
		return renderPlayer(addr)
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# DungeonRoll — On-Chain Tactical Dice Arena\n\n")
	sb.WriteString("A deterministic turn-based roguelike with **batch-turn combos** (`PlayBatch`) and a **shared Tavern World Boss** on Gno.land (`onyx-1`).\n\n")
	sb.WriteString(renderWorldSVG())
	sb.WriteString("\n\n")
	sb.WriteString("- **Total Runs Started:** " + strconv.Itoa(totalRuns) + "\n")
	sb.WriteString("- **Tavern Boss HP:** " + strconv.Itoa(worldBossHP) + "/" + strconv.Itoa(worldBossMaxHP) + " (**Slays:** " + strconv.Itoa(worldBossSlays) + ")\n")
	sb.WriteString("- **Adventurers Ranked:** " + strconv.Itoa(len(bestScore)) + "\n\n")
	sb.WriteString("### How to Play\n")
	sb.WriteString("1. Call `StartRun()` to enter Floor 1.\n")
	sb.WriteString("2. Call `TakeAction(\"strike\" | \"guard\" | \"focus\" | \"heal\")` or `PlayBatch(\"fsgs\")` for multi-turn combos in 1 tx.\n\n")

	entries := topEntries(20)
	if len(entries) == 0 {
		sb.WriteString("_No completed or scored runs yet._\n")
		return sb.String()
	}

	sb.WriteString("## Top Adventurers\n\n")
	sb.WriteString("| Rank | Adventurer | Best Score | Best Floor |\n")
	sb.WriteString("| --- | --- | --- | --- |\n")
	for i, e := range entries {
		sb.WriteString("| #" + strconv.Itoa(i+1) + " | [" + shortAddr(e.Player) + "](?player=" + e.Player + ") | " + strconv.Itoa(e.Score) + " | Floor " + strconv.Itoa(e.Floor) + " |\n")
	}
	return sb.String()
}

func renderWorldSVG() string {
	pct := (worldBossHP * 100) / worldBossMaxHP
	if pct < 0 {
		pct = 0
	}
	barW := (pct * 420) / 100
	return `<svg xmlns="http://www.w3.org/2000/svg" width="520" height="110" viewBox="0 0 520 110">` +
		`<rect x="2" y="2" width="516" height="106" rx="12" fill="#151221" stroke="#f59e0b" stroke-width="2"/>` +
		`<text x="20" y="34" fill="#f59e0b" font-family="monospace" font-size="16" font-weight="bold">SHARED TAVERN DRAGON BOSS</text>` +
		`<text x="20" y="58" fill="#f3effa" font-family="monospace" font-size="13">HP: ` + strconv.Itoa(worldBossHP) + ` / ` + strconv.Itoa(worldBossMaxHP) + `   |   Slays: ` + strconv.Itoa(worldBossSlays) + `</text>` +
		`<rect x="20" y="72" width="420" height="16" rx="8" fill="#0c0a12" stroke="#2f2847"/>` +
		`<rect x="20" y="72" width="` + strconv.Itoa(barW) + `" height="16" rx="8" fill="#ef4444"/>` +
		`</svg>`
}

func renderPlayer(addr string) string {
	addr = strings.TrimSpace(addr)
	r, ok := runs[addr]
	if !ok {
		return "# DungeonRoll\n\n_No run found for `" + addr + "`._\n\n[← Back to Arena]()\n"
	}
	status := "ALIVE"
	if !r.Alive {
		status = "DEFEATED"
	}
	var sb strings.Builder
	sb.WriteString("# Adventurer `" + shortAddr(addr) + "` (" + status + ")\n\n")
	sb.WriteString("- **Floor:** " + strconv.Itoa(r.Floor) + " | **Score:** " + strconv.Itoa(r.Score) + "\n")
	sb.WriteString("- **Hero HP:** " + strconv.Itoa(r.HP) + "/" + strconv.Itoa(r.MaxHP) + " | **Potions:** " + strconv.Itoa(r.Potions) + "\n")
	sb.WriteString("- **Enemy:** " + r.Monster + " (" + strconv.Itoa(r.MonsterHP) + "/" + strconv.Itoa(r.MonsterMax) + " HP)\n")
	sb.WriteString("- **Last Turn:** " + r.LastLog + "\n\n")
	sb.WriteString("[← Back to Arena]()\n")
	return sb.String()
}

func spawnMonster(r *RunState) {
	idx := (r.Floor - 1) % len(monsterNames)
	r.Monster = monsterNames[idx]
	r.MonsterMax = 10 + (r.Floor-1)*5
	r.MonsterHP = r.MonsterMax
}

func recordBest(key string, score int, floor int) {
	if score > bestScore[key] {
		bestScore[key] = score
	}
	if floor > bestFloor[key] {
		bestFloor[key] = floor
	}
}

func topEntries(limit int) []LeaderboardEntry {
	entries := make([]LeaderboardEntry, 0, len(bestScore))
	for k, sc := range bestScore {
		entries = append(entries, LeaderboardEntry{Player: k, Score: sc, Floor: bestFloor[k]})
	}
	for i := 1; i < len(entries); i++ {
		item := entries[i]
		j := i - 1
		for j >= 0 && (entries[j].Score < item.Score || (entries[j].Score == item.Score && entries[j].Player > item.Player)) {
			entries[j+1] = entries[j]
			j--
		}
		entries[j+1] = item
	}
	if len(entries) > limit {
		entries = entries[:limit]
	}
	return entries
}

func rollDie(addr string, salt int, sides int) int {
	h := uint64(time.Now().UnixNano()) + uint64(salt*1315423911)
	for i := 0; i < len(addr); i++ {
		h = h*31 + uint64(addr[i])
	}
	return int(h%uint64(sides)) + 1
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-4:]
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}
