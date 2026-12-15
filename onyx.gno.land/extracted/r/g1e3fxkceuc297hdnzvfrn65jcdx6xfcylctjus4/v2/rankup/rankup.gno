// Package rankup is a real-life to-do list run by an anime-inspired
// Hunter System. Awaken as an E-Rank Hunter, finish real tasks (quests)
// to gain XP and stats, clear the Daily Quest, join a Guild to clear
// Gates (boss fights) together, and collect an Echo from every boss.
//
// No website: the Render() pages on gnoweb are the whole app.
// No coins, no escrow, no admin powers.
package rankup

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// ---------- constants ----------

const (
	MaxOpenQuests     = 20
	MaxDailyCompletes = 10
	MaxGuildMembers   = 8
	MaxEchoesListed   = 20
	MaxRecent         = 10
	DailyQuestTarget  = 3
	DailyRewardXP     = 30
	GateClearXP       = 25
	WitnessXP         = 5
	MaxEchoPower      = 10
	MaxProofLen       = 140
	SecondsPerDay     = 86400
)

const (
	StatSTR = iota
	StatINT
	StatAGI
	StatVIT
	StatSEN
	numStats
)

const (
	ClassFighter = iota
	ClassMage
	ClassAssassin
	ClassHealer
	ClassRanger
	numClasses
)

const (
	QuestOpen = iota
	QuestDone
	QuestAbandoned
)

var (
	statNames  = [numStats]string{"STR", "INT", "AGI", "VIT", "SEN"}
	statHints  = [numStats]string{"body / workout", "study / code", "errands / speed", "health / habits", "create / social"}
	classNames = [numClasses]string{"Fighter", "Mage", "Assassin", "Healer", "Ranger"}
	// class affinity: Fighter->STR, Mage->INT, Assassin->AGI, Healer->VIT, Ranger->SEN
	classAffinity = [numClasses]int{StatSTR, StatINT, StatAGI, StatVIT, StatSEN}
	baseDamage    = [4]int{0, 10, 25, 50}
	gateRanks     = []string{"E", "D", "C", "B", "A", "S"}
	bossNames     = []string{
		"Procrastination Ogre",
		"Inbox Hydra",
		"Deadline Dragon",
		"Couch Potato Golem",
		"Notification Imp King",
		"Laundry Leviathan",
		"Bugbear of Unfinished Code",
		"Snooze Button Spectre",
	}
)

// ---------- types ----------

type Quest struct {
	ID         int
	Owner      address
	Title      string
	Difficulty int
	Stat       int
	Status     int
	Proof      string
	Damage     int
	DoneDay    int64
	Witnesses  []address
}

type Hunter struct {
	Addr         address
	Name         string
	Class        int
	XP           int
	Stats        [numStats]int
	QuestsDone   int
	WitnessesGot int
	Streak       int
	BestStreak   int
	LastDay      int64 // last UTC day with a completion (-1 = never)
	TodayDay     int64 // UTC day that TodayCount refers to
	TodayCount   int
	ClaimedDay   int64 // UTC day the Daily Quest reward was claimed (-1 = never)
	GuildID      int
	EchoCount    int
	Echoes       []string // latest MaxEchoesListed
	GatesCleared int
	OpenQuests   []int
	RecentDone   []int // latest MaxRecent quest IDs
	JoinedDay    int64
}

type Guild struct {
	ID           int
	Name         string
	Founder      address
	Members      []address
	BossLevel    int
	Damage       int
	GatesCleared int
	TotalDamage  int
	Recent       []int // latest MaxRecent quest IDs completed by members
}

// ---------- state ----------

var (
	hunters     avl.Tree // address string -> *Hunter
	quests      avl.Tree // padded quest ID -> *Quest
	guilds      avl.Tree // padded guild ID -> *Guild
	hunterOrder []address
	guildCount  int
	questCount  int

	totalCompleted int
	totalGates     int
	totalEchoes    int
)

// ---------- helpers ----------

