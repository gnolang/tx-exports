package questdesk

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Status codes for a quest lifecycle.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusPaid      = "paid"
	StatusRefunded  = "refunded"
	StatusCancelled = "cancelled"
)

// Quest is a micro-bounty with tip escrowed in this realm.
type Quest struct {
	ID          int
	Poster      address
	Worker      address
	Title       string
	Description string
	TipDenom    string
	TipAmount   int64
	Status      string
	Proof       string
	CreatedAt   time.Time
	Deadline    time.Time
}

var (
	quests  []*Quest
	nextID  int = 1
	minTip  int64 = 1000 // 1000 ugnot = 0.001 GNOT
	maxTitle = 80
	maxDesc  = 500
	maxProof = 500
)

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func requireUser(cur realm) address {
	require(cur.Previous().IsUserCall(), "only direct user calls accepted")
	return cur.Previous().Address()
}

func findQuest(id int) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	return nil
}

func sendFromRealm(cur realm, to address, denom string, amount int64) {
	require(amount > 0, "amount must be positive")
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	require(bk.GetCoin(realmAddr, denom) >= amount, "insufficient realm balance")
	bk.SendCoins(realmAddr, to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// PostQuest locks the attached ugnot tip and opens a new quest.
// Call with: gnokey maketx call ... -func PostQuest -args "Title" -args "Description" -args "72" -send 1000000ugnot
// deadlineHours is how long the worker has after claiming (1..720).
func PostQuest(cur realm, title string, description string, deadlineHours int64) int {
	caller := requireUser(cur)
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	require(len(title) > 0 && len(title) <= maxTitle, "title must be 1..80 chars")
	require(len(description) > 0 && len(description) <= maxDesc, "description must be 1..500 chars")
	require(deadlineHours >= 1 && deadlineHours <= 720, "deadlineHours must be 1..720")

	sent := unsafe.OriginSend()
	require(len(sent) == 1, "send exactly one coin denom as the tip")
	coin := sent[0]
	require(coin.Denom == "ugnot", "tip must be ugnot")
	require(coin.Amount >= minTip, "tip must be at least 1000ugnot")

	now := time.Now()
	q := &Quest{
		ID:          nextID,
		Poster:      caller,
		Title:       title,
		Description: description,
		TipDenom:    coin.Denom,
		TipAmount:   coin.Amount,
		Status:      StatusOpen,
		CreatedAt:   now,
		Deadline:    now.Add(time.Duration(deadlineHours) * time.Hour),
	}
	nextID++
	quests = append(quests, q)
	return q.ID
}

// ClaimQuest assigns the open quest to the caller as worker.
func ClaimQuest(cur realm, id int) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusOpen, "quest is not open")
	require(caller != q.Poster, "poster cannot claim own quest")
	q.Worker = caller
	q.Status = StatusClaimed
	// Reset deadline window from claim time using remaining original duration.
	// Keep original absolute deadline as the work window end for simplicity.
	if time.Now().After(q.Deadline) {
		panic("quest posting window already expired; poster should cancel")
	}
}

// SubmitWork attaches proof text (URL or notes) for the claimed quest.
func SubmitWork(cur realm, id int, proof string) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusClaimed || q.Status == StatusSubmitted, "quest not in claimable work state")
	require(caller == q.Worker, "only the worker can submit")
	proof = strings.TrimSpace(proof)
	require(len(proof) > 0 && len(proof) <= maxProof, "proof must be 1..500 chars")
	require(!time.Now().After(q.Deadline), "deadline passed; ask poster to refund or extend via cancel/repost")
	q.Proof = proof
	q.Status = StatusSubmitted
}

// ApproveAndPay releases the escrowed tip to the worker.
func ApproveAndPay(cur realm, id int) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusSubmitted, "quest must be submitted")
	require(caller == q.Poster, "only poster can approve")
	sendFromRealm(cur, q.Worker, q.TipDenom, q.TipAmount)
	q.Status = StatusPaid
}

// RejectAndRefund returns the tip to the poster after a submission (or claimed work).
func RejectAndRefund(cur realm, id int) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusClaimed || q.Status == StatusSubmitted, "nothing to reject")
	require(caller == q.Poster, "only poster can reject")
	sendFromRealm(cur, q.Poster, q.TipDenom, q.TipAmount)
	q.Status = StatusRefunded
}

// CancelOpen refunds an unclaimed open quest to the poster.
func CancelOpen(cur realm, id int) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusOpen, "only open quests can be cancelled")
	require(caller == q.Poster, "only poster can cancel")
	sendFromRealm(cur, q.Poster, q.TipDenom, q.TipAmount)
	q.Status = StatusCancelled
}

// RefundExpired lets the poster reclaim tip if deadline passed while claimed/submitted.
func RefundExpired(cur realm, id int) {
	caller := requireUser(cur)
	q := findQuest(id)
	require(q != nil, "quest not found")
	require(q.Status == StatusClaimed || q.Status == StatusSubmitted, "quest not refundable via expiry")
	require(caller == q.Poster, "only poster can refund expired")
	require(time.Now().After(q.Deadline), "deadline not reached yet")
	sendFromRealm(cur, q.Poster, q.TipDenom, q.TipAmount)
	q.Status = StatusRefunded
}

