// Package tavernquest is "TavernQuest — The Gnome Tavern Quest Board",
// a Gno.land realm built for the Gnome Tavern Hackathon (DoraHacks).
//
// Travellers register a gnome, earn and spend "Mugs" (the tavern's
// internal points — no real coins move), order from the tavern menu,
// post bounties on the quest board, accept and complete each other's
// quests, climb the leaderboard, and leave notes on the tavern wall.
// Every action is a real on-chain transaction on the Onyx testnet.
package tavernquest

import (
	"strconv"
	"strings"
)

// RealmPath is this realm's on-chain path on the Onyx testnet.
const RealmPath = "gno.land/r/g15pexlzxl6rs9rcpjd88yftxsty4adufdl2w5ek/tavernquest"

// WelcomeMugs is the barkeep's welcome round: every new gnome starts
// with this many Mugs so it can order a drink or post a first quest.
const WelcomeMugs = 15

// Quest reward bounds (in Mugs).
const (
	MinQuestReward = 5
	MaxQuestReward = 100
)

// maxWallNotes caps the tavern wall; older notes fall off the wall.
const maxWallNotes = 30

// Quest statuses.
const (
	QuestOpen      = 0
	QuestAccepted  = 1
	QuestDone      = 2
	QuestCancelled = 3
)

// Gnome is one registered tavern patron.
type Gnome struct {
	Name         string
	Addr         address
	XP           int
	Mugs         int
	QuestsPosted int
	QuestsDone   int
	Orders       int
}

// Quest is one bounty posted on the quest board. The reward is held in
// escrow by the realm (deducted from the poster at posting time) and
// paid to the adventurer when the poster confirms completion.
type Quest struct {
	ID             int
	Poster         address
	PosterName     string
	Title          string
	Reward         int
	Status         int
	Adventurer     address
	AdventurerName string
}

// Note is one message pinned to the tavern wall.
type Note struct {
	Author string
	Text   string
}

// MenuItem is one entry on the tavern menu.
type MenuItem struct {
	Name  string
	Price int // in Mugs
	Blurb string
}

// menu is the tavern's food and drink list.
var menu = []MenuItem{
	{"Firefly Tea", 2, "Glows faintly. Tastes like summer rain."},
	{"Honey Mead", 3, "Brewed by bees with very high standards."},
	{"Ember Ale", 4, "Warm all the way down. Handle the mug with care."},
	{"Mushroom Stew", 5, "Eleven mushrooms. None of them suspicious."},
	{"Acorn Pie", 6, "A classic. The crust recipe is a guild secret."},
	{"Dragon-Pepper Soup", 9, "No dragons were consulted. Adventurers only."},
}

var (
	gnomes        = map[address]*Gnome{}
	nameIndex     = map[string]address{} // lowercased name -> owner
	joinOrder     []address              // registration order (deterministic iteration)
	quests        = map[int]*Quest{}
	questSeq      int // last issued quest ID
	wall          []Note
	totalOrders   int
	totalQuestsOK int
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// callerOf returns the address that directly called the realm.
func callerOf(cur realm) address {
	return cur.Previous().Address()
}

// mustGnome returns the caller's gnome or panics if not registered.
func mustGnome(addr address) *Gnome {
	g, ok := gnomes[addr]
	if !ok {
		panic("no gnome registered for this address — Register first")
	}
	return g
}

// levelFor converts XP into a tavern level (1 + one level per 25 XP).
func levelFor(xp int) int {
	return 1 + xp/25
}

// validName enforces the tavern's naming rules: 3–16 chars of letters,
// digits, spaces, underscores or hyphens, not starting/ending in space.
func validName(name string) bool {
	if len(name) < 3 || len(name) > 16 {
		return false
	}
	if strings.HasPrefix(name, " ") || strings.HasSuffix(name, " ") {
		return false
	}
	for _, r := range name {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == ' ' || r == '_' || r == '-':
		default:
			return false
		}
	}
	return true
}

// cleanText strips markdown control characters and newlines from
// user-supplied text before it is rendered or stored for display.
func cleanText(s string) string {
	replacer := strings.NewReplacer(
		"|", " ", "`", " ", "*", " ", "#", " ",
		"[", " ", "]", " ", "<", " ", ">", " ",
		"\n", " ", "\r", " ",
	)
	// Fields+Join also collapses the runs of spaces the replacements
	// leave behind, so stored text reads naturally.
	return strings.Join(strings.Fields(replacer.Replace(s)), " ")
}

// ---------------------------------------------------------------------------
// Actions (crossing functions — real transactions)
// ---------------------------------------------------------------------------

