// Package tavernboard implements TavernBoard, an on-chain bounty board
// for the Gnome Tavern Hackathon (Gno.land / DoraHacks).
//
// Anyone can post a task with a real GNOT reward attached. The reward is
// held in escrow by the realm itself — not by the poster, not by a third
// party — and is only released when the poster approves the worker's
// submission. The full lifecycle is enforced on-chain:
//
//	CreateBounty -> ClaimBounty -> SubmitWork -> ApproveWork (pays worker)
//	                                   |    \
//	                              RejectWork  (worker may resubmit)
//	CancelBounty (poster, only while open) refunds the escrow.
//	ReclaimExpired (poster, after the deadline) refunds un finished work,
//	but a bounty with work already submitted can never be reclaimed —
//	the poster must approve or reject it. Workers are protected first.
//
// Deadlines are wall-clock minutes so the whole loop (post, claim,
// submit, approve) can be demoed in a single session; a 1-day bounty is
// durationMinutes = 1440, the maximum is 30 days.
package tavernboard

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

// pkgPath is this realm's own on-chain path, used in rendered help text.
const pkgPath = "gno.land/r/g13plz7lp8sez0ex2pdfzz3846npp9sldfeh2zl7/tavernboard"

const (
	denomUGNOT = "ugnot"

	minReward          = int64(1_000_000) // 1 GNOT
	minDurationMinutes = int64(10)
	maxDurationMinutes = int64(43_200) // 30 days

	maxTitleLen    = 80
	maxDetailsLen  = 1024
	maxCategoryLen = 24
)

// status is the lifecycle state of a bounty.
type status int

const (
	statusOpen status = iota
	statusClaimed
	statusSubmitted
	statusCompleted
	statusCancelled
	statusExpired
)

func (s status) String() string {
	switch s {
	case statusOpen:
		return "Open"
	case statusClaimed:
		return "Claimed"
	case statusSubmitted:
		return "Submitted"
	case statusCompleted:
		return "Completed"
	case statusCancelled:
		return "Cancelled"
	case statusExpired:
		return "Expired"
	}
	return "Unknown"
}

// Bounty is one task posted on the board. Reward (ugnot) sits in the
// realm's own account from CreateBounty until it is paid to the worker
// (ApproveWork) or refunded to the poster (CancelBounty/ReclaimExpired).
type Bounty struct {
	ID         int
	Poster     address
	Title      string
	Details    string
	Category   string
	Reward     int64 // ugnot, escrowed by the realm
	Status     status
	Worker     address // empty until claimed
	Submission string  // worker's delivery note, set by SubmitWork
	CreatedAt  int64   // unix seconds
	Deadline   int64   // unix seconds
}

var (
	bounties avl.Tree // padID(ID) -> *Bounty
	lastID   int

	escrowed int64 // ugnot currently held for active bounties
	paidOut  int64 // ugnot paid to workers, all time
	refunded int64 // ugnot returned to posters, all time
)

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

// CreateBounty posts a new bounty. The caller must attach the reward in
// ugnot to the call (-send <amount>ugnot); the coins land in the realm's
// account and stay there as escrow until payout or refund.
// durationMinutes is measured from now (block time). Returns the new
// bounty's id.
//
// Only direct user calls are accepted: unsafe.OriginSend() describes a
// real payment to this realm only when the caller is a pure EOA. An
// intermediate realm could otherwise attach -send to the transaction,
// spend the envelope elsewhere, and have OriginSend() describe a phantom
// payment (same reasoning as the official atomicswap example).
func CreateBounty(cur realm, title string, details string, category string, durationMinutes int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	poster := cur.Previous().Address()

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == denomUGNOT,
		"attach exactly one ugnot payment as the reward")
	reward := sent[0].Amount
	require(reward >= minReward, "reward must be at least 1 GNOT (1000000 ugnot)")

	require(len(title) > 0 && len(title) <= maxTitleLen, "title must be 1-80 characters")
	require(len(details) <= maxDetailsLen, "details too long (max 1024 characters)")
	require(len(category) <= maxCategoryLen, "category too long (max 24 characters)")
	require(durationMinutes >= minDurationMinutes && durationMinutes <= maxDurationMinutes,
		"duration must be between 10 minutes and 30 days")
	if category == "" {
		category = "general"
	}

	now := time.Now().Unix()
	lastID++
	b := &Bounty{
		ID:        lastID,
		Poster:    poster,
		Title:     title,
		Details:   details,
		Category:  category,
		Reward:    reward,
		Status:    statusOpen,
		CreatedAt: now,
		Deadline:  now + durationMinutes*60,
	}
	bounties.Set(padID(b.ID), b)
	escrowed += reward
	return b.ID
}

