// Tavern Quests Escrow — a GNOT-escrowed quest board for the Gnome Tavern.
//
// v2 of Tavern Quests. The poster locks real ugnot into the realm when
// posting a quest (attach coins with gnokey -send). Sponsors can top the
// bounty up while the quest is open. An adventurer claims the quest and
// submits proof of work (a URI / hash string). Then exactly one of these
// settlement paths runs, enforced by the state machine:
//
//   - ApproveQuest:  poster accepts, escrow pays the claimer.
//   - AutoRelease:   poster stays silent past the review window, anyone
//     can trigger payout to the claimer (silence = accept).
//   - RejectQuest:   poster sends the work back for another attempt.
//   - DisputeQuest + ResolveDispute: the arbiter named at posting time
//     splits the escrow by basis points, zero-dust.
//   - CancelQuest / ExpireQuest: escrow refunds poster and sponsors.
//
// Every transition is appended to an on-chain activity log rendered in
// gnoweb, reputation and lifetime earnings are tracked per adventurer,
// and all payouts follow checks-effects-interactions: state and
// accounting are final before any banker SendCoins, so no quest can
// ever pay out twice.
package tavernquestsescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	// Denom is the only coin this realm escrows.
	Denom = "ugnot"

	maxTitleLen       = 120
	maxDescriptionLen = 1000
	maxProofLen       = 500
	maxWindowHours    = 720 // 30 days
)

// QuestStatus is where a quest sits in its lifecycle.
type QuestStatus int

const (
	StatusOpen QuestStatus = iota
	StatusClaimed
	StatusSubmitted
	StatusDisputed
	StatusCompleted
	StatusCancelled
	StatusExpired
)

func (s QuestStatus) String() string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusClaimed:
		return "CLAIMED"
	case StatusSubmitted:
		return "SUBMITTED"
	case StatusDisputed:
		return "DISPUTED"
	case StatusCompleted:
		return "COMPLETED"
	case StatusCancelled:
		return "CANCELLED"
	case StatusExpired:
		return "EXPIRED"
	}
	return "UNKNOWN"
}

// Sponsor is one top-up contribution to a quest bounty.
type Sponsor struct {
	Addr   address
	Amount int64 // ugnot
}

// Quest is a single escrowed posting on the tavern board.
type Quest struct {
	ID              uint64
	Title           string
	Description     string
	Poster          address
	Arbiter         address
	Claimer         address
	Status          QuestStatus
	Escrow          int64 // ugnot currently locked for this quest
	PosterAmount    int64 // ugnot the poster locked at posting time
	Sponsors        []Sponsor
	Reputation      int64 // reputation points paid on completion
	Proof           string
	Rejections      int64
	PostedAt        int64 // unix seconds (block time)
	ClaimDeadline   int64 // unix seconds; claim + submit must beat this
	ReviewDeadline  int64 // unix seconds; silence past this auto-releases
	ReviewWindowSec int64
}

// Event is one entry in the public activity log.
type Event struct {
	At      int64 // unix seconds (block time)
	QuestID uint64
	Kind    string
	Actor   address
	Amount  int64 // ugnot moved, 0 if none
	Note    string
}

var (
	quests     []*Quest
	events     []Event
	reputation        = map[address]int64{}
	earned            = map[address]int64{} // lifetime ugnot earned as claimer
	completed         = map[address]int64{} // quests completed as claimer
	nextID     uint64 = 1

	totalLocked   int64 // ugnot escrowed right now, all quests
	totalPaidOut  int64 // ugnot paid to claimers, lifetime
	totalRefunded int64 // ugnot refunded to posters/sponsors, lifetime
)

// nowUnix reads block time. A variable so tests can move time forward.
var nowUnix = func() int64 { return time.Now().Unix() }

// ---------------------------------------------------------------------------
// Guards
// ---------------------------------------------------------------------------

// mustUserCall requires a direct wallet call. Payable entry points read
// unsafe.OriginSend(), which only guarantees the coins landed at this
// realm when the caller is an EOA via MsgCall — a realm in the middle
// could report an envelope it already consumed.
func mustUserCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("tavernquestsescrow: direct wallet call required (gnokey maketx call)")
	}
	return cur.Previous().Address()
}

