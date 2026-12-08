// Package tavernboard is the Tavern Board: a quest board at the gnome
// tavern, built for the Gnome Tavern Hackathon (Gno.land, Dec 2026).
//
// Anyone can post a quest and stake a GNOT reward, held in escrow by
// this realm. Another gnome claims the quest; the poster releases the
// reward when the work is done. The board also keeps tavern notes,
// counts mugs served, and accepts tips for the keeper.
//
// Flow:
//  1. Poster: PostQuest("title", "details") with -send <reward>ugnot
//     (minimum 1000ugnot). The reward is locked in the realm.
//  2. Hunter: ClaimQuest(id) to take an open quest.
//  3. Poster: CompleteQuest(id) to release the escrowed reward to the
//     hunter. Or CancelQuest(id) to refund an unclaimed quest.
//  4. Hunter: UnclaimQuest(id) to give a claimed quest back to the board.
//
// Safety: functions that move coins only accept direct user calls
// (maketx call) and read the sent amount from unsafe.OriginSend, so a
// payment can never be faked through an intermediate realm. Escrow
// payouts use banker.BankerTypeRealmSend, which can only spend this
// realm's own coins.
//
// Everything is readable for free on gnoweb via Render.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	// minReward is the smallest quest reward, in ugnot (0.001 GNOT).
	minReward int64 = 1000
	// maxTitleLen / maxDetailsLen / maxNoteLen bound stored text.
	maxTitleLen   = 80
	maxDetailsLen = 500
	maxNoteLen    = 280
	// maxQuests / maxNotes bound on-chain state growth.
	maxQuests = 200
	maxNotes  = 200
)

// QuestStatus is the lifecycle of a quest.
type QuestStatus int

const (
	// QuestOpen can be claimed by anyone except the poster.
	QuestOpen QuestStatus = iota
	// QuestClaimed is taken by a hunter, waiting for completion.
	QuestClaimed
	// QuestCompleted paid its escrowed reward to the hunter.
	QuestCompleted
	// QuestCancelled refunded its escrowed reward to the poster.
	QuestCancelled
)

// String renders the status for the board.
func (s QuestStatus) String() string {
	switch s {
	case QuestOpen:
		return "open"
	case QuestClaimed:
		return "claimed"
	case QuestCompleted:
		return "completed"
	case QuestCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Quest is one board entry. Reward is the escrowed amount in ugnot.
type Quest struct {
	ID      int
	Poster  address
	Title   string
	Details string
	Reward  int64
	Status  QuestStatus
	Claimer address
}

// Note is a short message pinned on the tavern board.
type Note struct {
	ID     int
	Author address
	Text   string
}

var (
	quests      []*Quest
	notes       []*Note
	mugs        int
	tips        int64
	nextQuestID int
	nextNoteID  int
)

// require panics with msg unless cond holds.
func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// findQuest returns the quest with the given id, or nil.
func findQuest(id int) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	return nil
}

// shortAddr shortens an address for display, e.g. g1fzxftm...sg4j.
func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// mustBeUserCall rejects calls that do not come directly from a user
// transaction, so coin flows can never be routed through another realm.
func mustBeUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls are accepted")
	}
}

// sentUGNOT returns the ugnot amount sent with this call, or panics
// unless exactly one ugnot coin of at least min was sent.
func sentUGNOT(min int64) int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < min {
		panic("send at least " + strconv.FormatInt(min, 10) + "ugnot with this call")
	}
	return sent[0].Amount
}

// PostQuest posts a quest and locks its reward in escrow. Call with
// -send <reward>ugnot (minimum 1000ugnot). Returns the quest id.
func PostQuest(cur realm, title, details string) int {
	mustBeUserCall(cur)
	reward := sentUGNOT(minReward)
	title = strings.TrimSpace(title)
	details = strings.TrimSpace(details)
	require(title != "" && len(title) <= maxTitleLen, "title must be 1-80 characters")
	require(len(details) <= maxDetailsLen, "details must be at most 500 characters")
	require(len(quests) < maxQuests, "quest board is full")
	nextQuestID++
	q := &Quest{
		ID:      nextQuestID,
		Poster:  cur.Previous().Address(),
		Title:   title,
		Details: details,
		Reward:  reward,
		Status:  QuestOpen,
	}
	quests = append(quests, q)
	return q.ID
}

// ClaimQuest takes an open quest. The poster cannot claim their own quest.
func ClaimQuest(cur realm, id int) string {
	mustBeUserCall(cur)
	caller := cur.Previous().Address()
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == QuestOpen, "quest is not open")
	require(caller != q.Poster, "poster cannot claim their own quest")
	q.Status = QuestClaimed
	q.Claimer = caller
	return "quest #" + strconv.Itoa(id) + " claimed by " + shortAddr(caller)
}