func today() int64 {
	return time.Now().Unix() / SecondsPerDay
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getHunter(addr address) *Hunter {
	v := hunters.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Hunter)
}

func mustHunter(addr address) *Hunter {
	h := getHunter(addr)
	if h == nil {
		panic("[SYSTEM] You have not awakened yet. Call Awaken first.")
	}
	return h
}

func getQuest(id int) *Quest {
	v := quests.Get(padID(id))
	if v == nil {
		return nil
	}
	return v.(*Quest)
}

func mustQuest(id int) *Quest {
	q := getQuest(id)
	if q == nil {
		panic("[SYSTEM] Quest not found.")
	}
	return q
}

func getGuild(id int) *Guild {
	v := guilds.Get(padID(id))
	if v == nil {
		return nil
	}
	return v.(*Guild)
}

func mustGuild(id int) *Guild {
	g := getGuild(id)
	if g == nil {
		panic("[SYSTEM] Guild not found.")
	}
	return g
}

// validName allows letters, digits, spaces, '-', '_' and '.'.
// Keeping names simple means they are always safe to show on gnoweb.
func validName(s string, min, max int) bool {
	if len(s) < min || len(s) > max {
		return false
	}
	if strings.TrimSpace(s) != s {
		return false
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_' || c == '.'
		if !ok {
			return false
		}
	}
	return true
}

// validText checks free text length and rejects control characters.
func validText(s string, min, max int) bool {
	if len(s) < min || len(s) > max {
		return false
	}
	for _, c := range s {
		if c < 32 || c == 127 {
			return false
		}
	}
	return true
}

func removeInt(list []int, v int) []int {
	out := make([]int, 0, len(list))
	for _, x := range list {
		if x != v {
			out = append(out, x)
		}
	}
	return out
}

func pushRecent(list []int, v int, max int) []int {
	list = append(list, v)
	if len(list) > max {
		list = list[len(list)-max:]
	}
	return list
}

// rollDay resets the per-day counter when a new UTC day starts.
func (h *Hunter) rollDay(day int64) {
	if h.TodayDay != day {
		h.TodayDay = day
		h.TodayCount = 0
	}
}

// firstWord returns the first word of s, so form labels like
// "Hard (50 XP)" or "INT - study / code" parse to "Hard" / "INT".
func firstWord(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.IndexAny(s, " -("); i > 0 {
		s = s[:i]
	}
	return strings.ToLower(s)
}

func parseClass(s string) int {
	w := firstWord(s)
	for i, n := range classNames {
		if w == strings.ToLower(n) || w == strconv.Itoa(i) {
			return i
		}
	}
	panic("[SYSTEM] Class must be Fighter, Mage, Assassin, Healer or Ranger (or 0-4).")
}

func parseDifficulty(s string) int {
	switch firstWord(s) {
	case "1", "easy":
		return 1
	case "2", "medium":
		return 2
	case "3", "hard":
		return 3
	}
	panic("[SYSTEM] Difficulty must be Easy, Medium or Hard (or 1-3).")
}

func parseStat(s string) int {
	w := firstWord(s)
	for i, n := range statNames {
		if w == strings.ToLower(n) || w == strconv.Itoa(i) {
			return i
		}
	}
	panic("[SYSTEM] Stat must be STR, INT, AGI, VIT or SEN (or 0-4).")
}

// parseQuestRef reads a quest ID from "3", "#3" or "#3 Call mum".
func parseQuestRef(s string) int {
	s = strings.TrimPrefix(strings.TrimSpace(s), "#")
	end := 0
	for end < len(s) && s[end] >= '0' && s[end] <= '9' {
		end++
	}
	id, err := strconv.Atoi(s[:end])
	if end == 0 || err != nil {
		panic("[SYSTEM] Quest not found.")
	}
	return id
}

// callerOf returns the direct caller of a crossing function, guarded by
// cur.IsCurrent() as the Gno security guide recommends.
func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("[SYSTEM] spoofed realm")
	}
	return cur.Previous().Address()
}

// ---------- level / rank / titles (derived, never stored) ----------

