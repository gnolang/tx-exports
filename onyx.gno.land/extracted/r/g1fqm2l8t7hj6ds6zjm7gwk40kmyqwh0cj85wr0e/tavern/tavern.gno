// Package tavern implements the Gnome Tavern Quest Board: a single
// self-contained realm where barkeeps post quests with a GNOT bounty
// escrowed into the realm, adventurers accept and complete them, and the
// realm pays the escrow out on the barkeep's confirmation.
//
// Lifecycle of a quest:
//
//	OPEN      -- posted by a barkeep, bounty escrowed in the realm
//	ACCEPTED  -- an adventurer has taken the quest
//	COMPLETED -- the adventurer marked the work done, awaiting confirmation
//	PAID      -- the barkeep confirmed; the escrow was paid to the adventurer
//	CANCELLED -- the barkeep withdrew the quest; the escrow was refunded
//
// All coin movement is real: posting a quest requires the bounty to be sent
// with the call (it lands in the realm's own bank account), confirmation
// sends it from the realm to the adventurer, and cancellation refunds it to
// the barkeep. The realm additionally tracks totalEscrow so its internal
// accounting can be audited against its bank balance at any time.
package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// DenomUgnot is the native denomination all bounties are denominated in.
const DenomUgnot = "ugnot"

// Quest statuses.
const (
	StatusOpen      = "OPEN"
	StatusAccepted  = "ACCEPTED"
	StatusCompleted = "COMPLETED"
	StatusPaid      = "PAID"
	StatusCancelled = "CANCELLED"
)

// Quest is a single posting on the board.
type Quest struct {
	ID          uint64
	Barkeep     address
	Title       string
	Description string
	Bounty      int64 // in ugnot, held in escrow while the quest is live
	Status      string
	Adventurer  address // set once the quest is accepted
}

// Patron is the registry entry for anyone who interacted with the board.
type Patron struct {
	Address   address
	Posted    uint64 // quests posted as barkeep
	Completed uint64 // quests completed and paid as adventurer
	Earned    int64  // total ugnot earned as adventurer
}

var (
	quests      = map[uint64]*Quest{}
	questOrder  []uint64 // quest IDs in posting order
	patrons     = map[address]*Patron{}
	patronOrder []address // patron addresses in first-seen order
	nextQuestID uint64
	totalEscrow int64 // ugnot currently locked in live quests
)

// PostQuest posts a new quest on the board. The bounty is whatever ugnot is
// sent with the call; those coins are held in escrow by the realm until the
// quest is paid out or refunded. Returns the new quest's ID.
//
// Only direct user calls are accepted: unsafe.OriginSend() describes a real
// receipt at this realm only when the caller is a pure EOA. An intermediate
// realm could otherwise consume the envelope and have this function record a
// bounty that was never paid in, draining the realm's balance later.
func PostQuest(cur realm, title string, description string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	barkeep := cur.Previous().Address()

	if strings.TrimSpace(title) == "" {
		panic("title must not be empty")
	}
	sent := unsafe.OriginSend()
	bounty := sent.AmountOf(DenomUgnot)
	if bounty <= 0 {
		panic("a ugnot bounty must be sent with the call")
	}
	if len(sent) != 1 {
		panic("send exactly one denomination: ugnot")
	}

	nextQuestID++
	q := &Quest{
		ID:          nextQuestID,
		Barkeep:     barkeep,
		Title:       title,
		Description: description,
		Bounty:      bounty,
		Status:      StatusOpen,
	}
	quests[q.ID] = q
	questOrder = append(questOrder, q.ID)
	totalEscrow += bounty

	patronOf(barkeep).Posted++
	return q.ID
}

// AcceptQuest assigns the caller as the adventurer of an open quest.
func AcceptQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.Barkeep {
		panic("barkeep cannot accept their own quest")
	}
	q.Adventurer = caller
	q.Status = StatusAccepted
	patronOf(caller) // register the patron on first interaction
}

