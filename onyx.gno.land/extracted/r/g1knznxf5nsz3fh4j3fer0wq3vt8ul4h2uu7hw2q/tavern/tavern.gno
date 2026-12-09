// Package tavern is the Gnome Tavern Quest Board: an on-chain tavern
// notice-board where anyone can post a quest with a bounty escrowed in
// ugnot, adventurers claim it, submit proof of completion, and the poster
// releases the bounty. If a quest is cancelled before it is claimed, the
// escrow is refunded in full.
//
// Flow:
//
//  1. PostQuest(title, description) with `-send <reward>ugnot`
//     -> quest #id is OPEN, reward escrowed by the realm.
//  2. AddBounty(id) with `-send <amount>ugnot` -> anyone tops up the reward.
//  3. ClaimQuest(id) -> quest CLAIMED by the caller (one claimer at a time).
//  4. SubmitProof(id, proof) -> claimer attaches proof (text or URL).
//  5. ApproveQuest(id) -> poster only; bounty is paid to the claimer,
//     quest DONE, claimer reputation +1.
//  6. AbandonQuest(id) -> claimer gives up; quest back to OPEN.
//  7. CancelQuest(id) -> poster only, while OPEN; escrow refunded, CANCELLED.
//
// Money safety (follows the official atomicswap example pattern):
//
//   - Payable functions only accept a direct user call
//     (cur.Previous().IsUserCall()), so a foreign realm or `maketx run`
//     cannot attach a phantom `-send` envelope.
//   - The send envelope must be exactly one coin, denom "ugnot".
//   - Payouts only ever move coins FROM the realm's own address, via
//     banker.NewBanker(banker.BankerTypeRealmSend, cur).
//   - Rewards are capped (maxRewardUgnot) so additions cannot overflow int64.
package tavern

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------------------
// Constants & state
// ---------------------------------------------------------------------------

const (
	denomUgnot     = "ugnot"
	maxTitleLen    = 80
	maxDescLen     = 500
	maxProofLen    = 500
	maxRewardUgnot = 1000000000000000 // 1e15 ugnot = 1e9 GNOT, overflow guard
)

const (
	statusOpen      = "open"
	statusClaimed   = "claimed"
	statusDone      = "done"
	statusCancelled = "cancelled"
)

// Quest is one tavern quest. Stored in the quests map, keyed by ID.
type Quest struct {
	ID          int64
	Poster      address
	Claimer     address
	Title       string
	Description string
	Proof       string
	Reward      int64 // ugnot currently escrowed for this quest
	Status      string
}

var (
	quests        map[int64]*Quest
	nextQuestID   int64
	reputation    map[address]int64 // completed quests per adventurer
	totalEscrowed int64             // ugnot currently held for open/claimed quests
	totalPaidOut  int64             // ugnot released to adventurers, all time
	totalDone     int64             // quests completed, all time
)

func init() {
	quests = make(map[int64]*Quest)
	reputation = make(map[address]int64)
	nextQuestID = 1
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func mustGetQuest(id int64) *Quest {
	q, ok := quests[id]
	if !ok || q == nil {
		panic("tavern: unknown quest ID")
	}
	return q
}

// readPayment validates the `-send` envelope of a direct user call and
// returns the sender and the ugnot amount. It panics otherwise.
func readPayment(cur realm) (sender address, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("tavern: payment must be a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denomUgnot {
		panic("tavern: send exactly one coin of ugnot")
	}
	if sent[0].Amount <= 0 {
		panic("tavern: payment must be positive")
	}
	return cur.Previous().Address(), sent[0].Amount
}

// payFromRealm moves ugnot from this realm's own address to `to`.
func payFromRealm(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denomUgnot, amount)})
}

func validText(s string, maxLen int) bool {
	return len(s) > 0 && len(s) <= maxLen
}

// ---------------------------------------------------------------------------
// Crossing functions (state-changing, called via transactions)
// ---------------------------------------------------------------------------

// PostQuest posts a new quest and escrows the attached ugnot as its bounty.
// Call with: gnokey maketx call -func PostQuest -args "<title>" "<desc>"
// -send <reward>ugnot
func PostQuest(cur realm, title, description string) int64 {
	sender, amount := readPayment(cur)
	require(validText(title, maxTitleLen), "tavern: title must be 1-80 chars")
	require(validText(description, maxDescLen), "tavern: description must be 1-500 chars")
	require(amount <= maxRewardUgnot, "tavern: reward too large")

	id := nextQuestID
	nextQuestID++
	quests[id] = &Quest{
		ID:          id,
		Poster:      sender,
		Title:       title,
		Description: description,
		Reward:      amount,
		Status:      statusOpen,
	}
	totalEscrowed += amount
	return id
}

// AddBounty tops up the reward of an open or claimed quest.
func AddBounty(cur realm, id int64) {
	_, amount := readPayment(cur)
	q := mustGetQuest(id)
	require(q.Status == statusOpen || q.Status == statusClaimed, "tavern: quest is not active")
	require(q.Reward <= maxRewardUgnot-amount, "tavern: reward too large")
	q.Reward += amount
	totalEscrowed += amount
}

// ClaimQuest claims an open quest. Only one adventurer can hold a quest.
func ClaimQuest(cur realm, id int64) {
	caller := cur.Previous().Address()
	q := mustGetQuest(id)
	require(q.Status == statusOpen, "tavern: quest is not open")
	require(caller != q.Poster, "tavern: poster cannot claim own quest")
	q.Claimer = caller
	q.Status = statusClaimed
}

