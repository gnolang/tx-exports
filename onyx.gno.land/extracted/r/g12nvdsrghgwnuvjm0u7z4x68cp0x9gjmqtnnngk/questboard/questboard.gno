// Package questboard is The Gnome Tavern Quest Board: an on-chain
// quest/bounty board with escrow, for the Gnome Tavern Hackathon.
//
// Flow:
//  1. A poster creates a quest and locks the reward (ugnot) in escrow:
//     CreateQuest (send coins with the call).
//  2. An adventurer claims an open quest: ClaimQuest (one quest, one taker).
//  3. The adventurer submits proof: SubmitProof. The poster confirms:
//     ConfirmComplete -> escrow pays the adventurer.
//  4. If the poster stays silent past the deadline, the adventurer can
//     claim the reward: ClaimTimeout. If the quest expires unclaimed or
//     unsubmitted, the poster reclaims: ReclaimExpired.
//  5. Disputes go to the Tavern Keeper (arbiter named at creation):
//     OpenDispute, then ResolveDispute.
//
// Deadlines use Gno block time (time.Now()): deterministic, no wall clock.
// All state is rendered as Markdown by Render() for gnoweb; no separate
// frontend is needed.
//
// Security notes (see gno docs/resources/effective-gno.md):
//   - CreateQuest pairs cur.Previous().IsUserCall() with
//     unsafe.OriginSend(): only a direct EOA call guarantees the sent
//     coins actually landed at this realm. Keep the pair together.
//   - Payouts mint a fresh BankerTypeRealmSend banker per call and never
//     store it; a stored banker would be an irrevocable spending grant.
//   - Render() never embeds raw user text: titles, descriptions and
//     proofs go through tavern.EscapeInline first.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk/tavern/v0"
)

// pkgPath is this realm's on-chain path (fixed at deploy).
const pkgPath = "gno.land/r/g12nvdsrghgwnuvjm0u7z4x68cp0x9gjmqtnnngk/questboard"

var (
	quests map[int]*tavern.Quest
	nextID int
)

func init() {
	quests = make(map[int]*tavern.Quest)
	nextID = 0
}

// ---------------------------------------------------------------------------
// Helpers (internal)
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func mustGet(id int) *tavern.Quest {
	q, ok := quests[id]
	if !ok {
		panic("unknown quest id")
	}
	return q
}

// caller returns the address that invoked this realm function.
func caller(cur realm) address {
	return cur.Previous().Address()
}

// realmAddr returns this realm's own on-chain address.
func realmAddr() address {
	return chain.PackageAddress(pkgPath)
}

// pay sends amount ugnot from the realm's escrow to `to`.
// A fresh RealmSend banker is minted per payout and never stored.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: tavern.Denom, Amount: amount}})
}

// ---------------------------------------------------------------------------
// Poster actions
// ---------------------------------------------------------------------------

// CreateQuest posts a quest and locks the reward in escrow.
// Send the reward as ugnot with the call (gnokey maketx call -send).
// Returns the new quest id.
//
// Payment check (keep paired): IsUserCall() guarantees the caller is a
// direct EOA, so unsafe.OriginSend() is exactly what landed here.
func CreateQuest(cur realm, title, desc string, arbiter address, deadlineHours int64) int {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	if msg := tavern.ValidateQuestInput(title, desc, deadlineHours); msg != "" {
		panic(msg)
	}
	poster := caller(cur)
	require(arbiter != "", "arbiter must be set")
	require(arbiter != poster, "poster cannot be their own arbiter")
	sent := unsafe.OriginSend()
	reward := sent.AmountOf(tavern.Denom)
	require(reward >= tavern.MinReward, "reward must be at least 1 ugnot")

	id := nextID
	nextID++
	now := time.Now()
	quests[id] = &tavern.Quest{
		ID:          id,
		Title:       title,
		Description: desc,
		Poster:      poster,
		Adventurer:  "",
		Arbiter:     arbiter,
		Reward:      reward,
		Deadline:    now.Add(time.Duration(deadlineHours) * time.Hour),
		Proof:       "",
		Status:      tavern.StatusOpen,
		CreatedAt:   now,
	}
	return id
}

