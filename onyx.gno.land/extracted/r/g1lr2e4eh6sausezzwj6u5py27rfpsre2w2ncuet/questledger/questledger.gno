// Package questledger implements Quest Ledger: an on-chain quest board.
//
// Anyone can pin a quest to the board with a reward attached to the call.
// The reward is held in escrow by this realm (it lands at the realm address
// via the transaction's -send envelope) until one of three things happens:
//
//   - the poster approves the hunter's submitted proof  -> hunter is paid
//   - the poster cancels a still-open quest             -> poster is refunded
//   - the deadline passes with no submitted proof       -> poster reclaims
//
// A hunter claims an open quest (first come, first served), submits a proof
// link, and waits for approval. The poster may reject a proof, which sends
// the quest back to "claimed" so the hunter can try again; the hunter may
// abandon a claimed quest, which reopens it for someone else. Once a quest
// is claimed the poster can no longer cancel it, so a hunter's work cannot
// be rugged mid-flight, and once proof is submitted the poster cannot use
// the deadline to reclaim the escrow either.
//
// The realm keeps lifetime leaderboards for hunters (quests completed,
// ugnot earned) and posters (quests posted/completed, ugnot paid out), and
// renders the whole board as Markdown through Render, so it is fully usable
// from gnoweb without any off-chain frontend.
//
// Rewards are native coins (ugnot) only. Payable entry points require a
// direct user call (maketx call) before reading the attached coins, because
// the attached-coin envelope only guarantees receipt at this realm for a
// direct EOA call; an intermediary realm could otherwise consume the
// envelope and still call us. Non-payable entry points reject attached
// coins so funds are never stranded here by accident.
package questledger

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom is the native coin denomination rewards are escrowed in.
const Denom = "ugnot"

// Quest statuses. Stored as strings so Render output and queries stay
// human-readable without a lookup table.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusCompleted = "completed"
	StatusCancelled = "cancelled"
	StatusExpired   = "expired"
)

// Input limits keep board spam and storage costs bounded.
const (
	maxTitleLen       = 120
	maxDescriptionLen = 2000
	maxCategoryLen    = 32
	maxProofLen       = 500
	maxDeadlineHours  = 24 * 365 // one year
)

// Quest is a single bounty pinned to the board.
type Quest struct {
	ID          int64
	Poster      address
	Hunter      address // zero address until claimed
	Title       string
	Description string
	Category    string
	Reward      int64 // ugnot held in escrow while the quest is live
	Status      string
	Proof       string // link/text submitted by the hunter
	Rejections  int64
	CreatedAt   time.Time
	Deadline    time.Time
}

// HunterStat is a hunter's lifetime record for the leaderboard.
type HunterStat struct {
	Addr      address
	Completed int64
	Earned    int64 // ugnot
}

// PosterStat is a poster's lifetime record for the leaderboard.
type PosterStat struct {
	Addr      address
	Posted    int64
	Completed int64
	PaidOut   int64 // ugnot
}

var (
	quests      []*Quest
	hunterStats []*HunterStat
	posterStats []*PosterStat
	nextID      int64 = 1
	selfAddr    address
)

func init(cur realm) {
	selfAddr = cur.Address()
}

// ---------------------------------------------------------------------------
// Entry points (crossing functions)
// ---------------------------------------------------------------------------

// PostQuest pins a new quest to the board. Attach the reward with
// `-send <amount>ugnot`; exactly that amount is escrowed. deadlineHours is
// how long hunters have before the poster may reclaim an unfinished quest.
// Returns the new quest ID.
func PostQuest(cur realm, title, description, category string, deadlineHours int64) int64 {
	poster, reward := mustReceiveReward(cur)
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	category = strings.TrimSpace(category)
	if title == "" || len(title) > maxTitleLen {
		panic("questledger: title must be 1-120 characters")
	}
	if len(description) > maxDescriptionLen {
		panic("questledger: description too long (max 2000 characters)")
	}
	if len(category) > maxCategoryLen {
		panic("questledger: category too long (max 32 characters)")
	}
	if category == "" {
		category = "general"
	}
	if deadlineHours <= 0 || deadlineHours > maxDeadlineHours {
		panic("questledger: deadlineHours must be between 1 and 8760")
	}

	now := time.Now()
	q := &Quest{
		ID:          nextID,
		Poster:      poster,
		Title:       title,
		Description: description,
		Category:    category,
		Reward:      reward,
		Status:      StatusOpen,
		CreatedAt:   now,
		Deadline:    now.Add(time.Duration(deadlineHours) * time.Hour),
	}
	nextID++
	quests = append(quests, q)
	posterStat(poster).Posted++
	return q.ID
}

