// Tavern Tales — a tiny on-chain tavern game realm for the Gnome Tavern
// hackathon (Gno.land x DoraHacks, deadline 2026-12-18 09:00 WITA).
//
// Visitors take a seat at the bar, roll the tavern dice, draw a quest card,
// earn "cheers", and climb the hall leaderboard. Cheers can be spent buying
// a round for the house (the sink: 10 cheers, no cheers created in return),
// so the points keep meaning something. Render shows the hall,
// tonight's quests, and the leaderboard as Markdown in gnoweb.
//
// Stdlib-only on purpose: no gno.land/p imports, so the realm stays small
// (storage deposit is 100 ugnot/byte) and builds offline.
//
// Local dev path: gno.land/r/demo/tavern. At testnet deploy (Dec 16) the
// module path becomes gno.land/r/<g1addr>/tavern — same code, new path;
// update webPath below in the same step so Render links stay correct.
package tavern

import (
	"strconv"
	"strings"

	"chain/runtime"
)

const (
	maxSeats     = 12 // bar stools in the tavern
	maxName      = 24 // max display-name length
	roundCost    = 10 // cheers spent to buy a round for the house
	earnCooldown = 10 // min blocks between earning actions (anti-farm)
)

// A quest card: a deed worth a fixed cheers reward.
type quest struct {
	name   string
	reward int
}

var quests = [...]quest{
	{"Slay the Cellar Rat", 5},
	{"Sing the Gnome Anthem", 3},
	{"Brew a Mystery Ale", 7},
	{"Win the Darts Duel", 6},
	{"Tell a Tale of the Old Road", 4},
	{"Toast the Tavern Keeper", 2},
}

// A bar seat: who sits there, under what name.
type seat struct {
	taken bool
	who   address
	name  string
}

var (
	seats        [maxSeats]seat
	seatOf       = map[address]int{}
	cheers       = map[address]int{}
	lastRoll     = map[address]int{}
	lastQuest    = map[address]int{}
	roundsBought = map[address]int{}
	lastEarn     = map[address]int64{} // chain height of last earning action
	rollCount    int
	questCount   int
	totalRolls   int
	totalRounds  int
)

// TakeSeat claims the first free bar stool under the given display name.
func TakeSeat(cur realm, name string) string {
	caller := cur.Previous().Address()
	if _, ok := seatOf[caller]; ok {
		return "You already have a seat. Roll the dice or draw a quest!"
	}
	name = cleanName(name)
	if name == "" {
		name = "Nameless Patron"
	}
	for i := range seats {
		if !seats[i].taken {
			seats[i] = seat{taken: true, who: caller, name: name}
			seatOf[caller] = i
			return "Seat " + strconv.Itoa(i+1) + " is yours, " + name + "! Welcome to the tavern."
		}
	}
	return "The tavern is full — all 12 stools are taken. Come back later!"
}

// LeaveSeat frees the caller's stool so another traveller can sit.
func LeaveSeat(cur realm) string {
	caller := cur.Previous().Address()
	i, ok := seatOf[caller]
	if !ok {
		return "You have no seat to leave."
	}
	seats[i] = seat{}
	delete(seatOf, caller)
	return "You leave seat " + strconv.Itoa(i+1) + ". The stool stays warm for your return."
}

// earnGate: seated + past cooldown, else a refusal message.
func earnGate(caller address) string {
	if _, ok := seatOf[caller]; !ok {
		return "Take a seat first — cheers are earned from a stool."
	}
	height := runtime.ChainHeight()
	if last, ok := lastEarn[caller]; ok && height-last < earnCooldown {
		wait := earnCooldown - (height - last)
		return "The tavern keeper waves you off: catch your breath for " +
			strconv.FormatInt(wait, 10) + " more blocks before earning again."
	}
	lastEarn[caller] = height
	return ""
}

// RollDice rolls the tavern dice (1d6). The roll is worth its face value in
// cheers; a 6 is a critical roll worth +4 bonus cheers.
func RollDice(cur realm) string {
	caller := cur.Previous().Address()
	if msg := earnGate(caller); msg != "" {
		return msg
	}
	rollCount++
	totalRolls++
	roll := diceRoll(caller)
	lastRoll[caller] = roll
	earned := roll
	bonus := ""
	if roll == 6 {
		earned += 4
		bonus = " Critical roll! +4 bonus cheers."
	}
	cheers[caller] += earned
	return "You rolled a " + strconv.Itoa(roll) + "! +" + strconv.Itoa(earned) + " cheers (total " + strconv.Itoa(cheers[caller]) + ")." + bonus
}