// AbandonQuest releases a claimed quest back to OPEN. Claimer only.
func AbandonQuest(cur realm, id int64) {
	caller := cur.Previous().Address()
	q := mustGetQuest(id)
	require(q.Status == statusClaimed, "tavern: quest is not claimed")
	require(caller == q.Claimer, "tavern: only the claimer can abandon")
	q.Claimer = ""
	q.Proof = ""
	q.Status = statusOpen
}

// SubmitProof attaches proof of completion. Claimer only, quest must be claimed.
func SubmitProof(cur realm, id int64, proof string) {
	caller := cur.Previous().Address()
	q := mustGetQuest(id)
	require(q.Status == statusClaimed, "tavern: quest is not claimed")
	require(caller == q.Claimer, "tavern: only the claimer can submit proof")
	require(validText(proof, maxProofLen), "tavern: proof must be 1-500 chars")
	q.Proof = proof
}

// ApproveQuest releases the escrowed bounty to the claimer. Poster only,
// quest must be claimed and have proof attached.
func ApproveQuest(cur realm, id int64) {
	caller := cur.Previous().Address()
	q := mustGetQuest(id)
	require(q.Status == statusClaimed, "tavern: quest is not claimed")
	require(caller == q.Poster, "tavern: only the poster can approve")
	require(q.Proof != "", "tavern: no proof submitted yet")
	require(q.Reward > 0, "tavern: nothing to pay out")

	reward := q.Reward
	payFromRealm(cur, q.Claimer, reward)
	q.Reward = 0
	q.Status = statusDone
	totalEscrowed -= reward
	totalPaidOut += reward
	totalDone++
	reputation[q.Claimer]++
}

// CancelQuest cancels an OPEN quest and refunds the full escrow to the
// poster. Poster only.
func CancelQuest(cur realm, id int64) {
	caller := cur.Previous().Address()
	q := mustGetQuest(id)
	require(q.Status == statusOpen, "tavern: only an open quest can be cancelled")
	require(caller == q.Poster, "tavern: only the poster can cancel")

	reward := q.Reward
	if reward > 0 {
		payFromRealm(cur, q.Poster, reward)
	}
	q.Reward = 0
	q.Status = statusCancelled
	totalEscrowed -= reward
}

// ---------------------------------------------------------------------------
// Read-only getters (callable via qeval / gnoweb, no transaction needed)
// ---------------------------------------------------------------------------

// GetQuest returns a one-line summary of a quest.
func GetQuest(id int64) string {
	q := mustGetQuest(id)
	return questLine(q)
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int64 {
	return nextQuestID - 1
}

// Reputation returns how many quests an address has completed.
func Reputation(who address) int64 {
	return reputation[who]
}

// TotalEscrowed returns ugnot currently held for active quests.
func TotalEscrowed() int64 {
	return totalEscrowed
}

// TotalPaidOut returns ugnot released to adventurers, all time.
func TotalPaidOut() int64 {
	return totalPaidOut
}

// TotalDone returns how many quests have been completed.
func TotalDone() int64 {
	return totalDone
}

func questLine(q *Quest) string {
	claimer := "-"
	if q.Claimer != "" {
		claimer = q.Claimer.String()
	}
	return "#" + strconv.FormatInt(q.ID, 10) +
		" [" + q.Status + "] " + q.Title +
		" | reward: " + strconv.FormatInt(q.Reward, 10) + "ugnot" +
		" | poster: " + q.Poster.String() +
		" | claimer: " + claimer
}

// ---------------------------------------------------------------------------
// Render (gnoweb homepage of the realm)
// ---------------------------------------------------------------------------

// Render is the tavern notice-board, served by gnoweb as Markdown.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🍺 Gnome Tavern — Quest Board\n\n")
	b.WriteString("Post a quest, escrow a bounty in ugnot, and adventurers will do the work. ")
	b.WriteString("The bounty is released only when the poster approves the proof — ")
	b.WriteString("cancel an open quest any time for a full refund.\n\n")
	b.WriteString("**Tavern stats:** ")
	b.WriteString(strconv.FormatInt(QuestCount(), 10) + " quests posted · ")
	b.WriteString(strconv.FormatInt(totalDone, 10) + " completed · ")
	b.WriteString(strconv.FormatInt(totalEscrowed, 10) + "ugnot escrowed · ")
	b.WriteString(strconv.FormatInt(totalPaidOut, 10) + "ugnot paid out\n\n")

	if path != "" {
		id, err := strconv.ParseInt(path, 10, 64)
		if err != nil {
			return "Unknown quest. Go back to the [board](/)."
		}
		q, ok := quests[id]
		if !ok || q == nil {
			return "Unknown quest. Go back to the [board](/)."
		}
		b.WriteString("## " + q.Title + "\n\n")
		b.WriteString("- **Status:** " + q.Status + "\n")
		b.WriteString("- **Reward:** " + strconv.FormatInt(q.Reward, 10) + "ugnot\n")
		b.WriteString("- **Poster:** `" + q.Poster.String() + "`\n")
		if q.Claimer != "" {
			b.WriteString("- **Claimer:** `" + q.Claimer.String() + "`\n")
		}
		if q.Proof != "" {
			b.WriteString("- **Proof:** " + q.Proof + "\n")
		}
		b.WriteString("\n" + q.Description + "\n")
		return b.String()
	}

	if QuestCount() == 0 {
		b.WriteString("_No quests yet — be the first to post one at the bar._\n")
		return b.String()
	}
	b.WriteString("## Quests\n\n")
	for id := nextQuestID - 1; id >= 1; id-- {
		q := quests[id]
		if q == nil {
			continue
		}
		b.WriteString("- " + questLine(q) + "\n")
	}
	return b.String()
}