// ClaimQuest claims an open quest for the caller. The poster cannot claim
// their own quest, and a claimed quest cannot be claimed again.
func ClaimQuest(cur realm, id int64) {
	hunter := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if q.Status != StatusOpen {
		panic("questledger: quest is not open")
	}
	if hunter == q.Poster {
		panic("questledger: poster cannot claim their own quest")
	}
	if time.Now().After(q.Deadline) {
		panic("questledger: quest deadline has passed")
	}
	q.Hunter = hunter
	q.Status = StatusClaimed
}

// SubmitProof submits (or resubmits after a rejection) the hunter's proof
// of work: a link or short text the poster can verify.
func SubmitProof(cur realm, id int64, proof string) {
	hunter := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("questledger: quest is not claimed")
	}
	if hunter != q.Hunter {
		panic("questledger: only the claiming hunter can submit proof")
	}
	proof = strings.TrimSpace(proof)
	if proof == "" || len(proof) > maxProofLen {
		panic("questledger: proof must be 1-500 characters")
	}
	q.Proof = proof
	q.Status = StatusSubmitted
}

// ApproveQuest marks a quest complete and pays the escrowed reward to the
// hunter. Only the poster can approve, and only once a hunter has claimed
// the quest (proof submission is the normal path; approving a claimed
// quest directly is allowed for work verified off-board).
func ApproveQuest(cur realm, id int64) {
	poster := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if poster != q.Poster {
		panic("questledger: only the poster can approve")
	}
	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("questledger: quest has no hunter to pay")
	}
	// Effects before interaction: settle state, then move coins.
	q.Status = StatusCompleted
	hs := hunterStat(q.Hunter)
	hs.Completed++
	hs.Earned += q.Reward
	ps := posterStat(q.Poster)
	ps.Completed++
	ps.PaidOut += q.Reward
	pay(cur, q.Hunter, q.Reward)
}

// RejectProof sends a submitted quest back to "claimed" so the hunter can
// improve and resubmit. The escrow stays locked.
func RejectProof(cur realm, id int64) {
	poster := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if poster != q.Poster {
		panic("questledger: only the poster can reject proof")
	}
	if q.Status != StatusSubmitted {
		panic("questledger: no proof awaiting review")
	}
	q.Status = StatusClaimed
	q.Proof = ""
	q.Rejections++
}

// CancelQuest cancels a still-open quest and refunds the escrow to the
// poster. Once a hunter has claimed the quest it can no longer be
// cancelled; use the deadline reclaim instead.
func CancelQuest(cur realm, id int64) {
	poster := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if poster != q.Poster {
		panic("questledger: only the poster can cancel")
	}
	if q.Status != StatusOpen {
		panic("questledger: only an open quest can be cancelled")
	}
	q.Status = StatusCancelled
	pay(cur, q.Poster, q.Reward)
}

// AbandonQuest lets the hunter give up a claimed quest, reopening it for
// someone else. The escrow stays locked for the next hunter.
func AbandonQuest(cur realm, id int64) {
	hunter := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("questledger: quest is not claimed")
	}
	if hunter != q.Hunter {
		panic("questledger: only the claiming hunter can abandon")
	}
	q.Hunter = address("")
	q.Proof = ""
	q.Status = StatusOpen
}

// ReclaimExpired refunds the poster after the deadline if the quest is
// still open or merely claimed. A quest with submitted proof cannot be
// reclaimed this way, so a poster cannot dodge payment by running out
// the clock on work that was delivered.
func ReclaimExpired(cur realm, id int64) {
	poster := mustCallerNoCoins(cur)
	q := mustQuest(id)
	if poster != q.Poster {
		panic("questledger: only the poster can reclaim")
	}
	if q.Status != StatusOpen && q.Status != StatusClaimed {
		panic("questledger: quest cannot be reclaimed in its current state")
	}
	if !time.Now().After(q.Deadline) {
		panic("questledger: deadline has not passed yet")
	}
	q.Status = StatusExpired
	pay(cur, q.Poster, q.Reward)
}

// ---------------------------------------------------------------------------
// Queries (read-only)
// ---------------------------------------------------------------------------

// QuestCount returns how many quests have ever been posted.
func QuestCount() int64 {
	return int64(len(quests))
}

// OpenQuestCount returns how many quests are currently claimable.
func OpenQuestCount() int64 {
	var n int64
	for _, q := range quests {
		if q.Status == StatusOpen {
			n++
		}
	}
	return n
}

// EscrowBalance returns the ugnot currently held by the realm. For a
// healthy board this equals the sum of rewards of all live quests.
func EscrowBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(selfAddr, Denom)
}