// mustAttachedUGNOT returns the ugnot attached to this call, requiring
// exactly one coin of the right denom and a positive amount.
func mustAttachedUGNOT() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("tavernquestsescrow: attach exactly one ugnot coin with -send <amount>ugnot")
	}
	if sent[0].Amount <= 0 {
		panic("tavernquestsescrow: escrow amount must be positive")
	}
	return sent[0].Amount
}

// mustNoAttached rejects coins on non-payable calls so funds cannot be
// stranded in the realm outside the escrow accounting.
func mustNoAttached() {
	if len(unsafe.OriginSend()) != 0 {
		panic("tavernquestsescrow: this call takes no attached coins")
	}
}

func logEvent(questID uint64, kind string, actor address, amount int64, note string) {
	events = append(events, Event{
		At:      nowUnix(),
		QuestID: questID,
		Kind:    kind,
		Actor:   actor,
		Amount:  amount,
		Note:    note,
	})
}

func findQuest(id uint64) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	panic("tavernquestsescrow: quest not found: " + strconv.FormatUint(id, 10))
}

// pay sends ugnot out of the realm. Callers must finalise all state and
// accounting BEFORE calling pay (checks-effects-interactions).
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// refundAll returns a quest's whole escrow to poster and sponsors.
// State is finalised before any coin moves.
func refundAll(cur realm, q *Quest, actor address, kind string) {
	posterAmt := q.PosterAmount
	sponsors := q.Sponsors
	total := q.Escrow
	q.Escrow = 0
	q.PosterAmount = 0
	q.Sponsors = nil
	totalLocked -= total
	totalRefunded += total
	logEvent(q.ID, kind, actor, total, "escrow refunded to poster and sponsors")
	pay(cur, q.Poster, posterAmt)
	for _, s := range sponsors {
		pay(cur, s.Addr, s.Amount)
	}
}

// settleToClaimer pays the whole escrow to the claimer and credits
// reputation. State is finalised before the coin moves, so a second
// settlement attempt always hits a terminal status and panics.
func settleToClaimer(cur realm, q *Quest, actor address, kind string) {
	amount := q.Escrow
	claimer := q.Claimer
	q.Status = StatusCompleted
	q.Escrow = 0
	q.PosterAmount = 0
	q.Sponsors = nil
	totalLocked -= amount
	totalPaidOut += amount
	reputation[claimer] += q.Reputation
	earned[claimer] += amount
	completed[claimer]++
	logEvent(q.ID, kind, actor, amount, "escrow paid to claimer")
	pay(cur, claimer, amount)
}

// ---------------------------------------------------------------------------
// Public entry points (callable on-chain)
// ---------------------------------------------------------------------------

// PostQuest pins a new quest to the board and locks the attached ugnot
// in escrow. Attach the bounty with: gnokey maketx call ... -send 1000000ugnot
// arbiter settles disputes and must differ from the poster.
// claimWindowHours bounds claiming + submitting; reviewWindowHours
// bounds the poster's silence after proof is submitted.
func PostQuest(cur realm, title string, description string, reputationPoints int64, arbiter string, claimWindowHours int64, reviewWindowHours int64) uint64 {
	poster := mustUserCall(cur)
	amount := mustAttachedUGNOT()

	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen {
		panic("tavernquestsescrow: title must be 1-120 characters")
	}
	if len(description) > maxDescriptionLen {
		panic("tavernquestsescrow: description too long (max 1000 characters)")
	}
	if reputationPoints < 0 {
		panic("tavernquestsescrow: reputation must not be negative")
	}
	arb := address(strings.TrimSpace(arbiter))
	if arb == address("") {
		panic("tavernquestsescrow: arbiter address required")
	}
	if arb == poster {
		panic("tavernquestsescrow: arbiter must differ from poster")
	}
	if claimWindowHours < 1 || claimWindowHours > maxWindowHours {
		panic("tavernquestsescrow: claim window must be 1-720 hours")
	}
	if reviewWindowHours < 1 || reviewWindowHours > maxWindowHours {
		panic("tavernquestsescrow: review window must be 1-720 hours")
	}

	now := nowUnix()
	q := &Quest{
		ID:              nextID,
		Title:           title,
		Description:     description,
		Poster:          poster,
		Arbiter:         arb,
		Status:          StatusOpen,
		Escrow:          amount,
		PosterAmount:    amount,
		Reputation:      reputationPoints,
		PostedAt:        now,
		ClaimDeadline:   now + claimWindowHours*3600,
		ReviewWindowSec: reviewWindowHours * 3600,
	}
	nextID++
	quests = append(quests, q)
	totalLocked += amount
	logEvent(q.ID, "POSTED", poster, amount, title)
	return q.ID
}