// XPForLevel is the total XP needed to reach a level: 50 x L x (L-1).
// Lv2 = 100, Lv3 = 300, Lv5 = 1,000, Lv8 = 2,800, Lv12 = 6,600, Lv18 = 15,300.
func XPForLevel(level int) int {
	if level <= 1 {
		return 0
	}
	return 50 * level * (level - 1)
}

// LevelFromXP returns the level reached with the given total XP.
func LevelFromXP(xp int) int {
	level := 1
	for XPForLevel(level+1) <= xp {
		level++
	}
	return level
}

// RankForLevel maps level to Hunter Rank: E=Lv1, D=Lv3, C=Lv5, B=Lv8, A=Lv12, S=Lv18.
func RankForLevel(level int) string {
	switch {
	case level >= 18:
		return "S"
	case level >= 12:
		return "A"
	case level >= 8:
		return "B"
	case level >= 5:
		return "C"
	case level >= 3:
		return "D"
	}
	return "E"
}

func (h *Hunter) Level() int   { return LevelFromXP(h.XP) }
func (h *Hunter) Rank() string { return RankForLevel(h.Level()) }

// Title returns the highest title the Hunter has earned.
func (h *Hunter) Title() string {
	switch {
	case h.Rank() == "S":
		return "Sovereign of Discipline"
	case h.BestStreak >= 7:
		return "Unbroken"
	case h.EchoCount >= 3:
		return "Echo Keeper"
	case h.GatesCleared >= 1:
		return "Gate Crasher"
	case h.BestStreak >= 3:
		return "Daily Grinder"
	}
	return "Fresh Awakener"
}

// Titles returns every title the Hunter has earned, lowest first.
func (h *Hunter) Titles() []string {
	out := []string{"Fresh Awakener"}
	if h.BestStreak >= 3 {
		out = append(out, "Daily Grinder")
	}
	if h.GatesCleared >= 1 {
		out = append(out, "Gate Crasher")
	}
	if h.EchoCount >= 3 {
		out = append(out, "Echo Keeper")
	}
	if h.BestStreak >= 7 {
		out = append(out, "Unbroken")
	}
	if h.Rank() == "S" {
		out = append(out, "Sovereign of Discipline")
	}
	return out
}

// ---------- gates ----------

// GateRank cycles E, D, C, B, A, S by gates already cleared.
func (g *Guild) GateRank() string { return gateRanks[g.GatesCleared%len(gateRanks)] }

func (g *Guild) BossName() string { return bossNames[g.GatesCleared%len(bossNames)] }

// BossHP scales with boss level and guild size (min 2), so a solo
// guild cannot clear a Gate in one afternoon: 150 x level x max(2, members).
func (g *Guild) BossHP() int {
	n := len(g.Members)
	if n < 2 {
		n = 2
	}
	return 150 * g.BossLevel * n
}

func (g *Guild) isMember(addr address) bool {
	for _, m := range g.Members {
		if m == addr {
			return true
		}
	}
	return false
}

// ---------- public actions (transactions) ----------

// Awaken registers the caller as an E-Rank Hunter.
// name: 3-24 chars (letters, digits, space, - _ .).
// class: Fighter, Mage, Assassin, Healer, Ranger (or 0-4).
func Awaken(cur realm, name string, class string) string {
	caller := callerOf(cur)
	return awaken(caller, name, parseClass(class))
}

func awaken(caller address, name string, class int) string {
	if getHunter(caller) != nil {
		panic("[SYSTEM] You have already awakened.")
	}
	if !validName(name, 3, 24) {
		panic("[SYSTEM] Name must be 3-24 chars: letters, digits, space, - _ .")
	}
	h := &Hunter{
		Addr:       caller,
		Name:       name,
		Class:      class,
		LastDay:    -1,
		TodayDay:   today(),
		ClaimedDay: -1,
		JoinedDay:  today(),
	}
	for i := 0; i < numStats; i++ {
		h.Stats[i] = 10
	}
	hunters.Set(caller.String(), h)
	hunterOrder = append(hunterOrder, caller)
	return "[SYSTEM] Awakening complete. Hunter registered. Class: " + classNames[class] + ". Rank: E. Level: 1."
}