// CompleteQuest marks an accepted quest as done by its adventurer. The
// bounty stays in escrow until the barkeep confirms with ConfirmQuest.
func CompleteQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.Status != StatusAccepted {
		panic("quest is not in progress")
	}
	if caller != q.Adventurer {
		panic("only the assigned adventurer can complete the quest")
	}
	q.Status = StatusCompleted
}

// ConfirmQuest is the barkeep's confirmation that the work is done. It pays
// the escrowed bounty from the realm's account to the adventurer. A quest
// can be paid exactly once: after payment its status is PAID and any further
// confirmation aborts.
func ConfirmQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if caller != q.Barkeep {
		panic("only the barkeep can confirm completion")
	}
	if q.Status != StatusCompleted {
		panic("quest is not awaiting confirmation")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, DenomUgnot) < q.Bounty {
		panic("insufficient escrow balance")
	}
	b.SendCoins(realmAddr, q.Adventurer, chain.NewCoins(chain.NewCoin(DenomUgnot, q.Bounty)))

	q.Status = StatusPaid
	totalEscrow -= q.Bounty
	p := patronOf(q.Adventurer)
	p.Completed++
	p.Earned += q.Bounty
}

// CancelQuest withdraws a quest that is still open or in progress and
// refunds the escrowed bounty to the barkeep.
func CancelQuest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if caller != q.Barkeep {
		panic("only the barkeep can cancel the quest")
	}
	if q.Status != StatusOpen && q.Status != StatusAccepted {
		panic("quest cannot be cancelled now")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, DenomUgnot) < q.Bounty {
		panic("insufficient escrow balance")
	}
	b.SendCoins(realmAddr, q.Barkeep, chain.NewCoins(chain.NewCoin(DenomUgnot, q.Bounty)))

	q.Status = StatusCancelled
	totalEscrow -= q.Bounty
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() uint64 {
	return uint64(len(questOrder))
}

// TotalEscrowed returns the ugnot currently locked in live quests,
// according to the realm's internal accounting.
func TotalEscrowed() int64 {
	return totalEscrow
}

// GetQuest returns a one-line summary of a quest, or an error string.
func GetQuest(id uint64) string {
	q, ok := quests[id]
	if !ok {
		return "quest not found"
	}
	return questLine(q)
}

// Leaderboard returns the patron leaderboard as markdown, ranked by GNOT
// earned (then by quests completed).
func Leaderboard() string {
	if len(patronOrder) == 0 {
		return "No patrons yet. Post or take a quest to join the board."
	}
	ranked := rankedPatrons()
	out := "## Tavern Leaderboard\n\n"
	out += "| # | Patron | Quests done | GNOT earned | Quests posted |\n"
	out += "|---|--------|-------------|-------------|---------------|\n"
	for i, p := range ranked {
		out += "| " + strconv.Itoa(i+1) + " | " + p.Address.String() +
			" | " + strconv.Itoa(int(p.Completed)) +
			" | " + formatGNOT(p.Earned) +
			" | " + strconv.Itoa(int(p.Posted)) + " |\n"
	}
	return out
}