// SponsorQuest tops up an open quest's bounty with attached ugnot.
// Sponsors are refunded in full if the quest is cancelled or expires.
func SponsorQuest(cur realm, id uint64) {
	sponsor := mustUserCall(cur)
	amount := mustAttachedUGNOT()
	q := findQuest(id)
	if q.Status != StatusOpen {
		panic("tavernquestsescrow: only an open quest can be sponsored")
	}
	q.Sponsors = append(q.Sponsors, Sponsor{Addr: sponsor, Amount: amount})
	q.Escrow += amount
	totalLocked += amount
	logEvent(q.ID, "SPONSORED", sponsor, amount, "bounty topped up")
}

// ClaimQuest lets an adventurer take an open quest before its deadline.
func ClaimQuest(cur realm, id uint64) {
	claimer := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusOpen {
		panic("tavernquestsescrow: quest is not open")
	}
	if claimer == q.Poster {
		panic("tavernquestsescrow: you cannot claim your own quest")
	}
	if claimer == q.Arbiter {
		panic("tavernquestsescrow: the arbiter cannot claim this quest")
	}
	if nowUnix() > q.ClaimDeadline {
		panic("tavernquestsescrow: claim deadline has passed")
	}
	q.Claimer = claimer
	q.Status = StatusClaimed
	logEvent(q.ID, "CLAIMED", claimer, 0, "")
}

// SubmitProof records the claimer's proof of work (URI or hash) and
// starts the poster's review window.
func SubmitProof(cur realm, id uint64, proof string) {
	claimer := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusClaimed {
		panic("tavernquestsescrow: quest is not in claimed state")
	}
	if claimer != q.Claimer {
		panic("tavernquestsescrow: only the claimer can submit proof")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" || len(proof) > maxProofLen {
		panic("tavernquestsescrow: proof must be 1-500 characters")
	}
	if nowUnix() > q.ClaimDeadline {
		panic("tavernquestsescrow: claim deadline has passed")
	}
	q.Proof = proof
	q.Status = StatusSubmitted
	q.ReviewDeadline = nowUnix() + q.ReviewWindowSec
	logEvent(q.ID, "SUBMITTED", claimer, 0, proof)
}

// ApproveQuest is the poster accepting the proof: escrow pays out.
func ApproveQuest(cur realm, id uint64) {
	poster := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if poster != q.Poster {
		panic("tavernquestsescrow: only the poster can approve")
	}
	if q.Status != StatusSubmitted {
		panic("tavernquestsescrow: quest has no submitted proof to approve")
	}
	settleToClaimer(cur, q, poster, "APPROVED")
}

// AutoRelease pays the claimer when the poster stayed silent for the
// whole review window. Anyone may trigger it; the money can only go
// to the claimer.
func AutoRelease(cur realm, id uint64) {
	actor := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusSubmitted {
		panic("tavernquestsescrow: quest has no submitted proof")
	}
	if nowUnix() <= q.ReviewDeadline {
		panic("tavernquestsescrow: review window has not elapsed yet")
	}
	settleToClaimer(cur, q, actor, "AUTO_RELEASED")
}

// RejectQuest sends submitted work back to the claimer for another
// attempt, as long as the claim deadline has not passed.
func RejectQuest(cur realm, id uint64, reason string) {
	poster := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if poster != q.Poster {
		panic("tavernquestsescrow: only the poster can reject")
	}
	if q.Status != StatusSubmitted {
		panic("tavernquestsescrow: quest has no submitted proof to reject")
	}
	q.Status = StatusClaimed
	q.Proof = ""
	q.ReviewDeadline = 0
	q.Rejections++
	logEvent(q.ID, "REJECTED", poster, 0, reason)
}