// PickQuest draws a quest card from the deck and grants its cheers reward.
func PickQuest(cur realm) string {
	caller := cur.Previous().Address()
	if msg := earnGate(caller); msg != "" {
		return msg
	}
	questCount++
	idx := int((runtime.ChainHeight() + int64(questCount)) % int64(len(quests)))
	if idx < 0 {
		idx = -idx
	}
	q := quests[idx]
	lastQuest[caller] = idx
	cheers[caller] += q.reward
	return "Quest card: \"" + q.name + "\" — +" + strconv.Itoa(q.reward) + " cheers (total " + strconv.Itoa(cheers[caller]) + ")."
}

// BuyRound buys a round for the house: the tavern's cheers sink (D10).
// The caller must be seated and hold at least roundCost cheers; the cost
// is deducted and the round is counted. No cheers are created, so a round
// always drains exactly roundCost from the tavern total. Spending also
// lowers the buyer's leaderboard score — status (rounds bought, shown in
// the hall stats and on the patron page) against rank is the tradeoff that
// makes the sink a real choice instead of a free action.
func BuyRound(cur realm) string {
	caller := cur.Previous().Address()
	if _, ok := seatOf[caller]; !ok {
		return "Take a seat first — rounds are bought from a stool."
	}
	if cheers[caller] < roundCost {
		return "Buying a round costs " + strconv.Itoa(roundCost) + " cheers — you have " + strconv.Itoa(cheers[caller]) + ". Roll the dice or draw a quest first!"
	}
	cheers[caller] -= roundCost
	roundsBought[caller]++
	totalRounds++
	return "You buy a round for the house! -" + strconv.Itoa(roundCost) + " cheers (total " + strconv.Itoa(cheers[caller]) + "). The tavern roars. (Rounds bought: " + strconv.Itoa(roundsBought[caller]) + ")"
}

// CheersOf returns a patron's total cheers.
func CheersOf(patron address) int {
	return cheers[patron]
}

// RoundsBought returns how many rounds a patron has bought for the house.
func RoundsBought(patron address) int {
	return roundsBought[patron]
}

// TotalRounds returns all rounds bought in the tavern so far.
func TotalRounds() int {
	return totalRounds
}

// LastRollOf returns a patron's most recent dice roll (0 if never rolled).
func LastRollOf(patron address) int {
	return lastRoll[patron]
}

// LastQuestOf returns the index of a patron's most recent quest card
// (-1 if never drawn).
func LastQuestOf(patron address) int {
	idx, ok := lastQuest[patron]
	if !ok {
		return -1
	}
	return idx
}

// SeatsTaken returns how many bar stools are occupied.
func SeatsTaken() int {
	return len(seatOf)
}

// TotalCheers returns all cheers raised in the tavern so far.
func TotalCheers() int {
	total := 0
	for _, c := range cheers {
		total += c
	}
	return total
}

// diceRoll mixes chain height, roll counter, and caller address bytes into a
// 1..6 result. Gno has no randomness; the mix keeps rolls varied across
// blocks, callers, and successive rolls.
func diceRoll(caller address) int {
	mix := runtime.ChainHeight() + int64(rollCount)*7919
	s := caller.String()
	for i := 0; i < len(s); i++ {
		mix += int64(s[i]) * int64(i+1) * 31
	}
	if mix < 0 {
		mix = -mix
	}
	return int(mix%6) + 1
}

// patronScore is one leaderboard row.
type patronScore struct {
	who    address
	cheers int
}

// topPatrons returns the n highest-cheers patrons, ties broken by address.
func topPatrons(n int) []patronScore {
	board := make([]patronScore, 0, len(cheers))
	for who, c := range cheers {
		board = append(board, patronScore{who, c})
	}
	for i := 0; i < len(board); i++ {
		best := i
		for j := i + 1; j < len(board); j++ {
			if board[j].cheers > board[best].cheers ||
				(board[j].cheers == board[best].cheers && board[j].who.String() < board[best].who.String()) {
				best = j
			}
		}
		board[i], board[best] = board[best], board[i]
	}
	if len(board) > n {
		board = board[:n]
	}
	return board
}

// roundWord returns the singular/plural for a round count.
func roundWord(n int) string {
	if n == 1 {
		return "round"
	}
	return "rounds"
}

// cleanName strips Markdown-special characters and caps length, so a display
// name can never break out of the Render output.
func cleanName(name string) string {
	if len(name) > maxName {
		name = name[:maxName]
	}
	out := ""
	for _, r := range name {
		switch r {
		case '*', '_', '`', '#', '[', ']', '(', ')', '|', '<', '>', '\n', '\r':
			// dropped
		default:
			out += string(r)
		}
	}
	return strings.TrimSpace(out)
}