// Register creates a gnome for the caller. One gnome per address, and
// names are unique across the tavern (case-insensitive).
func Register(cur realm, name string) string {
	caller := callerOf(cur)
	if _, exists := gnomes[caller]; exists {
		panic("this address already has a gnome")
	}
	if !validName(name) {
		panic("invalid gnome name: 3-16 chars, letters/digits/space/_/- only")
	}
	key := strings.ToLower(name)
	if _, taken := nameIndex[key]; taken {
		panic("that gnome name is already taken")
	}
	g := &Gnome{
		Name: name,
		Addr: caller,
		Mugs: WelcomeMugs,
	}
	gnomes[caller] = g
	nameIndex[key] = caller
	joinOrder = append(joinOrder, caller)
	return "Welcome to the tavern, " + name + "! The barkeep pours you a welcome round: " +
		strconv.Itoa(WelcomeMugs) + " Mugs on your tab."
}

// Order buys one item from the menu with Mugs.
func Order(cur realm, itemID int) string {
	caller := callerOf(cur)
	g := mustGnome(caller)
	if itemID < 1 || itemID > len(menu) {
		panic("no such menu item")
	}
	item := menu[itemID-1]
	if g.Mugs < item.Price {
		panic("not enough Mugs for " + item.Name + " — complete quests to earn more")
	}
	g.Mugs -= item.Price
	g.Orders++
	g.XP++
	totalOrders++
	return g.Name + " orders " + item.Name + " (" + strconv.Itoa(item.Price) +
		" Mugs). " + item.Blurb + " Balance: " + strconv.Itoa(g.Mugs) + " Mugs."
}

// PostQuest posts a bounty on the quest board. The reward is escrowed
// from the poster's Mugs immediately.
func PostQuest(cur realm, title string, reward int) string {
	caller := callerOf(cur)
	g := mustGnome(caller)
	title = cleanText(title)
	if len(title) < 5 || len(title) > 60 {
		panic("quest title must be 5-60 characters")
	}
	if reward < MinQuestReward || reward > MaxQuestReward {
		panic("quest reward must be between " + strconv.Itoa(MinQuestReward) +
			" and " + strconv.Itoa(MaxQuestReward) + " Mugs")
	}
	if g.Mugs < reward {
		panic("not enough Mugs to escrow that reward")
	}
	g.Mugs -= reward
	g.QuestsPosted++
	questSeq++
	q := &Quest{
		ID:         questSeq,
		Poster:     caller,
		PosterName: g.Name,
		Title:      title,
		Reward:     reward,
		Status:     QuestOpen,
	}
	quests[q.ID] = q
	return "Quest #" + strconv.Itoa(q.ID) + " posted: \"" + title + "\" — bounty " +
		strconv.Itoa(reward) + " Mugs held in escrow."
}

// AcceptQuest lets a registered gnome take an open quest. A gnome
// cannot accept its own quest.
func AcceptQuest(cur realm, questID int) string {
	caller := callerOf(cur)
	g := mustGnome(caller)
	q, ok := quests[questID]
	if !ok {
		panic("no such quest")
	}
	if q.Status != QuestOpen {
		panic("that quest is not open")
	}
	if q.Poster == caller {
		panic("you cannot accept your own quest")
	}
	q.Status = QuestAccepted
	q.Adventurer = caller
	q.AdventurerName = g.Name
	return g.Name + " accepts quest #" + strconv.Itoa(q.ID) + ": \"" + q.Title +
		"\". Finish it, then ask " + q.PosterName + " to confirm completion."
}

// CompleteQuest is called by the quest's poster to confirm the work is
// done. The escrowed reward is paid to the adventurer, who also earns
// XP (10 + reward/5); the poster earns 3 XP for running a fair board.
func CompleteQuest(cur realm, questID int) string {
	caller := callerOf(cur)
	poster := mustGnome(caller)
	q, ok := quests[questID]
	if !ok {
		panic("no such quest")
	}
	if q.Poster != caller {
		panic("only the quest poster can confirm completion")
	}
	if q.Status != QuestAccepted {
		panic("that quest is not in progress")
	}
	adv, ok := gnomes[q.Adventurer]
	if !ok {
		panic("adventurer no longer registered")
	}
	adv.Mugs += q.Reward
	adv.XP += 10 + q.Reward/5
	adv.QuestsDone++
	poster.XP += 3
	q.Status = QuestDone
	totalQuestsOK++
	return "Quest #" + strconv.Itoa(q.ID) + " complete! " + adv.Name + " earns " +
		strconv.Itoa(q.Reward) + " Mugs and glory. The tavern cheers!"
}