// DisputeQuest freezes a submitted quest for the arbiter. Either the
// poster or the claimer may raise it during the review window.
func DisputeQuest(cur realm, id uint64, reason string) {
	actor := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusSubmitted {
		panic("tavernquestsescrow: only a submitted quest can be disputed")
	}
	if actor != q.Poster && actor != q.Claimer {
		panic("tavernquestsescrow: only poster or claimer can dispute")
	}
	q.Status = StatusDisputed
	logEvent(q.ID, "DISPUTED", actor, 0, reason)
}

// ResolveDispute lets the arbiter split the escrow: claimerBps basis
// points (0-10000) to the claimer, the remainder to the poster. The
// split is zero-dust: poster share = total - claimer share.
func ResolveDispute(cur realm, id uint64, claimerBps int64) {
	arbiter := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if arbiter != q.Arbiter {
		panic("tavernquestsescrow: only the arbiter can resolve this dispute")
	}
	if q.Status != StatusDisputed {
		panic("tavernquestsescrow: quest is not disputed")
	}
	if claimerBps < 0 || claimerBps > 10000 {
		panic("tavernquestsescrow: claimerBps must be 0-10000")
	}
	total := q.Escrow
	claimerAmt := total * claimerBps / 10000
	posterAmt := total - claimerAmt
	claimer := q.Claimer
	poster := q.Poster

	q.Status = StatusCompleted
	q.Escrow = 0
	q.PosterAmount = 0
	q.Sponsors = nil
	totalLocked -= total
	totalPaidOut += claimerAmt
	totalRefunded += posterAmt
	if claimerBps >= 5000 {
		reputation[claimer] += q.Reputation
		completed[claimer]++
	} else {
		reputation[claimer] += q.Reputation * claimerBps / 10000
	}
	earned[claimer] += claimerAmt
	logEvent(q.ID, "DISPUTE_RESOLVED", arbiter, total,
		"claimer "+strconv.FormatInt(claimerAmt, 10)+"ugnot, poster "+strconv.FormatInt(posterAmt, 10)+"ugnot")
	pay(cur, claimer, claimerAmt)
	pay(cur, poster, posterAmt)
}

// AbandonQuest hands a claimed (not yet submitted) quest back to the board.
func AbandonQuest(cur realm, id uint64) {
	claimer := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusClaimed {
		panic("tavernquestsescrow: quest is not in claimed state")
	}
	if claimer != q.Claimer {
		panic("tavernquestsescrow: only the claimer can abandon this quest")
	}
	q.Claimer = address("")
	q.Status = StatusOpen
	logEvent(q.ID, "ABANDONED", claimer, 0, "quest returned to the board")
}

// CancelQuest lets the poster withdraw an open quest; escrow refunds
// to poster and sponsors in full.
func CancelQuest(cur realm, id uint64) {
	poster := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if poster != q.Poster {
		panic("tavernquestsescrow: only the poster can cancel this quest")
	}
	if q.Status != StatusOpen {
		panic("tavernquestsescrow: only an open quest can be cancelled")
	}
	q.Status = StatusCancelled
	refundAll(cur, q, poster, "CANCELLED")
}

// ExpireQuest refunds an open or claimed quest whose claim deadline
// has passed without submitted proof. Anyone may trigger it.
func ExpireQuest(cur realm, id uint64) {
	actor := mustUserCall(cur)
	mustNoAttached()
	q := findQuest(id)
	if q.Status != StatusOpen && q.Status != StatusClaimed {
		panic("tavernquestsescrow: only an open or claimed quest can expire")
	}
	if nowUnix() <= q.ClaimDeadline {
		panic("tavernquestsescrow: claim deadline has not passed yet")
	}
	q.Status = StatusExpired
	refundAll(cur, q, actor, "EXPIRED")
}