// GetQuest returns a short summary for tooling/tests.
func GetQuest(id int) string {
	q := findQuest(id)
	if q == nil {
		return ""
	}
	return formatQuest(q)
}

func formatQuest(q *Quest) string {
	worker := "(none)"
	if q.Worker != address("") {
		worker = q.Worker.String()
	}
	return "#" + strconv.Itoa(q.ID) + " [" + q.Status + "] " + q.Title +
		" | tip=" + strconv.FormatInt(q.TipAmount, 10) + q.TipDenom +
		" | poster=" + q.Poster.String() +
		" | worker=" + worker +
		" | deadline=" + q.Deadline.UTC().Format(time.RFC3339)
}

// Count returns total quests created.
func Count() int {
	return len(quests)
}

// Render powers gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# QuestDesk\n\n")
	b.WriteString("Micro-bounty escrow on Gno.land. Post a task with a locked **ugnot** tip, ")
	b.WriteString("someone claims it, submits proof, and you release payment — or refund.\n\n")
	b.WriteString("**Lifecycle:** `open` → `claimed` → `submitted` → `paid` ")
	b.WriteString("(or `cancelled` / `refunded`).\n\n")

	path = strings.TrimPrefix(path, "/")
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil {
			q := findQuest(id)
			if q == nil {
				b.WriteString("_Quest not found._\n")
				return b.String()
			}
			writeQuestDetail(&b, q)
			return b.String()
		}
	}

	b.WriteString("## How to use (gnokey)\n\n")
	b.WriteString("1. **Post** with tip: `-func PostQuest -args \"Title\" -args \"Desc\" -args \"72\" -send 1000000ugnot`\n")
	b.WriteString("2. **Claim:** `-func ClaimQuest -args \"1\"`\n")
	b.WriteString("3. **Submit proof:** `-func SubmitWork -args \"1\" -args \"https://...\"`\n")
	b.WriteString("4. **Pay worker:** `-func ApproveAndPay -args \"1\"`\n")
	b.WriteString("5. Or **cancel/refund** with `CancelOpen` / `RejectAndRefund` / `RefundExpired`\n\n")

	openN, claimedN, submittedN, paidN := 0, 0, 0, 0
	for _, q := range quests {
		switch q.Status {
		case StatusOpen:
			openN++
		case StatusClaimed:
			claimedN++
		case StatusSubmitted:
			submittedN++
		case StatusPaid:
			paidN++
		}
	}
	b.WriteString("## Stats\n\n")
	b.WriteString("- Total quests: **" + strconv.Itoa(len(quests)) + "**\n")
	b.WriteString("- Open: **" + strconv.Itoa(openN) + "** · Claimed: **" + strconv.Itoa(claimedN) +
		"** · Submitted: **" + strconv.Itoa(submittedN) + "** · Paid: **" + strconv.Itoa(paidN) + "**\n\n")

	b.WriteString("## Board\n\n")
	if len(quests) == 0 {
		b.WriteString("_No quests yet. Be the first to post one._\n")
		return b.String()
	}
	// Newest first
	for i := len(quests) - 1; i >= 0; i-- {
		q := quests[i]
		b.WriteString("### [#" + strconv.Itoa(q.ID) + " " + q.Title + "](" + strconv.Itoa(q.ID) + ")\n")
		b.WriteString("- Status: `" + q.Status + "` · Tip: `" + strconv.FormatInt(q.TipAmount, 10) + q.TipDenom + "`\n")
		b.WriteString("- Poster: `" + q.Poster.String() + "`\n")
		if q.Worker != address("") {
			b.WriteString("- Worker: `" + q.Worker.String() + "`\n")
		}
		b.WriteString("- Deadline: `" + q.Deadline.UTC().Format(time.RFC3339) + "`\n\n")
	}
	return b.String()
}

func writeQuestDetail(b *strings.Builder, q *Quest) {
	b.WriteString("## #" + strconv.Itoa(q.ID) + " " + q.Title + "\n\n")
	b.WriteString("- **Status:** `" + q.Status + "`\n")
	b.WriteString("- **Tip:** `" + strconv.FormatInt(q.TipAmount, 10) + q.TipDenom + "`\n")
	b.WriteString("- **Poster:** `" + q.Poster.String() + "`\n")
	if q.Worker != address("") {
		b.WriteString("- **Worker:** `" + q.Worker.String() + "`\n")
	}
	b.WriteString("- **Created:** `" + q.CreatedAt.UTC().Format(time.RFC3339) + "`\n")
	b.WriteString("- **Deadline:** `" + q.Deadline.UTC().Format(time.RFC3339) + "`\n\n")
	b.WriteString("### Description\n\n")
	b.WriteString(q.Description + "\n\n")
	if q.Proof != "" {
		b.WriteString("### Proof\n\n")
		b.WriteString(q.Proof + "\n\n")
	}
	b.WriteString("[← Back to board](.)\n")
}
