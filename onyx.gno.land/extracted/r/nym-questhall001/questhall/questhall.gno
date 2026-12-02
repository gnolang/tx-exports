// Package questhall implements an on-chain Tavern Quest, Crowdfunded Top-Up &
// Milestone Escrow board on Gno.land (Onyx Testnet / onyx-1).
//
// Sponsors lock ugnot inside the Realm via unsafe.OriginSend() + OriginCall guards.
// Community members can crowdfund additional ugnot onto active quests via TopUpQuest.
// Builders claim quests with single-claimant protection and submit deliverable proofs,
// and funds are released atomically via BankerTypeRealmSend under strict
// Checks-Effects-Interactions ordering.
package questhall

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// QuestStatus represents the lifecycle state of an on-chain quest.
type QuestStatus string

const (
	StatusOpen      QuestStatus = "OPEN"
	StatusClaimed   QuestStatus = "CLAIMED"
	StatusSubmitted QuestStatus = "SUBMITTED"
	StatusCompleted QuestStatus = "COMPLETED"
	StatusCancelled QuestStatus = "CANCELLED"
)

const (
	minRewardUgnot int64 = 1_000_000 // 1 GNOT minimum escrow
	maxTitleLen    int   = 100
	maxSummaryLen  int   = 500
	maxProofLen    int   = 300
)

// Quest stores funding terms, crowdfunded top-up count, and progress state.
type Quest struct {
	ID           uint64
	Title        string
	Summary      string
	Category     string
	Sponsor      address
	RewardUgnot  int64
	Contributors uint64
	CreatedAt    int64
	DeadlineUnix int64
	Status       QuestStatus
	Claimant     address
	ProofURL     string
	CompletedAt  int64
}

// HunterStats tracks completed quests and total earned ugnot per contributor.
type HunterStats struct {
	Address     address
	QuestsWon   uint64
	TotalEarned int64
}

var (
	quests       *avl.Tree // key: zero-padded uint64 -> *Quest
	hunterStats  *avl.Tree // key: address.String() -> *HunterStats
	nextQuestID  uint64
	totalEscrow  int64
	totalPaid    int64
	realmPkgPath string
)

func init(cur realm) {
	realmPkgPath = cur.PkgPath()
	resetBoardVars()
}

func resetBoardVars() {
	quests = avl.NewTree()
	hunterStats = avl.NewTree()
	nextQuestID = 1
	totalEscrow = 0
	totalPaid = 0
}

// CreateQuest posts a new funded quest and locks the attached ugnot inside the realm treasury.
func CreateQuest(cur realm, title, summary, category string, durationHours int64) uint64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}

	title = strings.TrimSpace(title)
	summary = strings.TrimSpace(summary)
	category = strings.TrimSpace(category)
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("invalid title length (must be 1..100 chars)")
	}
	if len(summary) == 0 || len(summary) > maxSummaryLen {
		panic("invalid summary length (must be 1..500 chars)")
	}
	if category == "" {
		category = "General"
	}
	if durationHours < 1 || durationHours > 24*90 {
		panic("durationHours must be between 1 and 2160 hours")
	}

	sent := unsafe.OriginSend()
	ugnotAmount := sent.AmountOf("ugnot")
	if ugnotAmount < minRewardUgnot || len(sent) != 1 {
		panic("must attach at least 1000000 ugnot (1 GNOT) and only ugnot")
	}

	sponsor := prev.Address()
	now := time.Now().Unix()
	id := nextQuestID
	nextQuestID++

	q := &Quest{
		ID:           id,
		Title:        title,
		Summary:      summary,
		Category:     category,
		Sponsor:      sponsor,
		RewardUgnot:  ugnotAmount,
		Contributors: 1,
		CreatedAt:    now,
		DeadlineUnix: now + durationHours*3600,
		Status:       StatusOpen,
	}
	quests.Set(questKey(id), q)
	totalEscrow += ugnotAmount

	chain.Emit(
		"QuestCreated",
		"id", strconv.FormatUint(id, 10),
		"sponsor", sponsor.String(),
		"reward_ugnot", strconv.FormatInt(ugnotAmount, 10),
		"category", category,
	)
	return id
}