// ClaimBounty assigns the caller as the worker of an open bounty.
// The poster cannot claim their own bounty, and nobody can claim after
// the deadline.
func ClaimBounty(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(b.Status == statusOpen, "bounty is not open")
	require(caller != b.Poster, "cannot claim your own bounty")
	require(time.Now().Unix() < b.Deadline, "bounty deadline has passed")
	b.Worker = caller
	b.Status = statusClaimed
	return ufmt.Sprintf("bounty %d claimed by %s", id, caller)
}

// UnclaimBounty lets the current worker hand a claimed bounty back to
// the board, so someone else can pick it up.
func UnclaimBounty(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(b.Status == statusClaimed, "bounty is not claimed")
	require(caller == b.Worker, "only the worker can unclaim")
	b.Worker = ""
	b.Status = statusOpen
	return ufmt.Sprintf("bounty %d returned to the board", id)
}

// SubmitWork marks a claimed bounty as delivered. The note should point
// at the work product (a link, a realm path, a commit hash, ...).
func SubmitWork(cur realm, id int, note string) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(b.Status == statusClaimed, "bounty is not in claimed state")
	require(caller == b.Worker, "only the worker can submit work")
	require(len(note) > 0 && len(note) <= maxDetailsLen, "submission note must be 1-1024 characters")
	b.Submission = note
	b.Status = statusSubmitted
	return ufmt.Sprintf("bounty %d submitted for review", id)
}

// ApproveWork releases the escrowed reward to the worker. Only the
// poster, only after a submission. This is the only function that pays
// a worker, and it can run exactly once per bounty.
func ApproveWork(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(b.Status == statusSubmitted, "bounty has no submission to approve")
	require(caller == b.Poster, "only the poster can approve work")
	pay(cur, b.Worker, b.Reward)
	b.Status = statusCompleted
	escrowed -= b.Reward
	paidOut += b.Reward
	return ufmt.Sprintf("bounty %d completed: %d ugnot paid to %s", id, b.Reward, b.Worker)
}

// RejectWork sends a submission back to the worker, who may fix it and
// submit again. The escrow stays locked.
func RejectWork(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(b.Status == statusSubmitted, "bounty has no submission to reject")
	require(caller == b.Poster, "only the poster can reject work")
	b.Submission = ""
	b.Status = statusClaimed
	return ufmt.Sprintf("bounty %d sent back to the worker for revision", id)
}

// CancelBounty refunds the escrow to the poster. Only while the bounty
// is still open — once a worker has claimed it, the poster must wait
// for the deadline (ReclaimExpired) or for a submission.
func CancelBounty(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(caller == b.Poster, "only the poster can cancel")
	require(b.Status == statusOpen, "only an open bounty can be cancelled")
	pay(cur, b.Poster, b.Reward)
	b.Status = statusCancelled
	escrowed -= b.Reward
	refunded += b.Reward
	return ufmt.Sprintf("bounty %d cancelled: %d ugnot refunded", id, b.Reward)
}

