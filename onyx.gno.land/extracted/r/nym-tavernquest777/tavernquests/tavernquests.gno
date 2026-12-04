// Package tavernquests is a tavern quest board realm for Gno.land.
//
// A patron pins a quest to the board together with a reward in ugnot,
// which stays escrowed in the realm. Any adventurer can take the quest.
// When the work is done, the patron confirms completion and the escrow
// is paid out to the adventurer. Quests nobody finishes can be
// cancelled by the patron (while still open) or reclaimed after their
// deadline, so escrowed coins are never stuck in the realm.
//
// The realm also keeps a hall of fame: how many quests each adventurer
// has completed and how much they have been paid in total.
//
// Built for the Gnome Tavern Hackathon (Gno.land, Onyx testnet).
package tavernquests

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// QuestStatus is the lifecycle state of a quest.
type QuestStatus uint8

const (
	StatusOpen      QuestStatus = iota // on the board, waiting for an adventurer
	StatusTaken                        // an adventurer is working on it
	StatusCompleted                    // done; escrow paid to the adventurer
	StatusCancelled                    // patron withdrew it while open; escrow refunded
	StatusExpired                      // deadline passed unfinished; escrow refunded
)

// Quest is one posting on the board. It has no exported mutation
// methods; all changes go through the realm's functions below.
type Quest struct {
	ID             uint64
	Poster         address
	Adventurer     address
	Title          string
	Details        string
	Reward         int64 // ugnot, escrowed in the realm while open/taken
	PostedHeight   int64
	DeadlineHeight int64
	Status         QuestStatus
}

const (
	denomUGNOT = "ugnot"

	minDurationBlocks = 10      // ~a minute: long enough to be accepted
	maxDurationBlocks = 2000000 // generous upper bound (~months)
	maxTitleLen       = 80
	maxDetailsLen     = 512
)

var (
	quests      []*Quest          // index i holds quest ID i+1
	completedBy map[address]int   // adventurer -> quests completed
	earnedBy    map[address]int64 // adventurer -> total ugnot earned
	totalPaid   int64             // total ugnot paid out for completed quests
)

func init() {
	completedBy = make(map[address]int)
	earnedBy = make(map[address]int64)
}

// PostQuest pins a new quest to the board. The ugnot sent with the call
// (gnokey maketx call -send <amount>ugnot) becomes the escrowed reward:
// it must be at least 1 ugnot. durationBlocks is how long the quest
// stays valid, counted in blocks from the current height.
//
// The payment check below is a pair and must stay together: requiring a
// direct EOA call (IsUserCall) is what guarantees the origin-send
// envelope actually landed in this realm — an intermediate realm or a
// maketx-run script could otherwise show the envelope while keeping the
// coins. Returns the new quest ID.
func PostQuest(cur realm, title string, details string, durationBlocks int64) string {
	if !cur.Previous().IsUserCall() {
		panic("PostQuest: must be called directly by a user (maketx call)")
	}
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("PostQuest: title must be 1-80 characters")
	}
	if len(details) > maxDetailsLen {
		panic("PostQuest: details must be at most 512 characters")
	}
	if durationBlocks < minDurationBlocks || durationBlocks > maxDurationBlocks {
		panic("PostQuest: duration out of range")
	}
	reward := unsafe.OriginSend().AmountOf(denomUGNOT)
	if reward <= 0 {
		panic("PostQuest: attach a reward with -send <amount>ugnot")
	}

	poster := cur.Previous().Address()
	height := runtime.ChainHeight()
	id := uint64(len(quests)) + 1
	q := &Quest{
		ID:             id,
		Poster:         poster,
		Title:          title,
		Details:        details,
		Reward:         reward,
		PostedHeight:   height,
		DeadlineHeight: height + durationBlocks,
		Status:         StatusOpen,
	}
	quests = append(quests, q)

	chain.Emit("QuestPosted",
		"id", strconv.Itoa(int(id)),
		"poster", poster.String(),
		"reward", strconv.Itoa(int(reward)),
	)
	return strconv.Itoa(int(id))
}

// AcceptQuest takes an open quest off the board for the caller.
// The poster cannot accept their own quest.
func AcceptQuest(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("AcceptQuest: must be called directly by a user (maketx call)")
	}
	q := mustQuest(id)
	if q.Status != StatusOpen {
		panic("AcceptQuest: quest is not open")
	}
	if runtime.ChainHeight() > q.DeadlineHeight {
		panic("AcceptQuest: quest deadline has passed")
	}
	caller := cur.Previous().Address()
	if caller == q.Poster {
		panic("AcceptQuest: the poster cannot accept their own quest")
	}
	q.Adventurer = caller
	q.Status = StatusTaken

	chain.Emit("QuestAccepted",
		"id", strconv.Itoa(int(id)),
		"adventurer", caller.String(),
	)
}

// CompleteQuest is called by the poster once the adventurer has done
// the work. The full escrowed reward is paid to the adventurer.
func CompleteQuest(cur realm, id uint64) {
	q := mustQuest(id)
	caller := cur.Previous().Address()
	if caller != q.Poster {
		panic("CompleteQuest: only the poster can confirm completion")
	}
	if q.Status != StatusTaken {
		panic("CompleteQuest: quest is not in progress")
	}
	q.Status = StatusCompleted
	completedBy[q.Adventurer]++
	earnedBy[q.Adventurer] += q.Reward
	totalPaid += q.Reward
	payOut(cur, q.Adventurer, q.Reward)

	chain.Emit("QuestCompleted",
		"id", strconv.Itoa(int(id)),
		"adventurer", q.Adventurer.String(),
		"reward", strconv.Itoa(int(q.Reward)),
	)
}