// AddQuest adds a real-life task to your quest list. Returns the quest ID.
// difficulty: Easy (10), Medium (25), Hard (50) — or 1, 2, 3.
// stat: STR body, INT study, AGI errands, VIT health, SEN create/social — or 0-4.
func AddQuest(cur realm, title string, difficulty string, stat string) int {
	h := mustHunter(callerOf(cur))
	return addQuest(h, title, parseDifficulty(difficulty), parseStat(stat))
}

func addQuest(h *Hunter, title string, difficulty int, stat int) int {
	title = strings.TrimSpace(title)
	if !validText(title, 3, 80) {
		panic("[SYSTEM] Quest title must be 3-80 characters.")
	}
	if len(h.OpenQuests) >= MaxOpenQuests {
		panic("[SYSTEM] Quest log full (20 open). Complete or abandon one first.")
	}
	questCount++
	q := &Quest{
		ID:         questCount,
		Owner:      h.Addr,
		Title:      title,
		Difficulty: difficulty,
		Stat:       stat,
		Status:     QuestOpen,
	}
	quests.Set(padID(q.ID), q)
	h.OpenQuests = append(h.OpenQuests, q.ID)
	return q.ID
}

// CompleteQuest marks your open quest done and applies XP, stats, streak
// and Gate damage. quest is the quest ID ("3" or "#3 Call mum").
// proof is an optional note (max 140 chars).
func CompleteQuest(cur realm, quest string, proof string) string {
	h := mustHunter(callerOf(cur))
	return completeQuest(h, parseQuestRef(quest), proof)
}

func completeQuest(h *Hunter, questID int, proof string) string {
	q := mustQuest(questID)
	if q.Owner != h.Addr {
		panic("[SYSTEM] This is not your quest.")
	}
	if q.Status != QuestOpen {
		panic("[SYSTEM] Quest is not open.")
	}
	proof = strings.TrimSpace(proof)
	if !validText(proof, 0, MaxProofLen) {
		panic("[SYSTEM] Proof note must be at most 140 characters.")
	}
	day := today()
	h.rollDay(day)
	if h.TodayCount >= MaxDailyCompletes {
		panic("[SYSTEM] Daily limit reached (10 quests). Rest, Hunter. Return tomorrow.")
	}

	levelBefore := h.Level()

	// damage = base + class affinity + echo power + streak bonus
	dmg := baseDamage[q.Difficulty]
	if classAffinity[h.Class] == q.Stat {
		dmg += 5
	}
	echoPower := h.EchoCount
	if echoPower > MaxEchoPower {
		echoPower = MaxEchoPower
	}
	dmg += echoPower

	streakMsg := ""
	if h.LastDay != day { // first completion of this UTC day
		if h.LastDay == day-1 {
			h.Streak++
		} else {
			h.Streak = 1
		}
		if h.Streak > h.BestStreak {
			h.BestStreak = h.Streak
		}
		bonus := h.Streak
		if bonus > 5 {
			bonus = 5
		}
		dmg += bonus * 2
		h.LastDay = day
		streakMsg = " Streak: " + strconv.Itoa(h.Streak) + " day(s)."
	}

	h.Stats[q.Stat] += q.Difficulty
	h.XP += dmg
	h.QuestsDone++
	h.TodayCount++
	h.OpenQuests = removeInt(h.OpenQuests, q.ID)
	h.RecentDone = pushRecent(h.RecentDone, q.ID, MaxRecent)

	q.Status = QuestDone
	q.Proof = proof
	q.Damage = dmg
	q.DoneDay = day
	totalCompleted++

	msg := "[SYSTEM] Quest complete. +" + strconv.Itoa(dmg) + " XP. " +
		statNames[q.Stat] + " +" + strconv.Itoa(q.Difficulty) + "." + streakMsg
	msg += " Daily Quest: " + strconv.Itoa(minInt(h.TodayCount, DailyQuestTarget)) + "/" + strconv.Itoa(DailyQuestTarget) + "."

	if h.GuildID != 0 {
		g := mustGuild(h.GuildID)
		g.Recent = pushRecent(g.Recent, q.ID, MaxRecent)
		g.Damage += dmg
		g.TotalDamage += dmg
		hp := g.BossHP()
		if g.Damage >= hp {
			msg += clearGate(g)
		} else {
			msg += " Gate boss HP: " + strconv.Itoa(hp-g.Damage) + "/" + strconv.Itoa(hp) + "."
		}
	}

	if h.Level() > levelBefore {
		msg += " [SYSTEM] LEVEL UP! Level " + strconv.Itoa(h.Level()) + ". Rank: " + h.Rank() + "."
	}
	return msg
}