// CancelQuest cancels an open (unclaimed) quest and refunds the poster.
func CancelQuest(cur realm, id int) {
	q := mustGet(id)
	require(caller(cur) == q.Poster, "only the poster can cancel")
	require(q.Status == tavern.StatusOpen, "only an open quest can be cancelled")
	q.Status = tavern.StatusCancelled
	pay(cur, q.Poster, q.Reward)
}

// ReclaimExpired refunds the poster when a quest expired while still open
// or claimed-but-never-submitted.
func ReclaimExpired(cur realm, id int) {
	q := mustGet(id)
	require(caller(cur) == q.Poster, "only the poster can reclaim")
	require(q.Status == tavern.StatusOpen || q.Status == tavern.StatusClaimed,
		"quest is not in a reclaimable state")
	require(time.Now().After(q.Deadline), "quest has not expired yet")
	q.Status = tavern.StatusRefunded
	pay(cur, q.Poster, q.Reward)
}

// ConfirmComplete confirms submitted proof and releases the escrow to the
// adventurer.
func ConfirmComplete(cur realm, id int) {
	q := mustGet(id)
	require(caller(cur) == q.Poster, "only the poster can confirm")
	require(q.Status == tavern.StatusSubmitted, "no proof submitted to confirm")
	q.Status = tavern.StatusResolved
	pay(cur, q.Adventurer, q.Reward)
}

// RejectProof sends a submitted quest back to Claimed so the adventurer
// can submit better proof.
func RejectProof(cur realm, id int) {
	q := mustGet(id)
	require(caller(cur) == q.Poster, "only the poster can reject proof")
	require(q.Status == tavern.StatusSubmitted, "no proof submitted to reject")
	q.Status = tavern.StatusClaimed
	q.Proof = ""
}

// ---------------------------------------------------------------------------
// Adventurer actions
// ---------------------------------------------------------------------------

// ClaimQuest lets an adventurer take an open quest. One quest, one taker.
func ClaimQuest(cur realm, id int) {
	q := mustGet(id)
	adv := caller(cur)
	require(q.Status == tavern.StatusOpen, "quest is not open")
	require(adv != q.Poster, "poster cannot claim their own quest")
	require(adv != "", "invalid caller")
	q.Adventurer = adv
	q.Status = tavern.StatusClaimed
}

// SubmitProof submits completion proof (text or link) for a claimed quest.
func SubmitProof(cur realm, id int, proof string) {
	q := mustGet(id)
	require(caller(cur) == q.Adventurer, "only the claiming adventurer can submit proof")
	require(q.Status == tavern.StatusClaimed, "quest is not in claimed state")
	if msg := tavern.ValidateProof(proof); msg != "" {
		panic(msg)
	}
	q.Proof = proof
	q.Status = tavern.StatusSubmitted
}

// ClaimTimeout lets the adventurer claim the reward when the poster stays
// silent past the deadline after proof was submitted.
func ClaimTimeout(cur realm, id int) {
	q := mustGet(id)
	require(caller(cur) == q.Adventurer, "only the adventurer can claim timeout")
	require(q.Status == tavern.StatusSubmitted, "no proof submitted")
	require(time.Now().After(q.Deadline), "deadline has not passed yet")
	q.Status = tavern.StatusResolved
	pay(cur, q.Adventurer, q.Reward)
}

// ---------------------------------------------------------------------------
// Disputes (Tavern Keeper arbitration)
// ---------------------------------------------------------------------------

// OpenDispute opens a dispute on a claimed or submitted quest. Either the
// poster or the adventurer may open it; the arbiter decides.
func OpenDispute(cur realm, id int) {
	q := mustGet(id)
	c := caller(cur)
	require(c == q.Poster || c == q.Adventurer, "only poster or adventurer can dispute")
	require(q.Status == tavern.StatusClaimed || q.Status == tavern.StatusSubmitted,
		"quest is not in a disputable state")
	q.Status = tavern.StatusDisputed
}

// ResolveDispute settles a dispute. Only the arbiter named at creation
// may call it. payAdventurer=true pays the adventurer, false refunds the
// poster.
func ResolveDispute(cur realm, id int, payAdventurer bool) {
	q := mustGet(id)
	require(caller(cur) == q.Arbiter, "only the arbiter can resolve a dispute")
	require(q.Status == tavern.StatusDisputed, "quest is not disputed")
	if payAdventurer {
		q.Status = tavern.StatusResolved
		pay(cur, q.Adventurer, q.Reward)
	} else {
		q.Status = tavern.StatusRefunded
		pay(cur, q.Poster, q.Reward)
	}
}

