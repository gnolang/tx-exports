// Tavern Quest Board — a single on-chain notice board for the Gnome Tavern
// hackathon (DoraHacks, Dec 2026).
//
// Anyone can post a quest (a job/chore/adventure a tavern-goer needs done).
// Anyone except the poster can accept an open quest. The poster confirms
// completion, which earns the acceptor one renown. The board renders natively
// in gnoweb — no separate frontend is needed.
//
// State-changing functions are crossing functions: they take `cur realm` as
// their first parameter and derive the caller from cur.Previous(). The core
// logic lives in plain helpers that take an explicit caller address, so it
// can be unit-tested without a chain.
//
// Deployed (testnet, once funded) at:
// gno.land/r/g100nmpspghe9ezlvq280pt026n2unzkxyeqeq0u/tavernboard
package tavernboard

import (
	"sort"
	"strconv"
	"strings"
)

// QuestStatus is the lifecycle state of a quest.
type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusAccepted
	StatusCompleted
	StatusCancelled
)

// String renders a status for the board page.
func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusAccepted:
		return "Accepted"
	case StatusCompleted:
		return "Completed"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

// Quest is one notice pinned to the board.
type Quest struct {
	ID          uint
	Title       string
	Description string
	RewardNote  string
	Poster      address
	Acceptor    address
	Status      QuestStatus
}

// RenownEntry is one row of the renown leaderboard.
type RenownEntry struct {
	Addr   address
	Renown uint
}

// byRenown sorts leaderboard entries by renown (highest first), breaking
// ties by address so the order is deterministic on-chain.
type byRenown []RenownEntry

func (b byRenown) Len() int { return len(b) }
func (b byRenown) Less(i, j int) bool {
	if b[i].Renown != b[j].Renown {
		return b[i].Renown > b[j].Renown
	}
	return b[i].Addr < b[j].Addr
}
func (b byRenown) Swap(i, j int) { b[i], b[j] = b[j], b[i] }

var (
	quests    map[uint]*Quest
	nextQuest uint
	renown    map[address]uint
)

// ensureState lazily initialises realm state (maps start nil on a fresh
// deploy; the guard also makes unit tests independent of init order).
func ensureState() {
	if quests == nil {
		quests = make(map[uint]*Quest)
	}
	if renown == nil {
		renown = make(map[address]uint)
	}
	if nextQuest == 0 {
		nextQuest = 1
	}
}

// resetState clears all board state. Unit tests only — never called on-chain.
func resetState() {
	quests = make(map[uint]*Quest)
	renown = make(map[address]uint)
	nextQuest = 1
}

// getQuest returns the quest with the given id, or panics if there is none.
func getQuest(id uint) *Quest {
	ensureState()
	q, ok := quests[id]
	if !ok {
		panic("quest not found")
	}
	return q
}

// postQuest pins a new quest to the board and returns its id.
func postQuest(poster address, title, description, rewardNote string) uint {
	ensureState()
	if strings.TrimSpace(title) == "" {
		panic("quest title cannot be empty")
	}
	id := nextQuest
	nextQuest++
	quests[id] = &Quest{
		ID:          id,
		Title:       title,
		Description: description,
		RewardNote:  rewardNote,
		Poster:      poster,
		Status:      StatusOpen,
	}
	return id
}

// acceptQuest takes an open quest. The poster cannot accept their own quest.
func acceptQuest(caller address, id uint) {
	q := getQuest(id)
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.Poster {
		panic("poster cannot accept their own quest")
	}
	q.Acceptor = caller
	q.Status = StatusAccepted
}

// completeQuest marks an accepted quest done. Only the poster can confirm,
// and the acceptor earns one renown.
func completeQuest(caller address, id uint) {
	q := getQuest(id)
	if q.Status != StatusAccepted {
		panic("quest is not accepted")
	}
	if caller != q.Poster {
		panic("only the poster can confirm completion")
	}
	q.Status = StatusCompleted
	renown[q.Acceptor]++
}

// cancelQuest calls a quest off. Only the poster, and only before it is
// completed or already cancelled.
func cancelQuest(caller address, id uint) {
	q := getQuest(id)
	if caller != q.Poster {
		panic("only the poster can cancel a quest")
	}
	if q.Status == StatusCompleted || q.Status == StatusCancelled {
		panic("quest cannot be cancelled")
	}
	q.Status = StatusCancelled
}

// abandonQuest gives an accepted quest back to the board. Only the acceptor.
func abandonQuest(caller address, id uint) {
	q := getQuest(id)
	if q.Status != StatusAccepted {
		panic("quest is not accepted")
	}
	if caller != q.Acceptor {
		panic("only the acceptor can abandon a quest")
	}
	q.Acceptor = ""
	q.Status = StatusOpen
}