// CancelQuest lets the poster withdraw an open (not yet accepted)
// quest and reclaim the escrowed reward.
func CancelQuest(cur realm, questID int) string {
	caller := callerOf(cur)
	g := mustGnome(caller)
	q, ok := quests[questID]
	if !ok {
		panic("no such quest")
	}
	if q.Poster != caller {
		panic("only the quest poster can cancel it")
	}
	if q.Status != QuestOpen {
		panic("only an open quest can be cancelled")
	}
	g.Mugs += q.Reward
	q.Status = QuestCancelled
	return "Quest #" + strconv.Itoa(q.ID) + " cancelled; " +
		strconv.Itoa(q.Reward) + " Mugs returned from escrow."
}

// LeaveNote pins a short note on the tavern wall.
func LeaveNote(cur realm, text string) string {
	caller := callerOf(cur)
	g := mustGnome(caller)
	text = cleanText(text)
	if len(text) < 1 || len(text) > 140 {
		panic("note must be 1-140 characters")
	}
	wall = append(wall, Note{Author: g.Name, Text: text})
	if len(wall) > maxWallNotes {
		wall = wall[len(wall)-maxWallNotes:]
	}
	return "Note pinned to the tavern wall."
}

// ---------------------------------------------------------------------------
// Views (read-only)
// ---------------------------------------------------------------------------

// GnomeCount returns how many gnomes are registered.
func GnomeCount() int {
	return len(joinOrder)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return questSeq
}

// Profile renders one gnome's profile card as plain text.
func Profile(addr address) string {
	g, ok := gnomes[addr]
	if !ok {
		return "No gnome registered for that address."
	}
	return g.Name + " — level " + strconv.Itoa(levelFor(g.XP)) +
		", XP " + strconv.Itoa(g.XP) +
		", Mugs " + strconv.Itoa(g.Mugs) +
		", quests done " + strconv.Itoa(g.QuestsDone) +
		", quests posted " + strconv.Itoa(g.QuestsPosted) +
		", drinks & meals ordered " + strconv.Itoa(g.Orders) + "."
}

// Menu renders the tavern menu as plain text.
func Menu() string {
	var b strings.Builder
	for i, item := range menu {
		b.WriteString(strconv.Itoa(i+1) + ". " + item.Name + " — " +
			strconv.Itoa(item.Price) + " Mugs. " + item.Blurb + "\n")
	}
	return b.String()
}

// questLine renders one quest as a single board line.
func questLine(q *Quest) string {
	status := ""
	switch q.Status {
	case QuestOpen:
		status = "OPEN"
	case QuestAccepted:
		status = "IN PROGRESS by " + q.AdventurerName
	case QuestDone:
		status = "DONE by " + q.AdventurerName
	case QuestCancelled:
		status = "CANCELLED"
	}
	return "#" + strconv.Itoa(q.ID) + " [" + status + "] \"" + q.Title +
		"\" — bounty " + strconv.Itoa(q.Reward) + " Mugs, posted by " + q.PosterName
}

// QuestBoard renders all quests, newest last, as plain text.
func QuestBoard() string {
	if questSeq == 0 {
		return "The quest board is empty. Post the first quest!"
	}
	var b strings.Builder
	for id := 1; id <= questSeq; id++ {
		if q, ok := quests[id]; ok {
			b.WriteString(questLine(q) + "\n")
		}
	}
	return b.String()
}

// ranked returns all gnomes sorted by XP (descending), ties broken by
// registration order. The sort is a simple selection sort — the tavern
// is small and determinism matters more than asymptotics.
func ranked() []*Gnome {
	out := make([]*Gnome, 0, len(joinOrder))
	for _, addr := range joinOrder {
		out = append(out, gnomes[addr])
	}
	for i := 0; i < len(out); i++ {
		best := i
		for j := i + 1; j < len(out); j++ {
			if out[j].XP > out[best].XP {
				best = j
			}
		}
		out[i], out[best] = out[best], out[i]
	}
	return out
}

// Leaderboard renders the top-10 gnomes by XP as plain text.
func Leaderboard() string {
	if len(joinOrder) == 0 {
		return "No gnomes yet — the tavern is quiet."
	}
	var b strings.Builder
	for i, g := range ranked() {
		if i >= 10 {
			break
		}
		b.WriteString(strconv.Itoa(i+1) + ". " + g.Name + " — level " +
			strconv.Itoa(levelFor(g.XP)) + ", XP " + strconv.Itoa(g.XP) +
			", quests done " + strconv.Itoa(g.QuestsDone) + "\n")
	}
	return b.String()
}

// TavernStats renders headline tavern counters as plain text.
func TavernStats() string {
	return "Gnomes registered: " + strconv.Itoa(len(joinOrder)) +
		". Quests posted: " + strconv.Itoa(questSeq) +
		". Quests completed: " + strconv.Itoa(totalQuestsOK) +
		". Drinks & meals served: " + strconv.Itoa(totalOrders) + "."
}