// LiveEscrow returns the sum of rewards of quests that are not yet settled
// (open, claimed or submitted). EscrowBalance should never drop below it.
func LiveEscrow() int64 {
	var total int64
	for _, q := range quests {
		if q.Status == StatusOpen || q.Status == StatusClaimed || q.Status == StatusSubmitted {
			total += q.Reward
		}
	}
	return total
}

// GetQuest returns a one-line summary of a quest, or panics if unknown.
func GetQuest(id int64) string {
	q := mustQuest(id)
	return "#" + strconv.FormatInt(q.ID, 10) + " [" + q.Status + "] " + q.Title +
		" — " + strconv.FormatInt(q.Reward, 10) + Denom +
		" poster=" + string(q.Poster) + " hunter=" + string(q.Hunter)
}

// ---------------------------------------------------------------------------
// Render (Markdown board for gnoweb)
// ---------------------------------------------------------------------------

// Render serves the board as Markdown:
//
//	""            open quests + how it works
//	"all"         every quest, newest last
//	"quest/<id>"  one quest in detail
//	"leaderboard" hunter and poster leaderboards
func Render(path string) string {
	switch {
	case path == "" || path == "open":
		return renderBoard(true)
	case path == "all":
		return renderBoard(false)
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "quest/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "quest/"), 10, 64)
		if err != nil {
			return "# Quest Ledger\n\nUnknown quest id.\n\n[Back to the board](.)\n"
		}
		for _, q := range quests {
			if q.ID == id {
				return renderQuest(q)
			}
		}
		return "# Quest Ledger\n\nQuest #" + strconv.FormatInt(id, 10) + " does not exist.\n\n[Back to the board](.)\n"
	default:
		return "# Quest Ledger\n\nUnknown page. Try the [board](.), [all quests](all) or the [leaderboard](leaderboard).\n"
	}
}

func renderBoard(openOnly bool) string {
	var b strings.Builder
	b.WriteString("# Quest Ledger\n\n")
	b.WriteString("Quests pinned by posters, rewards held in escrow on-chain. ")
	b.WriteString("Claim a quest, submit proof, get paid when the poster approves.\n\n")
	b.WriteString("**Open quests:** " + strconv.FormatInt(OpenQuestCount(), 10) +
		" · **Total posted:** " + strconv.FormatInt(QuestCount(), 10) +
		" · **In escrow:** " + strconv.FormatInt(LiveEscrow(), 10) + Denom + "\n\n")
	b.WriteString("[Leaderboard](leaderboard) · [All quests](all)\n\n")

	shown := 0
	for _, q := range quests {
		if openOnly && q.Status != StatusOpen {
			continue
		}
		shown++
		b.WriteString("## #" + strconv.FormatInt(q.ID, 10) + " " + md(q.Title) + "\n\n")
		b.WriteString("- **Reward:** " + strconv.FormatInt(q.Reward, 10) + Denom + "\n")
		b.WriteString("- **Category:** " + md(q.Category) + " · **Status:** " + q.Status + "\n")
		b.WriteString("- **Poster:** `" + string(q.Poster) + "`\n")
		if q.Hunter != address("") {
			b.WriteString("- **Hunter:** `" + string(q.Hunter) + "`\n")
		}
		b.WriteString("- **Deadline:** " + q.Deadline.Format("2006-01-02 15:04 UTC") + "\n")
		if q.Description != "" {
			b.WriteString("\n" + md(q.Description) + "\n")
		}
		b.WriteString("\n[Details](quest/" + strconv.FormatInt(q.ID, 10) + ")\n\n---\n\n")
	}
	if shown == 0 {
		if openOnly {
			b.WriteString("_No open quests right now. Post the first one!_\n\n")
		} else {
			b.WriteString("_No quests yet._\n\n")
		}
	}
	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Post** — `PostQuest(title, description, category, deadlineHours)` with `-send <reward>ugnot`. The reward is escrowed by this realm.\n")
	b.WriteString("2. **Claim** — `ClaimQuest(id)` as a hunter (not the poster).\n")
	b.WriteString("3. **Prove** — `SubmitProof(id, proofLink)` when the work is done.\n")
	b.WriteString("4. **Get paid** — the poster calls `ApproveQuest(id)` and the escrow pays the hunter.\n\n")
	b.WriteString("Posters can `CancelQuest(id)` while a quest is still open, `RejectProof(id)` to ask for better work, ")
	b.WriteString("and `ReclaimExpired(id)` after the deadline if no proof was submitted. Hunters can `AbandonQuest(id)` to reopen a quest.\n")
	return b.String()
}