// clearGate pays every current member, extracts an Echo for each, and
// opens the next, stronger Gate.
func clearGate(g *Guild) string {
	echo := "Echo of the " + g.BossName()
	for _, m := range g.Members {
		mh := getHunter(m)
		if mh == nil {
			continue
		}
		mh.XP += GateClearXP
		mh.GatesCleared++
		mh.EchoCount++
		mh.Echoes = append(mh.Echoes, echo)
		if len(mh.Echoes) > MaxEchoesListed {
			mh.Echoes = mh.Echoes[len(mh.Echoes)-MaxEchoesListed:]
		}
		totalEchoes++
	}
	g.GatesCleared++
	g.BossLevel++
	g.Damage = 0
	totalGates++
	return " [SYSTEM] GATE CLEARED! Echo extracted: " + echo + ". Every member +" + strconv.Itoa(GateClearXP) + " XP."
}

// AbandonQuest removes one of your open quests with no reward.
func AbandonQuest(cur realm, questID int) string {
	h := mustHunter(callerOf(cur))
	q := mustQuest(questID)
	if q.Owner != h.Addr {
		panic("[SYSTEM] This is not your quest.")
	}
	if q.Status != QuestOpen {
		panic("[SYSTEM] Quest is not open.")
	}
	q.Status = QuestAbandoned
	h.OpenQuests = removeInt(h.OpenQuests, q.ID)
	return "[SYSTEM] Quest abandoned."
}

// WitnessQuest lets a Guild member vouch for a completed quest.
// Each member can witness a given quest once. Owner gets +5 XP.
// This is social proof, not verification.
func WitnessQuest(cur realm, questID int) string {
	w := mustHunter(callerOf(cur))
	q := mustQuest(questID)
	if q.Status != QuestDone {
		panic("[SYSTEM] Only completed quests can be witnessed.")
	}
	if q.Owner == w.Addr {
		panic("[SYSTEM] You cannot witness your own quest.")
	}
	owner := mustHunter(q.Owner)
	if w.GuildID == 0 || w.GuildID != owner.GuildID {
		panic("[SYSTEM] You must be in the same Guild as the quest owner.")
	}
	for _, a := range q.Witnesses {
		if a == w.Addr {
			panic("[SYSTEM] You already witnessed this quest.")
		}
	}
	q.Witnesses = append(q.Witnesses, w.Addr)
	owner.XP += WitnessXP
	owner.WitnessesGot++
	return "[SYSTEM] Witness recorded. " + owner.Name + " +" + strconv.Itoa(WitnessXP) + " XP."
}

// ClaimDailyReward pays the Daily Quest reward once you complete 3 quests
// in the current UTC day: +30 XP and +1 to all 5 stats.
func ClaimDailyReward(cur realm) string {
	h := mustHunter(callerOf(cur))
	day := today()
	h.rollDay(day)
	if h.ClaimedDay == day {
		panic("[SYSTEM] Daily Quest reward already claimed today.")
	}
	if h.TodayCount < DailyQuestTarget {
		panic("[SYSTEM] Daily Quest not complete: " + strconv.Itoa(h.TodayCount) + "/" + strconv.Itoa(DailyQuestTarget) + " quests today.")
	}
	levelBefore := h.Level()
	h.ClaimedDay = day
	h.XP += DailyRewardXP
	for i := 0; i < numStats; i++ {
		h.Stats[i]++
	}
	msg := "[SYSTEM] Daily Quest complete. Reward: +30 XP, all stats +1."
	if h.Level() > levelBefore {
		msg += " [SYSTEM] LEVEL UP! Level " + strconv.Itoa(h.Level()) + ". Rank: " + h.Rank() + "."
	}
	return msg
}