// ---------------------------------------------------------------------------
// Read-only getters
// ---------------------------------------------------------------------------

func GetQuestCount() uint64 { return uint64(len(quests)) }

func GetOpenQuestCount() uint64 {
	var n uint64
	for _, q := range quests {
		if q.Status == StatusOpen {
			n++
		}
	}
	return n
}

func GetEscrowLocked(id uint64) int64 { return findQuest(id).Escrow }

func GetTotalLocked() int64 { return totalLocked }

func GetTotalPaidOut() int64 { return totalPaidOut }

func GetTotalRefunded() int64 { return totalRefunded }

func GetReputation(addr address) int64 { return reputation[addr] }

func GetEarned(addr address) int64 { return earned[addr] }

func GetCompletedCount(addr address) int64 { return completed[addr] }

// ---------------------------------------------------------------------------
// Rendering for gnoweb
// ---------------------------------------------------------------------------

// Render draws the tavern board. Paths:
//
//	""            -> board + escrow stats + leaderboard
//	"quest/<id>"  -> one quest in detail, with its activity
//	"adventurers" -> reputation / earnings leaderboard
//	"activity"    -> the full public activity log
//	"stats"       -> escrow accounting totals
//	"guide"       -> how to call every entry point with gnokey
func Render(path string) string {
	switch {
	case path == "adventurers":
		return renderLeaderboard()
	case path == "activity":
		return renderActivity(0)
	case path == "stats":
		return renderStats()
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "quest/"):
		idStr := strings.TrimPrefix(path, "quest/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# Tavern Quests Escrow\n\nUnknown quest: " + path + "\n"
		}
		for _, q := range quests {
			if q.ID == id {
				return renderQuest(q)
			}
		}
		return "# Tavern Quests Escrow\n\nQuest not found: " + idStr + "\n"
	}
	return renderBoard()
}

func ugnot(n int64) string {
	return strconv.FormatInt(n, 10) + " ugnot"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Tavern Quests Escrow\n\n")
	b.WriteString("A quest board where the bounty is real: posters lock GNOT in escrow, " +
		"adventurers submit proof, and the realm settles — by approval, by silence " +
		"(auto-release), or by arbiter split. No quest can pay out twice.\n\n")
	b.WriteString("Quests posted: " + strconv.FormatUint(uint64(len(quests)), 10) +
		" · Open now: " + strconv.FormatUint(GetOpenQuestCount(), 10) +
		" · Escrow locked: " + ugnot(totalLocked) + "\n\n")
	b.WriteString("## Quest board\n\n")
	if len(quests) == 0 {
		b.WriteString("The board is empty — be the first to post a quest.\n")
	}
	for _, q := range quests {
		b.WriteString("- **#" + strconv.FormatUint(q.ID, 10) + " " + q.Title + "** — " +
			ugnot(q.Escrow) + " escrow · " + strconv.FormatInt(q.Reputation, 10) +
			" reputation · " + q.Status.String() + " · posted by " + q.Poster.String() + "\n")
	}
	b.WriteString("\n")
	b.WriteString(renderLeaderboard())
	b.WriteString("\nSee `guide` for gnokey commands, `activity` for the public log, `stats` for escrow accounting.\n")
	return b.String()
}