// webPath is this realm's gnoweb address. gnoweb serves a realm at
// /r/<namespace>/<name> and Render subpaths after a colon, so in-realm
// links must be absolute paths in that form — a bare "/seats" href
// resolves to the site root and 404s (verified against local gnoweb,
// 2026-12-15). Keep webPath in sync with the deployed package path.
const webPath = "/r/g1azkxzjv0zgafydfzk87y76sekwlxr8an8mm7w3/tavern"

// pageLink builds a Markdown link to one of this realm's Render pages.
func pageLink(label, sub string) string {
	return "[" + label + "](" + webPath + ":" + sub + ")"
}

// txLink builds a gnoweb transaction-form link ($help&func=...): it opens
// this realm's own maketx form for fn, so visitors can act from the
// browser with no separate frontend.
func txLink(label, fn string) string {
	return "[" + label + "](" + webPath + "$help&func=" + fn + ")"
}

// navBar is the page footer: realm pages plus the four actions.
func navBar() string {
	return "\n---\n\n[Hall](" + webPath + ") · " + pageLink("Seats", "seats") + " · " +
		pageLink("Leaderboard", "board") + " · " + pageLink("Quests", "quests") + "\n\n" +
		txLink("Take a seat", "TakeSeat") + " · " + txLink("Roll the dice", "RollDice") + " · " +
		txLink("Draw a quest", "PickQuest") + " · " + txLink("Buy a round", "BuyRound") + "\n"
}

// displayName is how a patron appears in lists: their seat name when
// seated, else a shortened address.
func displayName(who address) string {
	if i, ok := seatOf[who]; ok {
		return seats[i].name
	}
	s := who.String()
	if len(s) > 12 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

// patronLink links a patron's display name to their patron page.
func patronLink(who address) string {
	return pageLink(displayName(who), "patron/"+who.String())
}

// medal marks the top three leaderboard rows.
func medal(rank int) string {
	switch rank {
	case 1:
		return "🥇 "
	case 2:
		return "🥈 "
	case 3:
		return "🥉 "
	}
	return ""
}

// boardRow renders one leaderboard line: rank, linked name, cheers, rounds.
func boardRow(rank int, p patronScore) string {
	return strconv.Itoa(rank) + ". " + medal(rank) + patronLink(p.who) +
		" — **" + strconv.Itoa(p.cheers) + " cheers** · " +
		strconv.Itoa(RoundsBought(p.who)) + " " + roundWord(RoundsBought(p.who)) + " bought\n"
}

// Render is the tavern's built-in web UI (Markdown in gnoweb).
// Paths: "" hall, "seats", "board", "quests", "patron/<addr>".
func Render(path string) string {
	if i := strings.Index(path, "?"); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHall()
	case path == "seats":
		return renderSeats()
	case path == "board":
		return renderBoard()
	case path == "quests":
		return renderQuests()
	case len(parts) == 2 && parts[0] == "patron" && parts[1] != "":
		return renderPatron(address(parts[1]))
	default:
		return "# Tavern Tales\n\nUnknown corner of the tavern. Try the hall, seats, leaderboard, or quests below.\n" + navBar()
	}
}

func renderHall() string {
	var b strings.Builder
	b.WriteString("# 🍻 Tavern Tales\n\n")
	b.WriteString("Welcome to the tavern, traveller. Take a seat, roll the dice, draw a quest card, and earn **cheers** — then spend them buying a round for the house.\n\n")
	b.WriteString("**" + strconv.Itoa(SeatsTaken()) + " / " + strconv.Itoa(maxSeats) + "** stools taken · **" + strconv.Itoa(TotalCheers()) + "** cheers raised · **" + strconv.Itoa(totalRolls) + "** dice rolled · **" + strconv.Itoa(TotalRounds()) + "** " + roundWord(TotalRounds()) + " bought\n\n")
	b.WriteString("## How to play\n\n")
	b.WriteString("1. " + txLink("Take a seat", "TakeSeat") + " — cheers are earned from a stool.\n")
	b.WriteString("2. " + txLink("Roll the dice", "RollDice") + " (1d6, a 6 pays +4 bonus) or " + txLink("draw a quest card", "PickQuest") + " (+" + strconv.Itoa(quests[5].reward) + "–" + strconv.Itoa(quests[2].reward) + " cheers). One earning action per patron per " + strconv.Itoa(earnCooldown) + " blocks — no farming the deterministic dice.\n")
	b.WriteString("3. " + txLink("Buy a round", "BuyRound") + " for " + strconv.Itoa(roundCost) + " cheers: status in the hall, at the cost of leaderboard rank.\n\n")
	b.WriteString("## Tonight's quests\n\n")
	for _, q := range quests {
		b.WriteString("- " + q.name + " — **+" + strconv.Itoa(q.reward) + " cheers**\n")
	}
	b.WriteString("\n## Hall leaderboard\n\n")
	board := topPatrons(5)
	if len(board) == 0 {
		b.WriteString("No cheers yet — be the first to roll!\n")
	} else {
		for i, p := range board {
			b.WriteString(boardRow(i+1, p))
		}
	}
	b.WriteString(navBar())
	return b.String()
}