// TopUpQuest lets any community member add extra ugnot to an active quest's escrow pool.
func TopUpQuest(cur realm, id uint64) int64 {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)

	if q.Status != StatusOpen && q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("cannot top up completed or cancelled quest")
	}

	sent := unsafe.OriginSend()
	added := sent.AmountOf("ugnot")
	if added < minRewardUgnot || len(sent) != 1 {
		panic("top-up must attach at least 1000000 ugnot (1 GNOT) and only ugnot")
	}

	q.RewardUgnot += added
	q.Contributors++
	totalEscrow += added

	chain.Emit(
		"QuestToppedUp",
		"id", strconv.FormatUint(id, 10),
		"funder", prev.Address().String(),
		"added_ugnot", strconv.FormatInt(added, 10),
		"new_total_ugnot", strconv.FormatInt(q.RewardUgnot, 10),
	)
	return q.RewardUgnot
}

// ClaimQuest locks an OPEN quest to a single builder so work is protected from sniping.
func ClaimQuest(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)
	caller := cur.Previous().Address()

	if q.Status != StatusOpen {
		panic("quest is not OPEN")
	}
	if time.Now().Unix() > q.DeadlineUnix {
		panic("quest deadline has passed")
	}
	if caller == q.Sponsor {
		panic("sponsor cannot claim own quest")
	}

	q.Status = StatusClaimed
	q.Claimant = caller

	chain.Emit(
		"QuestClaimed",
		"id", strconv.FormatUint(id, 10),
		"claimant", caller.String(),
	)
}

// SubmitProof records the deliverable URL/hash from the active claimant for sponsor review.
func SubmitProof(cur realm, id uint64, proofURL string) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)
	caller := cur.Previous().Address()

	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("quest must be CLAIMED or SUBMITTED to update proof")
	}
	if caller != q.Claimant {
		panic("only the active claimant can submit proof")
	}
	proofURL = strings.TrimSpace(proofURL)
	if len(proofURL) == 0 || len(proofURL) > maxProofLen {
		panic("invalid proofURL length (must be 1..300 chars)")
	}

	q.ProofURL = proofURL
	q.Status = StatusSubmitted

	chain.Emit(
		"ProofSubmitted",
		"id", strconv.FormatUint(id, 10),
		"claimant", caller.String(),
		"proof_url", proofURL,
	)
}

// ReleaseClaim lets the active claimant step down (or sponsor drop unclaimed timeout) so another builder can pick up the quest.
func ReleaseClaim(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)
	caller := cur.Previous().Address()

	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("quest has no active claim")
	}
	if caller != q.Claimant && caller != q.Sponsor {
		panic("only claimant or sponsor can release claim")
	}
	if caller == q.Sponsor && q.Status == StatusSubmitted {
		panic("cannot unilaterally drop claimant after proof is submitted")
	}

	q.Status = StatusOpen
	q.Claimant = ""
	q.ProofURL = ""

	chain.Emit("ClaimReleased", "id", strconv.FormatUint(id, 10))
}

// ApproveAndPayout marks a SUBMITTED quest COMPLETED and transfers escrowed ugnot to the claimant.
// Follows strict Checks-Effects-Interactions ordering before calling Banker.SendCoins.
func ApproveAndPayout(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)
	caller := cur.Previous().Address()

	if caller != q.Sponsor {
		panic("only sponsor can approve payout")
	}
	if q.Status != StatusSubmitted {
		panic("quest must be in SUBMITTED state")
	}
	if q.Claimant == "" {
		panic("missing claimant")
	}

	// Effects first (prevents any reentrancy window)
	reward := q.RewardUgnot
	claimant := q.Claimant
	q.Status = StatusCompleted
	q.CompletedAt = time.Now().Unix()
	totalEscrow -= reward
	totalPaid += reward
	recordHunterWin(claimant, reward)

	// Interaction last
	realmAddr := cur.Address()
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(realmAddr, claimant, chain.Coins{chain.NewCoin("ugnot", reward)})

	chain.Emit(
		"QuestPaid",
		"id", strconv.FormatUint(id, 10),
		"claimant", claimant.String(),
		"reward_ugnot", strconv.FormatInt(reward, 10),
	)
}