// UnclaimQuest gives a claimed quest back to the board. Only the
// claimer can release it.
func UnclaimQuest(cur realm, id int) string {
	mustBeUserCall(cur)
	caller := cur.Previous().Address()
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == QuestClaimed, "quest is not claimed")
	require(caller == q.Claimer, "only the claimer can release this quest")
	q.Status = QuestOpen
	q.Claimer = address("")
	return "quest #" + strconv.Itoa(id) + " released back to the board"
}

// CompleteQuest releases the escrowed reward to the hunter. Only the
// poster can complete a claimed quest.
func CompleteQuest(cur realm, id int) string {
	mustBeUserCall(cur)
	caller := cur.Previous().Address()
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == QuestClaimed, "quest is not claimed")
	require(caller == q.Poster, "only the poster can complete this quest")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), q.Claimer, chain.NewCoins(chain.NewCoin("ugnot", q.Reward)))
	q.Status = QuestCompleted
	return "quest #" + strconv.Itoa(id) + " completed — " + strconv.FormatInt(q.Reward, 10) + "ugnot released to " + shortAddr(q.Claimer)
}

// CancelQuest refunds the escrowed reward to the poster. Only open
// (unclaimed) quests can be cancelled, and only by the poster.
func CancelQuest(cur realm, id int) string {
	mustBeUserCall(cur)
	caller := cur.Previous().Address()
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == QuestOpen, "only open quests can be cancelled")
	require(caller == q.Poster, "only the poster can cancel this quest")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), q.Poster, chain.NewCoins(chain.NewCoin("ugnot", q.Reward)))
	q.Status = QuestCancelled
	return "quest #" + strconv.Itoa(id) + " cancelled — reward refunded"
}

// PostNote pins a short message on the tavern board. Returns the note id.
func PostNote(cur realm, text string) int {
	mustBeUserCall(cur)
	text = strings.TrimSpace(text)
	require(text != "" && len(text) <= maxNoteLen, "note must be 1-280 characters")
	require(len(notes) < maxNotes, "note board is full")
	nextNoteID++
	n := &Note{ID: nextNoteID, Author: cur.Previous().Address(), Text: text}
	notes = append(notes, n)
	return n.ID
}

// ServeMug serves one more mug at the tavern and returns the new total.
func ServeMug(cur realm) int {
	mustBeUserCall(cur)
	mugs++
	return mugs
}

// TipTavern tips the keeper. Call with -send <amount>ugnot. Returns
// the total tips received so far.
func TipTavern(cur realm) int64 {
	mustBeUserCall(cur)
	tips += sentUGNOT(1)
	return tips
}

// QuestCount returns how many quests have ever been posted.
func QuestCount(_ realm) int {
	return len(quests)
}

// OpenQuestCount returns how many quests are open right now.
func OpenQuestCount(_ realm) int {
	n := 0
	for _, q := range quests {
		if q.Status == QuestOpen {
			n++
		}
	}
	return n
}

// NoteCount returns how many notes are pinned on the board.
func NoteCount(_ realm) int {
	return len(notes)
}

// MugsServed returns the total mugs served.
func MugsServed(_ realm) int {
	return mugs
}

// TipsTotal returns the total tips received, in ugnot.
func TipsTotal(_ realm) int64 {
	return tips
}

// RealmBalance returns the realm's current coin balance (escrow + tips).
func RealmBalance(cur realm) string {
	b := banker.NewReadonlyBanker()
	return b.GetCoins(cur.Address()).String()
}

// GetQuest returns a one-line summary of a quest, or "quest not found".
func GetQuest(_ realm, id int) string {
	q := findQuest(id)
	if q == nil {
		return "quest not found"
	}
	return "#" + strconv.Itoa(q.ID) + " [" + q.Status.String() + "] " + q.Title +
		" — " + strconv.FormatInt(q.Reward, 10) + "ugnot — by " + shortAddr(q.Poster)
}

// leaderboardEntry counts completed quests per hunter.
type leaderboardEntry struct {
	hunter address
	wins   int
}

// leaderboard returns hunters sorted by completed quests, best first.
func leaderboard() []leaderboardEntry {
	var board []leaderboardEntry
	for _, q := range quests {
		if q.Status != QuestCompleted {
			continue
		}
		found := -1
		for i, e := range board {
			if e.hunter == q.Claimer {
				found = i
				break
			}
		}
		if found >= 0 {
			board[found].wins++
		} else {
			board = append(board, leaderboardEntry{hunter: q.Claimer, wins: 1})
		}
	}
	// Simple sort, best first (board is small).
	for i := 0; i < len(board); i++ {
		for j := i + 1; j < len(board); j++ {
			if board[j].wins > board[i].wins {
				board[i], board[j] = board[j], board[i]
			}
		}
	}
	return board
}