func renderQuest(q *Quest) string {
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatInt(q.ID, 10) + ": " + md(q.Title) + "\n\n")
	b.WriteString("- **Status:** " + q.Status + "\n")
	b.WriteString("- **Reward:** " + strconv.FormatInt(q.Reward, 10) + Denom + "\n")
	b.WriteString("- **Category:** " + md(q.Category) + "\n")
	b.WriteString("- **Poster:** `" + string(q.Poster) + "`\n")
	if q.Hunter != address("") {
		b.WriteString("- **Hunter:** `" + string(q.Hunter) + "`\n")
	}
	b.WriteString("- **Posted:** " + q.CreatedAt.Format("2006-01-02 15:04 UTC") + "\n")
	b.WriteString("- **Deadline:** " + q.Deadline.Format("2006-01-02 15:04 UTC") + "\n")
	b.WriteString("- **Proof rejections:** " + strconv.FormatInt(q.Rejections, 10) + "\n")
	if q.Description != "" {
		b.WriteString("\n## Description\n\n" + md(q.Description) + "\n")
	}
	if q.Proof != "" {
		b.WriteString("\n## Submitted proof\n\n" + md(q.Proof) + "\n")
	}
	b.WriteString("\n[Back to the board](.) · [Leaderboard](leaderboard)\n")
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Quest Ledger — Leaderboard\n\n## Top hunters\n\n")
	hunters := sortedHunters()
	if len(hunters) == 0 {
		b.WriteString("_No completed quests yet._\n\n")
	} else {
		b.WriteString("| Rank | Hunter | Completed | Earned |\n|---|---|---|---|\n")
		for i, h := range hunters {
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(h.Addr) + "` | " +
				strconv.FormatInt(h.Completed, 10) + " | " + strconv.FormatInt(h.Earned, 10) + Denom + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Top posters\n\n")
	posters := sortedPosters()
	if len(posters) == 0 {
		b.WriteString("_No quests posted yet._\n\n")
	} else {
		b.WriteString("| Rank | Poster | Posted | Completed | Paid out |\n|---|---|---|---|---|\n")
		for i, p := range posters {
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(p.Addr) + "` | " +
				strconv.FormatInt(p.Posted, 10) + " | " + strconv.FormatInt(p.Completed, 10) +
				" | " + strconv.FormatInt(p.PaidOut, 10) + Denom + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("[Back to the board](.)\n")
	return b.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

// mustReceiveReward validates a payable call and returns the poster and the
// escrowed amount. The direct-user-call check must come before reading the
// attached coins: only then does the envelope guarantee the coins actually
// landed at this realm.
func mustReceiveReward(cur realm) (address, int64) {
	if !cur.Previous().IsUserCall() {
		panic("questledger: PostQuest must be called directly by a user (maketx call) with -send")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != Denom || coins[0].Amount <= 0 {
		panic("questledger: attach exactly one positive ugnot reward with -send")
	}
	return cur.Previous().Address(), coins[0].Amount
}

// mustCallerNoCoins returns the caller for non-payable entry points and
// rejects attached coins so they cannot be stranded in the realm.
func mustCallerNoCoins(cur realm) address {
	if len(unsafe.OriginSend()) != 0 {
		panic("questledger: do not attach coins to this call")
	}
	return cur.Previous().Address()
}

// pay sends ugnot out of the realm's escrow.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

func mustQuest(id int64) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	panic("questledger: quest not found")
}

func hunterStat(addr address) *HunterStat {
	for _, h := range hunterStats {
		if h.Addr == addr {
			return h
		}
	}
	h := &HunterStat{Addr: addr}
	hunterStats = append(hunterStats, h)
	return h
}

func posterStat(addr address) *PosterStat {
	for _, p := range posterStats {
		if p.Addr == addr {
			return p
		}
	}
	p := &PosterStat{Addr: addr}
	posterStats = append(posterStats, p)
	return p
}

// sortedHunters returns a copy of hunter stats ranked by earnings, then
// completions. Insertion sort: boards are small and this stays obviously
// deterministic.
func sortedHunters() []*HunterStat {
	out := make([]*HunterStat, len(hunterStats))
	copy(out, hunterStats)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && hunterBefore(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func hunterBefore(a, b *HunterStat) bool {
	if a.Earned != b.Earned {
		return a.Earned > b.Earned
	}
	return a.Completed > b.Completed
}

func sortedPosters() []*PosterStat {
	out := make([]*PosterStat, len(posterStats))
	copy(out, posterStats)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && posterBefore(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func posterBefore(a, b *PosterStat) bool {
	if a.PaidOut != b.PaidOut {
		return a.PaidOut > b.PaidOut
	}
	return a.Posted > b.Posted
}

// md neutralises characters that would break the board's Markdown layout.
func md(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}