// Render draws the quest board for gnoweb.
//
// Paths:
//   - ""            the full board (open quests, in progress, leaderboard)
//   - "leaderboard" the leaderboard only
//   - "<id>"        details of a single quest
func Render(path string) string {
	if path == "leaderboard" {
		return Leaderboard()
	}
	if path != "" {
		if id, err := strconv.ParseUint(path, 10, 64); err == nil {
			q, ok := quests[id]
			if !ok {
				return "# Quest not found\n\nNo quest with ID " + path + " is on the board."
			}
			return questDetail(q)
		}
		return "# Not found\n\nTry the board at the realm's home path."
	}

	out := "# The Gnome Tavern — Quest Board\n\n"
	out += "Barkeeps post quests with a GNOT bounty held in escrow by the realm. " +
		"Adventurers take a quest, do the work, and get paid when the barkeep confirms.\n\n"
	out += "**Quests posted:** " + strconv.Itoa(int(QuestCount())) +
		" · **Bounty in escrow:** " + formatGNOT(totalEscrow) + "\n\n"

	out += "## Open quests\n\n"
	open := questsWithStatus(StatusOpen)
	if len(open) == 0 {
		out += "No open quests right now — the board is quiet.\n\n"
	} else {
		for _, q := range open {
			out += "- " + questLine(q) + "\n"
		}
		out += "\n"
	}

	out += "## In progress\n\n"
	active := append(questsWithStatus(StatusAccepted), questsWithStatus(StatusCompleted)...)
	if len(active) == 0 {
		out += "No adventurer is out on a quest right now.\n\n"
	} else {
		for _, q := range active {
			out += "- " + questLine(q) + "\n"
		}
		out += "\n"
	}

	out += "## Completed quests\n\n"
	paid := questsWithStatus(StatusPaid)
	if len(paid) == 0 {
		out += "No quest has been completed yet. Glory awaits.\n\n"
	} else {
		for _, q := range paid {
			out += "- " + questLine(q) + "\n"
		}
		out += "\n"
	}

	out += Leaderboard()
	return out
}

// mustQuest loads a quest or panics.
func mustQuest(id uint64) *Quest {
	q, ok := quests[id]
	if !ok {
		panic("unknown quest ID")
	}
	return q
}

// patronOf returns the patron entry for addr, registering it on first sight.
func patronOf(addr address) *Patron {
	if p, ok := patrons[addr]; ok {
		return p
	}
	p := &Patron{Address: addr}
	patrons[addr] = p
	patronOrder = append(patronOrder, addr)
	return p
}

// questsWithStatus returns the quests with the given status, in posting order.
func questsWithStatus(status string) []*Quest {
	var out []*Quest
	for _, id := range questOrder {
		if q := quests[id]; q.Status == status {
			out = append(out, q)
		}
	}
	return out
}

// rankedPatrons returns patrons sorted by earnings, then completions, then
// first-seen order (stable for ties).
func rankedPatrons() []*Patron {
	ranked := make([]*Patron, 0, len(patronOrder))
	for _, addr := range patronOrder {
		ranked = append(ranked, patrons[addr])
	}
	// Insertion sort: patron counts are small and this keeps ties stable.
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && patronLess(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	return ranked
}

// patronLess reports whether a ranks ahead of b.
func patronLess(a, b *Patron) bool {
	if a.Earned != b.Earned {
		return a.Earned > b.Earned
	}
	return a.Completed > b.Completed
}

// questLine renders a one-line quest summary.
func questLine(q *Quest) string {
	line := "#" + strconv.Itoa(int(q.ID)) + " **" + q.Title + "** — " +
		formatGNOT(q.Bounty) + " · " + q.Status + " · posted by " + q.Barkeep.String()
	if q.Adventurer != address("") {
		line += " · adventurer " + q.Adventurer.String()
	}
	return line
}

// questDetail renders the full detail view of one quest.
func questDetail(q *Quest) string {
	out := "# Quest #" + strconv.Itoa(int(q.ID)) + ": " + q.Title + "\n\n"
	out += "- **Status:** " + q.Status + "\n"
	out += "- **Bounty:** " + formatGNOT(q.Bounty) + " (" + strconv.Itoa(int(q.Bounty)) + " ugnot)\n"
	out += "- **Barkeep:** " + q.Barkeep.String() + "\n"
	if q.Adventurer != address("") {
		out += "- **Adventurer:** " + q.Adventurer.String() + "\n"
	}
	out += "\n" + q.Description + "\n"
	return out
}

// formatGNOT renders a ugnot amount as a GNOT decimal string.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.Itoa(int(whole)) + " GNOT"
	}
	fracStr := strconv.Itoa(int(frac))
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.Itoa(int(whole)) + "." + fracStr + " GNOT"
}