// Render draws the tavern board as Markdown for gnoweb.
func Render(_ string) string {
	s := "# 🍺 Tavern Board\n\n"
	s += "A quest board at the gnome tavern. Post a quest, stake a reward in GNOT, " +
		"and let a fellow gnome claim it. Rewards are held in escrow by this realm " +
		"and released only when the poster confirms the work is done.\n\n"

	open, claimed, done, cancelled := 0, 0, 0, 0
	for _, q := range quests {
		switch q.Status {
		case QuestOpen:
			open++
		case QuestClaimed:
			claimed++
		case QuestCompleted:
			done++
		case QuestCancelled:
			cancelled++
		}
	}
	s += "## Board stats\n\n"
	s += "- Open quests: " + strconv.Itoa(open) + " · Claimed: " + strconv.Itoa(claimed) +
		" · Completed: " + strconv.Itoa(done) + " · Cancelled: " + strconv.Itoa(cancelled) + "\n"
	s += "- Mugs served: " + strconv.Itoa(mugs) + "\n"
	s += "- Tips to the keeper: " + strconv.FormatInt(tips, 10) + "ugnot\n"
	s += "- Notes pinned: " + strconv.Itoa(len(notes)) + "\n\n"

	s += "## Open quests\n\n"
	found := false
	for _, q := range quests {
		if q.Status != QuestOpen {
			continue
		}
		found = true
		s += "### #" + strconv.Itoa(q.ID) + " — " + q.Title + " (" + strconv.FormatInt(q.Reward, 10) + "ugnot)\n\n"
		if q.Details != "" {
			s += "> " + q.Details + "\n\n"
		}
		s += "Posted by " + shortAddr(q.Poster) + " — claim it with `ClaimQuest(" + strconv.Itoa(q.ID) + ")`.\n\n"
	}
	if !found {
		s += "_No open quests right now — post the first one and stake a reward!_\n\n"
	}

	s += "## Claimed quests\n\n"
	found = false
	for _, q := range quests {
		if q.Status != QuestClaimed {
			continue
		}
		found = true
		s += "- #" + strconv.Itoa(q.ID) + " — **" + q.Title + "** (" + strconv.FormatInt(q.Reward, 10) +
			"ugnot) — hunter " + shortAddr(q.Claimer) + "\n"
	}
	if !found {
		s += "_None claimed at the moment._\n\n"
	} else {
		s += "\n"
	}

	s += "## Hall of fame (completed quests)\n\n"
	found = false
	for _, q := range quests {
		if q.Status != QuestCompleted {
			continue
		}
		found = true
		s += "- #" + strconv.Itoa(q.ID) + " — **" + q.Title + "** (" + strconv.FormatInt(q.Reward, 10) +
			"ugnot) — completed by " + shortAddr(q.Claimer) + "\n"
	}
	if !found {
		s += "_No quest completed yet — be the first hunter to earn a reward!_\n\n"
	} else {
		s += "\n"
	}

	s += "## Leaderboard (quests completed)\n\n"
	board := leaderboard()
	if len(board) == 0 {
		s += "_No hunters on the board yet._\n\n"
	} else {
		for i, e := range board {
			s += strconv.Itoa(i+1) + ". " + shortAddr(e.hunter) + " — " + strconv.Itoa(e.wins) + " quest(s)\n"
		}
		s += "\n"
	}

	s += "## Tavern notes\n\n"
	if len(notes) == 0 {
		s += "_The board is quiet — pin the first note!_\n\n"
	} else {
		for _, n := range notes {
			s += "- _\"" + n.Text + "\"_ — " + shortAddr(n.Author) + "\n"
		}
		s += "\n"
	}

	s += "## How to play\n\n"
	s += "With `gnokey` (testnet Onyx, chain `onyx-1`):\n\n"
	s += "```\n"
	s += "# Post a quest with a 5000ugnot reward\n"
	s += "gnokey maketx call -pkgpath \"gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard\" -func PostQuest -args \"Fix the tavern sign\" -args \"Repaint the wooden sign by the door.\" -send 5000ugnot -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n"
	s += "# Claim quest #1, then the poster completes it to release the reward\n"
	s += "gnokey maketx call -pkgpath \"gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard\" -func ClaimQuest -args 1 -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n\n"
	s += "# Pin a note, serve a mug, or tip the keeper\n"
	s += "gnokey maketx call -pkgpath \"gno.land/r/g1fzxftmg64d066aqkzqc02suqfjtdnsd65dsg4j/tavernboard\" -func PostNote -args \"Best mead on the chain!\" -gas-fee 10000ugnot -gas-wanted 10000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n"
	s += "```\n"
	return s
}