// CancelAndRefund allows the sponsor to cancel an OPEN quest, or reclaim funds after deadline expiry.
func CancelAndRefund(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	q := mustGetQuest(id)
	caller := cur.Previous().Address()

	if caller != q.Sponsor {
		panic("only sponsor can cancel quest")
	}
	now := time.Now().Unix()
	if q.Status == StatusOpen {
		// Sponsor can always cancel an unclaimed OPEN quest
	} else if (q.Status == StatusClaimed || q.Status == StatusSubmitted) && now > q.DeadlineUnix {
		// Expired quest can be reclaimed by sponsor
	} else {
		panic("cannot cancel active claimed/submitted quest before deadline")
	}

	// Effects first
	refund := q.RewardUgnot
	q.Status = StatusCancelled
	totalEscrow -= refund

	// Interaction last
	realmAddr := cur.Address()
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(realmAddr, q.Sponsor, chain.Coins{chain.NewCoin("ugnot", refund)})

	chain.Emit(
		"QuestCancelled",
		"id", strconv.FormatUint(id, 10),
		"sponsor", q.Sponsor.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

// GetQuestCount returns total quests posted so far.
func GetQuestCount() int {
	return quests.Size()
}

// GetQuestJSON returns a single quest serialized as deterministic JSON for RPC clients.
func GetQuestJSON(id uint64) string {
	val := quests.Get(questKey(id))
	if val == nil {
		return "{}"
	}
	return serializeQuest(val.(*Quest))
}

// GetBoardJSON returns the full quest board state + treasury totals as deterministic JSON.
func GetBoardJSON() string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(
		`{"total_quests":%d,"total_escrow_ugnot":%d,"total_paid_ugnot":%d,"quests":[`,
		quests.Size(), totalEscrow, totalPaid,
	))
	first := true
	quests.Iterate("", "", func(_ string, val any) bool {
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(serializeQuest(val.(*Quest)))
		return false
	})
	sb.WriteString("]}")
	return sb.String()
}

// GetStatsJSON returns hunter leaderboard metrics as deterministic JSON.
func GetStatsJSON() string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf(
		`{"total_quests":%d,"total_escrow_ugnot":%d,"total_paid_ugnot":%d,"hunters":[`,
		quests.Size(), totalEscrow, totalPaid,
	))
	first := true
	hunterStats.Iterate("", "", func(_ string, val any) bool {
		hs := val.(*HunterStats)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(ufmt.Sprintf(
			`{"address":%q,"quests_won":%d,"total_earned_ugnot":%d}`,
			hs.Address.String(), hs.QuestsWon, hs.TotalEarned,
		))
		return false
	})
	sb.WriteString("]}")
	return sb.String()
}

// Render provides multi-route gnoweb UI: "" (board), "quest/<id>" (detail), "stats" (leaderboard), "help" (CLI guide).
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "stats" {
		return renderStats()
	}
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "quest/") {
		idStr := strings.TrimPrefix(path, "quest/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# 400 — Invalid Quest ID\n"
		}
		return renderQuestDetail(id)
	}
	return "# 404 — Page Not Found\n\nReturn to [QuestHall Board](.).\n"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# QuestHall — Tavern Micro-Bounty & Escrow Board\n\n")
	sb.WriteString(ufmt.Sprintf(
		"**Total Quests:** %d | **Active Escrow:** %s | **Total Paid:** %s\n\n",
		quests.Size(), formatGnot(totalEscrow), formatGnot(totalPaid),
	))
	sb.WriteString("[Hunter Leaderboard](:stats) · [CLI & Integration Help](:help)\n\n")
	sb.WriteString("| ID | Category | Title | Reward | Funders | Status | Action |\n")
	sb.WriteString("| :--- | :--- | :--- | :--- | :---: | :--- | :--- |\n")

	if quests.Size() == 0 {
		sb.WriteString("| - | - | *No quests posted yet — call `CreateQuest` with ugnot!* | - | - | - | - |\n")
		return sb.String()
	}

	quests.ReverseIterate("", "", func(_ string, val any) bool {
		q := val.(*Quest)
		sb.WriteString(ufmt.Sprintf(
			"| #%d | %s | %s | %s | %d | `%s` | [Inspect](:quest/%d) |\n",
			q.ID, q.Category, q.Title, formatGnot(q.RewardUgnot), q.Contributors, string(q.Status), q.ID,
		))
		return false
	})
	return sb.String()
}