// CancelQuest lets the poster withdraw a quest that nobody has taken
// yet. The escrow is refunded to the poster.
func CancelQuest(cur realm, id uint64) {
	q := mustQuest(id)
	caller := cur.Previous().Address()
	if caller != q.Poster {
		panic("CancelQuest: only the poster can cancel")
	}
	if q.Status != StatusOpen {
		panic("CancelQuest: only an open quest can be cancelled")
	}
	q.Status = StatusCancelled
	payOut(cur, q.Poster, q.Reward)

	chain.Emit("QuestCancelled", "id", strconv.Itoa(int(id)))
}

// ReclaimExpired refunds the escrow to the poster once the deadline of
// an unfinished quest has passed. Anyone may call it; the coins always
// go back to the poster.
func ReclaimExpired(cur realm, id uint64) {
	q := mustQuest(id)
	if q.Status != StatusOpen && q.Status != StatusTaken {
		panic("ReclaimExpired: quest is already settled")
	}
	if runtime.ChainHeight() <= q.DeadlineHeight {
		panic("ReclaimExpired: quest deadline has not passed yet")
	}
	q.Status = StatusExpired
	payOut(cur, q.Poster, q.Reward)

	chain.Emit("QuestExpired", "id", strconv.Itoa(int(id)))
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return len(quests)
}

// TotalPaid returns the total ugnot paid out for completed quests.
func TotalPaid() int64 {
	return totalPaid
}

// GetQuest returns a one-line summary of a quest, or an empty string
// for an unknown ID.
func GetQuest(id uint64) string {
	if id == 0 || id > uint64(len(quests)) {
		return ""
	}
	q := quests[id-1]
	return "#" + strconv.Itoa(int(q.ID)) +
		" [" + q.Status.String() + "] " +
		sanitize(q.Title) +
		" — reward " + strconv.Itoa(int(q.Reward)) + " ugnot" +
		", poster " + q.Poster.String() +
		", deadline block " + strconv.Itoa(int(q.DeadlineHeight))
}

// Render draws the quest board for gnoweb. With path "quest/<id>" it
// renders a single quest in full; otherwise it renders the whole board:
// open quests, quests in progress, recent completions, and the hall of
// fame. User-supplied text is sanitized before it reaches the page.
func Render(path string) string {
	if strings.HasPrefix(path, "quest/") {
		return renderQuest(path[len("quest/"):])
	}

	var b strings.Builder
	b.WriteString("# The Tavern Quest Board\n\n")
	b.WriteString("Pin a quest with a reward, take a quest, get paid. " +
		"Rewards are escrowed in the realm itself — no keeper holds the coins.\n\n")

	b.WriteString("## On the board (open quests)\n\n")
	open := 0
	for _, q := range quests {
		if q.Status == StatusOpen {
			b.WriteString("- " + GetQuest(q.ID) + "\n")
			open++
		}
	}
	if open == 0 {
		b.WriteString("The board is empty. Post the first quest!\n")
	}

	b.WriteString("\n## In progress\n\n")
	taken := 0
	for _, q := range quests {
		if q.Status == StatusTaken {
			b.WriteString("- " + GetQuest(q.ID) + " — adventurer " + q.Adventurer.String() + "\n")
			taken++
		}
	}
	if taken == 0 {
		b.WriteString("No adventurer is out on a quest right now.\n")
	}

	b.WriteString("\n## Hall of fame\n\n")
	if len(completedBy) == 0 {
		b.WriteString("No quests completed yet. Glory awaits.\n")
	} else {
		for addr, n := range completedBy {
			b.WriteString("- " + addr.String() + ": " +
				strconv.Itoa(n) + " quest(s), " +
				strconv.Itoa(int(earnedBy[addr])) + " ugnot earned\n")
		}
	}

	b.WriteString("\nTotal paid out so far: " + strconv.Itoa(int(totalPaid)) + " ugnot.\n")
	return b.String()
}

func renderQuest(idStr string) string {
	n, err := strconv.Atoi(idStr)
	if err != nil || n <= 0 || n > len(quests) {
		return "# Quest not found\n"
	}
	q := quests[n-1]
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.Itoa(int(q.ID)) + ": " + sanitize(q.Title) + "\n\n")
	b.WriteString(sanitize(q.Details) + "\n\n")
	b.WriteString("- Status: " + q.Status.String() + "\n")
	b.WriteString("- Reward: " + strconv.Itoa(int(q.Reward)) + " ugnot (escrowed)\n")
	b.WriteString("- Poster: " + q.Poster.String() + "\n")
	if q.Adventurer != "" {
		b.WriteString("- Adventurer: " + q.Adventurer.String() + "\n")
	}
	b.WriteString("- Posted at block: " + strconv.Itoa(int(q.PostedHeight)) + "\n")
	b.WriteString("- Deadline block: " + strconv.Itoa(int(q.DeadlineHeight)) + "\n")
	return b.String()
}

func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusTaken:
		return "taken"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	case StatusExpired:
		return "expired"
	default:
		return "unknown"
	}
}

func mustQuest(id uint64) *Quest {
	if id == 0 || id > uint64(len(quests)) {
		panic("quest not found")
	}
	return quests[id-1]
}

// payOut sends ugnot from the realm's own escrow balance.
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// sanitize flattens user text for safe inline markdown rendering:
// control characters and markdown metacharacters become spaces.
func sanitize(s string) string {
	r := []rune(s)
	for i, c := range r {
		switch c {
		case '\n', '\r', '\t', '|', '#', '`', '[', ']', '<', '>', '*', '_':
			r[i] = ' '
		}
	}
	return strings.TrimSpace(string(r))
}