// leaderboard returns every address with renown > 0, best first.
func leaderboard() []RenownEntry {
	ensureState()
	entries := make([]RenownEntry, 0, len(renown))
	for addr, r := range renown {
		if r > 0 {
			entries = append(entries, RenownEntry{Addr: addr, Renown: r})
		}
	}
	sort.Sort(byRenown(entries))
	return entries
}

// --- Crossing functions (on-chain entry points) ---------------------------

// PostQuest pins a new quest to the board. Returns the quest id.
func PostQuest(cur realm, title, description, rewardNote string) uint {
	return postQuest(cur.Previous().Address(), title, description, rewardNote)
}

// AcceptQuest takes an open quest.
func AcceptQuest(cur realm, id uint) {
	acceptQuest(cur.Previous().Address(), id)
}

// CompleteQuest confirms an accepted quest is done and awards renown.
func CompleteQuest(cur realm, id uint) {
	completeQuest(cur.Previous().Address(), id)
}

// CancelQuest calls a quest off the board.
func CancelQuest(cur realm, id uint) {
	cancelQuest(cur.Previous().Address(), id)
}

// AbandonQuest returns an accepted quest to the open board.
func AbandonQuest(cur realm, id uint) {
	abandonQuest(cur.Previous().Address(), id)
}

// --- Query functions --------------------------------------------------------

// GetQuest returns a copy of the quest with the given id.
func GetQuest(id uint) Quest {
	return *getQuest(id)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() uint {
	ensureState()
	return uint(len(quests))
}

// Renown returns how many quests an address has completed.
func Renown(addr address) uint {
	ensureState()
	return renown[addr]
}

// Leaderboard returns the renown table, best first.
func Leaderboard() []RenownEntry {
	return leaderboard()
}

// sanitizeInline escapes user-supplied text before it is written into the
// rendered markdown page, so a quest title or description cannot inject
// headings, links, or other markdown (Render input is attacker-controlled).
// Newlines are flattened so a title cannot break out of its heading line.
func sanitizeInline(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"*", "\\*",
		"_", "\\_",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"#", "\\#",
		"!", "\\!",
		"<", "\\<",
		">", "\\>",
		"|", "\\|",
		"\n", " ",
		"\r", " ",
	)
	return r.Replace(s)
}

// --- Rendering --------------------------------------------------------------

// Render produces the tavern board page served by gnoweb.
func Render(_ string) string {
	ensureState()
	var b strings.Builder
	b.WriteString("# Tavern Quest Board\n\n")
	b.WriteString("Pin a quest, take a quest, earn renown. The barkeep keeps the ledger.\n\n")

	open, taken, done := questLists()
	writeQuestSection(&b, "## Open quests", open, true)
	writeQuestSection(&b, "## Quests in progress", taken, true)
	writeQuestSection(&b, "## Completed quests", done, false)

	b.WriteString("## Renown leaderboard\n\n")
	board := leaderboard()
	if len(board) == 0 {
		b.WriteString("No renown earned yet — be the first to finish a quest.\n")
	} else {
		for i, e := range board {
			b.WriteString(strconv.Itoa(i+1) + ". `" + e.Addr.String() + "` — " +
				strconv.FormatUint(uint64(e.Renown), 10) + " renown\n")
		}
	}
	return b.String()
}

// questLists splits quests into open / in-progress / completed, each sorted
// by id (oldest first).
func questLists() (open, taken, done []*Quest) {
	ensureState()
	for id := uint(1); id < nextQuest; id++ {
		q, ok := quests[id]
		if !ok {
			continue
		}
		switch q.Status {
		case StatusOpen:
			open = append(open, q)
		case StatusAccepted:
			taken = append(taken, q)
		case StatusCompleted:
			done = append(done, q)
		}
	}
	return open, taken, done
}

// writeQuestSection renders one section of the board.
func writeQuestSection(b *strings.Builder, heading string, qs []*Quest, showTaker bool) {
	b.WriteString(heading + "\n\n")
	if len(qs) == 0 {
		b.WriteString("— none —\n\n")
		return
	}
	for _, q := range qs {
		b.WriteString("### #" + strconv.FormatUint(uint64(q.ID), 10) + " " + sanitizeInline(q.Title) + "\n\n")
		if q.Description != "" {
			b.WriteString(sanitizeInline(q.Description) + "\n\n")
		}
		if q.RewardNote != "" {
			b.WriteString("Reward: " + sanitizeInline(q.RewardNote) + "\n\n")
		}
		b.WriteString("Posted by `" + q.Poster.String() + "`")
		if showTaker && q.Status == StatusAccepted {
			b.WriteString(" — taken by `" + q.Acceptor.String() + "`")
		}
		b.WriteString("\n\n")
	}
}