func renderQuestDetail(id uint64) string {
	val := quests.Get(questKey(id))
	if val == nil {
		return ufmt.Sprintf("# Quest #%d Not Found\n\n[Back to Board](.)\n", id)
	}
	q := val.(*Quest)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Quest #%d: %s\n\n", q.ID, q.Title))
	sb.WriteString(ufmt.Sprintf("- **Status:** `%s`\n", string(q.Status)))
	sb.WriteString(ufmt.Sprintf("- **Category:** %s\n", q.Category))
	sb.WriteString(ufmt.Sprintf("- **Escrowed Reward:** %s (%d funder(s))\n", formatGnot(q.RewardUgnot), q.Contributors))
	sb.WriteString(ufmt.Sprintf("- **Sponsor:** `%s`\n", q.Sponsor.String()))
	sb.WriteString(ufmt.Sprintf("- **Deadline (Unix):** `%d`\n", q.DeadlineUnix))
	if q.Claimant != "" {
		sb.WriteString(ufmt.Sprintf("- **Claimant:** `%s`\n", q.Claimant.String()))
	}
	if q.ProofURL != "" {
		sb.WriteString(ufmt.Sprintf("- **Proof Submitted:** `%s`\n", q.ProofURL))
	}
	sb.WriteString("\n## Specification\n\n")
	sb.WriteString(q.Summary + "\n\n")
	sb.WriteString("## Quick CLI Action\n\n")
	sb.WriteString(ufmt.Sprintf(
		"```bash\ngnokey maketx call -pkgpath %q -func \"ClaimQuest\" -args \"%d\" -chainid \"onyx-1\" -remote \"https://rpc.onyx.testnets.gno.land:443\" <KEY>\n```\n\n",
		realmPkgPath, q.ID,
	))
	sb.WriteString("[Back to QuestHall Board](.)\n")
	return sb.String()
}

func renderStats() string {
	var sb strings.Builder
	sb.WriteString("# QuestHall — Top Bounty Hunters\n\n")
	sb.WriteString(ufmt.Sprintf(
		"**Active Escrow:** %s | **Total Paid Out:** %s\n\n",
		formatGnot(totalEscrow), formatGnot(totalPaid),
	))
	sb.WriteString("| Hunter Address | Quests Won | Total Earned |\n")
	sb.WriteString("| :--- | :---: | :--- |\n")
	if hunterStats.Size() == 0 {
		sb.WriteString("| *No completed payouts yet* | 0 | 0 GNOT |\n")
	} else {
		hunterStats.Iterate("", "", func(_ string, val any) bool {
			hs := val.(*HunterStats)
			sb.WriteString(ufmt.Sprintf("| `%s` | %d | %s |\n", hs.Address.String(), hs.QuestsWon, formatGnot(hs.TotalEarned)))
			return false
		})
	}
	sb.WriteString("\n[Back to QuestHall Board](.)\n")
	return sb.String()
}

func renderHelp() string {
	return ufmt.Sprintf(
		"# QuestHall — Integration Guide\n\n"+
			"1. **Post Funded Quest**: `CreateQuest(title, summary, category, durationHours)` sending `>= 1000000ugnot`.\n"+
			"2. **Crowdfund Quest**: `TopUpQuest(id)` sending `>= 1000000ugnot`.\n"+
			"3. **Claim & Deliver**: `ClaimQuest(id)` -> `SubmitProof(id, proofURL)`.\n"+
			"4. **Settle Atomically**: Sponsor calls `ApproveAndPayout(id)`.\n\n"+
			"**Active PkgPath:** `%s`\n\n[Back to QuestHall Board](.)\n",
		realmPkgPath,
	)
}

func serializeQuest(q *Quest) string {
	return ufmt.Sprintf(
		`{"id":%d,"title":%q,"summary":%q,"category":%q,"sponsor":%q,"reward_ugnot":%d,"contributors":%d,"status":%q,"claimant":%q,"proof_url":%q,"deadline_unix":%d}`,
		q.ID, q.Title, q.Summary, q.Category, q.Sponsor.String(), q.RewardUgnot, q.Contributors, string(q.Status), q.Claimant.String(), q.ProofURL, q.DeadlineUnix,
	)
}

func mustGetQuest(id uint64) *Quest {
	val := quests.Get(questKey(id))
	if val == nil {
		panic("quest not found")
	}
	return val.(*Quest)
}

func recordHunterWin(addr address, reward int64) {
	key := addr.String()
	if val := hunterStats.Get(key); val != nil {
		hs := val.(*HunterStats)
		hs.QuestsWon++
		hs.TotalEarned += reward
		return
	}
	hunterStats.Set(key, &HunterStats{
		Address:     addr,
		QuestsWon:   1,
		TotalEarned: reward,
	})
}

func questKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := (ugnot % 1_000_000) / 10_000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	return ufmt.Sprintf("%d.%02d GNOT", whole, frac)
}