// ReclaimExpired refunds the escrow to the poster once the deadline has
// passed, for bounties that are still open or claimed-but-never-submitted.
// A submitted bounty can NOT be reclaimed: the worker did the work, so
// the poster must approve or reject it. This rule is the worker's
// protection against a poster who goes silent after delivery.
func ReclaimExpired(cur realm, id int) string {
	b := mustBounty(id)
	caller := cur.Previous().Address()
	require(caller == b.Poster, "only the poster can reclaim")
	require(b.Status != statusSubmitted, "submitted work must be approved or rejected, not reclaimed")
	require(b.Status == statusOpen || b.Status == statusClaimed, "bounty is already closed")
	require(time.Now().Unix() >= b.Deadline, "bounty has not expired yet")
	pay(cur, b.Poster, b.Reward)
	b.Status = statusExpired
	escrowed -= b.Reward
	refunded += b.Reward
	return ufmt.Sprintf("bounty %d expired: %d ugnot refunded", id, b.Reward)
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

// BountyCount returns how many bounties have ever been posted.
func BountyCount() int { return lastID }

// ActiveEscrow returns the ugnot currently held in escrow.
func ActiveEscrow() int64 { return escrowed }

// TotalPaidOut returns the ugnot paid to workers, all time.
func TotalPaidOut() int64 { return paidOut }

// GetBounty returns a one-line summary of a bounty.
func GetBounty(id int) string {
	b := mustBounty(id)
	return ufmt.Sprintf("#%d [%s] %s — %s GNOT · poster %s · worker %s · deadline %s",
		b.ID, b.Status, b.Title, formatGNOT(b.Reward), b.Poster, workerOrNone(b),
		time.Unix(b.Deadline, 0).UTC().Format("2006-01-02 15:04 UTC"))
}

// Render is the gnoweb home page of the board. Render("bounty/<id>")
// shows one bounty's detail page.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "bounty/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "bounty/"))
		if err != nil || id < 1 {
			return "# TavernBoard\n\nInvalid bounty id.\n\n[Back to the board]()"
		}
		return renderBounty(id)
	}
	return "# TavernBoard\n\nUnknown page.\n\n[Back to the board]()"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# TavernBoard\n\n")
	sb.WriteString("An on-chain bounty board with real GNOT escrow. Post a task, " +
		"attach the reward, and the realm holds the coins until the work is approved. " +
		"No middleman can run off with the pot: payout and refund rules are enforced by this realm.\n\n")
	sb.WriteString(ufmt.Sprintf("**Bounties posted:** %d · **Escrow active:** %s GNOT · **Paid to workers:** %s GNOT · **Refunded:** %s GNOT\n\n",
		lastID, formatGNOT(escrowed), formatGNOT(paidOut), formatGNOT(refunded)))

	writeSection := func(title string, want ...status) {
		sb.WriteString("## " + title + "\n\n")
		n := 0
		bounties.IterateByOffset(0, bounties.Size(), func(key string, value any) bool {
			b := value.(*Bounty)
			for _, s := range want {
				if b.Status == s {
					sb.WriteString(ufmt.Sprintf("- **[#%d %s](bounty/%d)** — %s GNOT · `%s` · poster %s · deadline %s\n",
						b.ID, b.Title, b.ID, formatGNOT(b.Reward), b.Category, b.Poster,
						time.Unix(b.Deadline, 0).UTC().Format("2006-01-02 15:04 UTC")))
					n++
				}
			}
			return true
		})
		if n == 0 {
			sb.WriteString("_None yet._\n")
		}
		sb.WriteString("\n")
	}
	writeSection("Open bounties", statusOpen)
	writeSection("In progress", statusClaimed, statusSubmitted)
	writeSection("Completed", statusCompleted)
	writeSection("Closed (cancelled / expired)", statusCancelled, statusExpired)

	sb.WriteString("## Post a bounty\n\n")
	sb.WriteString("```\n")
	sb.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %s -func CreateBounty \\\n", pkgPath))
	sb.WriteString("  -args '<title>' -args '<details>' -args '<category>' -args <durationMinutes> \\\n")
	sb.WriteString("  -send '<reward>ugnot' -gas-fee 5000ugnot -gas-wanted 5000000 \\\n")
	sb.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <your-key>\n")
	sb.WriteString("```\n")
	return sb.String()
}

func renderBounty(id int) string {
	v := bounties.Get(padID(id))
	if v == nil {
		return "# TavernBoard\n\nBounty not found.\n\n[Back to the board]()"
	}
	b := v.(*Bounty)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# #%d %s\n\n", b.ID, b.Title))
	sb.WriteString(ufmt.Sprintf("- **Status:** %s\n", b.Status))
	sb.WriteString(ufmt.Sprintf("- **Reward:** %s GNOT (%d ugnot, held in escrow by the realm)\n", formatGNOT(b.Reward), b.Reward))
	sb.WriteString(ufmt.Sprintf("- **Category:** %s\n", b.Category))
	sb.WriteString(ufmt.Sprintf("- **Poster:** %s\n", b.Poster))
	sb.WriteString(ufmt.Sprintf("- **Worker:** %s\n", workerOrNone(b)))
	sb.WriteString(ufmt.Sprintf("- **Posted:** %s\n", time.Unix(b.CreatedAt, 0).UTC().Format("2006-01-02 15:04 UTC")))
	sb.WriteString(ufmt.Sprintf("- **Deadline:** %s\n", time.Unix(b.Deadline, 0).UTC().Format("2006-01-02 15:04 UTC")))
	if b.Details != "" {
		sb.WriteString(ufmt.Sprintf("\n## Details\n\n%s\n", b.Details))
	}
	if b.Submission != "" {
		sb.WriteString(ufmt.Sprintf("\n## Submission\n\n%s\n", b.Submission))
	}
	sb.WriteString("\n[Back to the board]()\n")
	return sb.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func mustBounty(id int) *Bounty {
	v := bounties.Get(padID(id))
	if v == nil {
		panic("bounty not found")
	}
	return v.(*Bounty)
}

// pay moves ugnot out of the realm's own account. The realm can only
// spend what it actually holds, so payouts are bounded by real escrow.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// padID zero-pads ids so AVL iteration order matches numeric order.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func workerOrNone(b *Bounty) string {
	if b.Worker == "" {
		return "(none)"
	}
	return string(b.Worker)
}

// formatGNOT renders a ugnot amount as a GNOT decimal string.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := ufmt.Sprintf("%06d", frac)
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