// ---------------------------------------------------------------------------
// Reads
// ---------------------------------------------------------------------------

// GetQuest returns a copy of the quest (never a stored pointer).
func GetQuest(id int) tavern.Quest {
	return *mustGet(id)
}

// QuestCount returns the number of quests ever created.
func QuestCount() int {
	return nextID
}

// EscrowLocked returns the total ugnot currently locked across all
// non-terminal quests, computed from board state.
func EscrowLocked() int64 {
	var total int64
	for i := 0; i < nextID; i++ {
		q := quests[i]
		if q != nil && !q.Status.IsTerminal() {
			total += q.Reward
		}
	}
	return total
}

// EscrowBalance returns the realm's actual on-chain ugnot balance.
// Read-only: anyone (including Render) can construct this banker.
func EscrowBalance() int64 {
	b := banker.NewReadonlyBanker()
	return b.GetCoin(realmAddr(), tavern.Denom)
}

// RealmAddress returns this realm's on-chain address.
func RealmAddress() address {
	return realmAddr()
}

// ---------------------------------------------------------------------------
// Render (gnoweb UI)
// ---------------------------------------------------------------------------

// Render renders the board as Markdown for gnoweb.
// path "" lists all quests; path "/<id>" (or "<id>") shows one quest.
func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderBoard()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# The Gnome Tavern Quest Board\n\nQuest not found.\n"
	}
	q, ok := quests[id]
	if !ok {
		return "# The Gnome Tavern Quest Board\n\nQuest not found.\n"
	}
	return renderQuest(q)
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🍺 The Gnome Tavern Quest Board\n\n")
	b.WriteString("Post a quest, lock the reward in escrow, and let an adventurer earn it. ")
	b.WriteString("The Tavern Keeper settles disputes.\n\n")
	b.WriteString("**Escrow locked:** " + strconv.FormatInt(EscrowLocked(), 10) + " ugnot")
	b.WriteString(" | **Quests:** " + strconv.Itoa(nextID) + "\n\n")
	if nextID == 0 {
		b.WriteString("_No quests yet. The tavern is quiet... for now._\n")
		return b.String()
	}
	b.WriteString("| # | Quest | Reward | Status | Poster | Adventurer |\n")
	b.WriteString("|---|-------|--------|--------|--------|------------|\n")
	for i := 0; i < nextID; i++ {
		q := quests[i]
		if q == nil {
			continue
		}
		b.WriteString("| " + strconv.Itoa(q.ID))
		b.WriteString(" | [" + tavern.EscapeInline(q.Title) + "](/" + strconv.Itoa(q.ID) + ")")
		b.WriteString(" | " + strconv.FormatInt(q.Reward, 10) + " ugnot")
		b.WriteString(" | " + q.Status.String())
		b.WriteString(" | " + tavern.ShortAddr(q.Poster))
		b.WriteString(" | " + tavern.ShortAddr(q.Adventurer) + " |\n")
	}
	b.WriteString("\n_Open a quest for details. Create one with `CreateQuest` (send ugnot with the call)._ \n")
	return b.String()
}

func renderQuest(q *tavern.Quest) string {
	var b strings.Builder
	b.WriteString("# " + tavern.EscapeInline(q.Title) + "\n\n")
	b.WriteString("**Status:** " + q.Status.String())
	b.WriteString(" | **Reward:** " + strconv.FormatInt(q.Reward, 10) + " ugnot")
	b.WriteString(" | **Deadline:** " + q.Deadline.Format(time.RFC3339) + "\n\n")
	b.WriteString(tavern.EscapeInline(q.Description) + "\n\n")
	b.WriteString("**Poster:** " + string(q.Poster) + "\n\n")
	b.WriteString("**Adventurer:** " + tavern.ShortAddr(q.Adventurer) + "\n\n")
	b.WriteString("**Tavern Keeper (arbiter):** " + string(q.Arbiter) + "\n\n")
	if q.Proof != "" {
		b.WriteString("**Proof submitted:** " + tavern.EscapeInline(q.Proof) + "\n\n")
	}
	b.WriteString("[← Back to the board](/) \n")
	return b.String()
}