// CreateGuild founds a Guild (3-32 chars) and joins it. Returns the Guild ID.
func CreateGuild(cur realm, name string) int {
	h := mustHunter(callerOf(cur))
	if h.GuildID != 0 {
		panic("[SYSTEM] You are already in a Guild. Leave it first.")
	}
	if !validName(name, 3, 32) {
		panic("[SYSTEM] Guild name must be 3-32 chars: letters, digits, space, - _ .")
	}
	guildCount++
	g := &Guild{
		ID:        guildCount,
		Name:      name,
		Founder:   h.Addr,
		Members:   []address{h.Addr},
		BossLevel: 1,
	}
	guilds.Set(padID(g.ID), g)
	h.GuildID = g.ID
	return g.ID
}

// JoinGuild joins an existing Guild with a free slot (max 8 members).
func JoinGuild(cur realm, guildID int) string {
	h := mustHunter(callerOf(cur))
	if h.GuildID != 0 {
		panic("[SYSTEM] You are already in a Guild. Leave it first.")
	}
	g := mustGuild(guildID)
	if len(g.Members) >= MaxGuildMembers {
		panic("[SYSTEM] Guild is full (8 members).")
	}
	g.Members = append(g.Members, h.Addr)
	h.GuildID = g.ID
	return "[SYSTEM] You joined " + g.Name + ". Gate: " + g.GateRank() + "-Rank, boss: " + g.BossName() + "."
}

// LeaveGuild leaves your current Guild. Your XP, stats and Echoes stay.
func LeaveGuild(cur realm) string {
	h := mustHunter(callerOf(cur))
	if h.GuildID == 0 {
		panic("[SYSTEM] You are not in a Guild.")
	}
	g := mustGuild(h.GuildID)
	out := make([]address, 0, len(g.Members))
	for _, m := range g.Members {
		if m != h.Addr {
			out = append(out, m)
		}
	}
	g.Members = out
	h.GuildID = 0
	return "[SYSTEM] You left " + g.Name + "."
}

// ---------- getters (read-only) ----------

// GetHunter returns a one-line summary of a Hunter, or "" if not awakened.
func GetHunter(addr address) string {
	h := getHunter(addr)
	if h == nil {
		return ""
	}
	return h.Name + " | " + classNames[h.Class] + " | Lv " + strconv.Itoa(h.Level()) +
		" | " + h.Rank() + "-Rank | XP " + strconv.Itoa(h.XP) +
		" | streak " + strconv.Itoa(h.Streak) + " | echoes " + strconv.Itoa(h.EchoCount) +
		" | guild " + strconv.Itoa(h.GuildID)
}

// GetGuild returns a one-line summary of a Guild, or "" if not found.
func GetGuild(id int) string {
	g := getGuild(id)
	if g == nil {
		return ""
	}
	return g.Name + " | members " + strconv.Itoa(len(g.Members)) + " | gate " + g.GateRank() +
		" | boss " + g.BossName() + " Lv " + strconv.Itoa(g.BossLevel) +
		" | HP " + strconv.Itoa(g.BossHP()-g.Damage) + "/" + strconv.Itoa(g.BossHP()) +
		" | gates cleared " + strconv.Itoa(g.GatesCleared)
}

// Stats returns global counters.
func Stats() string {
	return "hunters " + strconv.Itoa(hunters.Size()) + " | guilds " + strconv.Itoa(guilds.Size()) +
		" | quests done " + strconv.Itoa(totalCompleted) + " | gates cleared " + strconv.Itoa(totalGates) +
		" | echoes " + strconv.Itoa(totalEchoes)
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}