func renderQuest(q *Quest) string {
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatUint(q.ID, 10) + ": " + q.Title + "\n\n")
	b.WriteString(q.Description + "\n\n")
	b.WriteString("- Status: " + q.Status.String() + "\n")
	b.WriteString("- Escrow locked: " + ugnot(q.Escrow) + " (poster " + ugnot(q.PosterAmount) + ")\n")
	for _, s := range q.Sponsors {
		b.WriteString("- Sponsor " + s.Addr.String() + ": " + ugnot(s.Amount) + "\n")
	}
	b.WriteString("- Reputation reward: " + strconv.FormatInt(q.Reputation, 10) + "\n")
	b.WriteString("- Poster: " + q.Poster.String() + "\n")
	b.WriteString("- Arbiter: " + q.Arbiter.String() + "\n")
	if q.Claimer != address("") {
		b.WriteString("- Claimer: " + q.Claimer.String() + "\n")
	}
	if q.Proof != "" {
		b.WriteString("- Proof: " + q.Proof + "\n")
	}
	b.WriteString("- Claim deadline (unix): " + strconv.FormatInt(q.ClaimDeadline, 10) + "\n")
	if q.ReviewDeadline != 0 {
		b.WriteString("- Review deadline (unix): " + strconv.FormatInt(q.ReviewDeadline, 10) + "\n")
	}
	b.WriteString("- Rejections: " + strconv.FormatInt(q.Rejections, 10) + "\n\n")
	b.WriteString(renderActivity(q.ID))
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("## Adventurers by reputation\n\n")
	if len(reputation) == 0 {
		b.WriteString("No reputation earned yet. Complete a quest to appear here.\n")
		return b.String()
	}
	addrs := make([]address, 0, len(reputation))
	for a := range reputation {
		addrs = append(addrs, a)
	}
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0 && reputation[addrs[j]] > reputation[addrs[j-1]]; j-- {
			addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
		}
	}
	for i, a := range addrs {
		b.WriteString(strconv.Itoa(i+1) + ". " + a.String() + " — " +
			strconv.FormatInt(reputation[a], 10) + " reputation · " +
			ugnot(earned[a]) + " earned · " +
			strconv.FormatInt(completed[a], 10) + " completed\n")
	}
	return b.String()
}

func renderActivity(questID uint64) string {
	var b strings.Builder
	if questID == 0 {
		b.WriteString("## Activity log\n\n")
	} else {
		b.WriteString("## Activity\n\n")
	}
	shown := 0
	for _, e := range events {
		if questID != 0 && e.QuestID != questID {
			continue
		}
		b.WriteString("- [" + strconv.FormatInt(e.At, 10) + "] quest #" +
			strconv.FormatUint(e.QuestID, 10) + " " + e.Kind + " by " + e.Actor.String())
		if e.Amount != 0 {
			b.WriteString(" · " + ugnot(e.Amount))
		}
		if e.Note != "" {
			b.WriteString(" · " + e.Note)
		}
		b.WriteString("\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("No activity yet.\n")
	}
	return b.String()
}

func renderStats() string {
	var b strings.Builder
	b.WriteString("# Escrow accounting\n\n")
	b.WriteString("- Locked now: " + ugnot(totalLocked) + "\n")
	b.WriteString("- Paid to claimers (lifetime): " + ugnot(totalPaidOut) + "\n")
	b.WriteString("- Refunded to posters/sponsors (lifetime): " + ugnot(totalRefunded) + "\n")
	b.WriteString("- Quests posted: " + strconv.FormatUint(uint64(len(quests)), 10) + "\n")
	b.WriteString("- Open now: " + strconv.FormatUint(GetOpenQuestCount(), 10) + "\n")
	return b.String()
}

func renderGuide() string {
	return "# How to use Tavern Quests Escrow\n\n" +
		"All calls are direct wallet calls (`gnokey maketx call`). " +
		"Payable calls attach the bounty with `-send`.\n\n" +
		"## Post a quest (locks escrow)\n\n" +
		"`PostQuest(title, description, reputationPoints, arbiterAddress, claimWindowHours, reviewWindowHours)` with `-send <amount>ugnot`\n\n" +
		"## Sponsor an open quest\n\n" +
		"`SponsorQuest(id)` with `-send <amount>ugnot` — refunded in full on cancel/expire.\n\n" +
		"## Work a quest\n\n" +
		"`ClaimQuest(id)` then `SubmitProof(id, proofURIorHash)` before the claim deadline.\n\n" +
		"## Settlement\n\n" +
		"- Poster: `ApproveQuest(id)` pays the claimer; `RejectQuest(id, reason)` sends work back.\n" +
		"- Silence: after the review window anyone can call `AutoRelease(id)` to pay the claimer.\n" +
		"- Dispute: poster or claimer calls `DisputeQuest(id, reason)`; the arbiter calls `ResolveDispute(id, claimerBps)` (0-10000).\n" +
		"- Refunds: poster `CancelQuest(id)` while open; anyone `ExpireQuest(id)` after the claim deadline.\n"
}