func renderSeats() string {
	var b strings.Builder
	b.WriteString("# Bar stools\n\n")
	b.WriteString("**" + strconv.Itoa(SeatsTaken()) + " / " + strconv.Itoa(maxSeats) + "** stools taken.\n\n")
	for i := range seats {
		if seats[i].taken {
			b.WriteString(strconv.Itoa(i+1) + ". " + patronLink(seats[i].who) + " — **" + strconv.Itoa(CheersOf(seats[i].who)) + " cheers**\n")
		} else {
			b.WriteString(strconv.Itoa(i+1) + ". *(empty)*\n")
		}
	}
	b.WriteString("\nAn empty stool has your name on it: " + txLink("take a seat", "TakeSeat") + ".\n")
	b.WriteString(navBar())
	return b.String()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Hall leaderboard\n\n")
	b.WriteString("Ranked by cheers held. Buying rounds spends cheers, so the most generous patron is rarely the top-ranked one — that tradeoff is the game.\n\n")
	board := topPatrons(10)
	if len(board) == 0 {
		b.WriteString("No cheers yet — be the first to roll!\n")
	} else {
		for i, p := range board {
			b.WriteString(boardRow(i+1, p))
		}
	}
	b.WriteString(navBar())
	return b.String()
}

func renderQuests() string {
	var b strings.Builder
	b.WriteString("# Tonight's quests\n\n")
	b.WriteString("Draw a card from the deck — the tavern picks which deed the night demands. One earning action per patron per " + strconv.Itoa(earnCooldown) + " blocks.\n\n")
	for i, q := range quests {
		b.WriteString(strconv.Itoa(i+1) + ". " + q.name + " — **+" + strconv.Itoa(q.reward) + " cheers**\n")
	}
	b.WriteString("\nFeeling lucky? " + txLink("Draw a quest card", "PickQuest") + " or " + txLink("roll the dice", "RollDice") + " instead.\n")
	b.WriteString(navBar())
	return b.String()
}

func renderPatron(patron address) string {
	var b strings.Builder
	b.WriteString("# " + displayName(patron) + "\n\n")
	b.WriteString("`" + patron.String() + "`\n\n")
	if i, ok := seatOf[patron]; ok {
		b.WriteString("Sitting at seat " + strconv.Itoa(i+1) + " as **" + seats[i].name + "**.\n\n")
	} else {
		b.WriteString("Not seated — standing at the bar.\n\n")
	}
	b.WriteString("**" + strconv.Itoa(CheersOf(patron)) + " cheers** · " +
		strconv.Itoa(RoundsBought(patron)) + " " + roundWord(RoundsBought(patron)) + " bought\n\n")
	if roll := LastRollOf(patron); roll > 0 {
		b.WriteString("- Last dice roll: **" + strconv.Itoa(roll) + "**\n")
	} else {
		b.WriteString("- Last dice roll: none yet\n")
	}
	if qi := LastQuestOf(patron); qi >= 0 {
		b.WriteString("- Last quest: **" + quests[qi].name + "** (+" + strconv.Itoa(quests[qi].reward) + " cheers)\n")
	} else {
		b.WriteString("- Last quest: none yet\n")
	}
	b.WriteString("- Earning: " + earnStatus(patron) + "\n")
	b.WriteString(navBar())
	return b.String()
}

// earnStatus tells a patron whether the earn gate would let them earn now.
func earnStatus(patron address) string {
	if _, ok := seatOf[patron]; !ok {
		return "take a seat first"
	}
	if last, ok := lastEarn[patron]; ok {
		wait := earnCooldown - (runtime.ChainHeight() - last)
		if wait > 0 {
			return "the keeper says catch your breath — " + strconv.FormatInt(wait, 10) + " blocks to go"
		}
	}
	return "ready to earn"
}
