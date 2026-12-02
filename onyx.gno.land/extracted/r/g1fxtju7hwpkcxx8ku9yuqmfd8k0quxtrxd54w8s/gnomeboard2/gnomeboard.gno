// Package gnomeboard is Gnome Board: an on-chain bounty board with GNOT
// escrow on gno.land.
//
// Anyone can post a task and lock its bounty in this realm. Another user
// claims the task, submits proof of the work, and the poster releases the
// escrow on acceptance. The design is deliberately boring about money:
//
//   - Post attaches exactly one ugnot payment; the realm verifies the coins
//     actually landed before recording the task. A failed Post reverts the
//     whole transaction, so the bounty never gets stuck.
//   - The bounty is only ever paid to the claimant (Release, ClaimTimeout)
//     or refunded to the poster (Cancel). No other destination exists.
//   - If the poster goes silent after proof is submitted, anyone may call
//     ClaimTimeout once the 24h review period has passed; it pays the
//     claimant, never the caller.
//   - If the work is never delivered, the poster can cancel after the
//     deadline and get the full bounty back.
//
// All deadlines use on-chain block time (time.Now). Amounts are ugnot
// (1 GNOT = 1,000,000 ugnot).
//
// Flow: Post -> Claim -> SubmitProof -> Release
//                          \-> ClaimTimeout (poster silent 24h after proof)
//       Post -> Cancel (unclaimed, or claimed but no proof by deadline)
package gnomeboard2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// denom is the only coin this board accepts or pays out.
	denom = "ugnot"
	// ugnotPerGNOT converts between display units and chain units.
	ugnotPerGNOT = 1_000_000
	// minBounty is the smallest bounty worth escrowing: 1 GNOT.
	minBounty = 1 * ugnotPerGNOT
	// minDurationHours / maxDurationHours bound the work window a poster
	// may set: 1 hour to 30 days.
	minDurationHours = 1
	maxDurationHours = 720
	// reviewPeriod is how long the poster has to release after proof is
	// submitted before the claimant may take the bounty via ClaimTimeout.
	reviewPeriod = 24 * time.Hour
	// maxTitleLen / maxDetailsLen / maxProofLen bound stored text.
	maxTitleLen   = 120
	maxDetailsLen = 2000
	maxProofLen   = 2000
	// maxBoardRows caps how many tasks Render lists on the home page.
	maxBoardRows = 20
)

// Task states.
const (
	statusOpen      = "open"
	statusClaimed   = "claimed"
	statusSubmitted = "submitted"
	statusDone      = "done"
	statusCancelled = "cancelled"
)

// task is one bounty. It is stored by id in the tasks tree; terminal
// states (done/cancelled) are kept forever so the board is auditable.
type task struct {
	id          int
	poster      address
	title       string
	details     string
	bounty      int64 // ugnot held in escrow until done/cancelled
	status      string
	claimant    address
	proof       string
	createdAt   time.Time
	deadline    time.Time
	claimedAt   time.Time
	submittedAt time.Time
	doneAt      time.Time
}

var (
	tasks       avl.Tree // id string -> *task
	nextID      int
	escrowTotal int64 // ugnot currently held for non-terminal tasks
)

// Post creates a task and locks its bounty in escrow.
//
// Call with exactly one ugnot payment of at least minBounty attached
// (gnokey maketx call ... -send <amount>ugnot). durationHours is the
// work window, 1..720. Returns the new task id.
//
// Direct wallet calls only: the payment check below (unsafe.OriginSend)
// describes a real receipt only when the caller is a plain user call.
func Post(cur realm, title, details string, durationHours int64) int {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("title must be 1-120 chars")
	}
	if len(details) > maxDetailsLen {
		panic("details must be at most 2000 chars")
	}
	if durationHours < minDurationHours || durationHours > maxDurationHours {
		panic("duration must be 1-720 hours")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount < minBounty {
		panic("send at least 1 GNOT (1000000ugnot) as the bounty")
	}
	amt := sent[0].Amount

	// The payment only provably landed here for a user call; confirm the
	// realm balance actually holds it before recording the task.
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if banker_.GetCoin(cur.Address(), denom) < amt {
		panic("bounty not received")
	}

	now := time.Now()
	nextID++
	t := &task{
		id:        nextID,
		poster:    cur.Previous().Address(),
		title:     title,
		details:   details,
		bounty:    amt,
		status:    statusOpen,
		createdAt: now,
		deadline:  now.Add(time.Duration(durationHours) * time.Hour),
	}
	tasks.Set(strconv.Itoa(t.id), t)
	escrowTotal += amt
	chain.Emit("Post",
		"id", strconv.Itoa(t.id),
		"poster", t.poster.String(),
		"bounty_ugnot", strconv.FormatInt(amt, 10),
		"deadline", t.deadline.Format(time.RFC3339),
	)
	return t.id
}

// Claim takes an open task. The poster cannot claim their own task, and
// only one claimant is allowed. The task must still be before its
// deadline.
func Claim(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	t := mustGet(id)
	if t.status != statusOpen {
		panic("task is not open")
	}
	caller := cur.Previous().Address()
	if caller == t.poster {
		panic("poster cannot claim their own task")
	}
	if !time.Now().Before(t.deadline) {
		panic("deadline has passed")
	}
	t.claimant = caller
	t.claimedAt = time.Now()
	t.status = statusClaimed
	tasks.Set(strconv.Itoa(t.id), t)
	chain.Emit("Claim",
		"id", strconv.Itoa(t.id),
		"claimant", caller.String(),
	)
}

// SubmitProof records the claimant's proof of work (text and/or a URL).
// The task must be claimed by the caller and still before its deadline.
func SubmitProof(cur realm, id int, proof string) {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	t := mustGet(id)
	if t.status != statusClaimed {
		panic("task is not awaiting proof")
	}
	if cur.Previous().Address() != t.claimant {
		panic("only the claimant can submit proof")
	}
	if !time.Now().Before(t.deadline) {
		panic("deadline has passed")
	}
	if len(proof) == 0 || len(proof) > maxProofLen {
		panic("proof must be 1-2000 chars")
	}
	t.proof = proof
	t.submittedAt = time.Now()
	t.status = statusSubmitted
	tasks.Set(strconv.Itoa(t.id), t)
	chain.Emit("SubmitProof",
		"id", strconv.Itoa(t.id),
		"claimant", t.claimant.String(),
	)
}

// Release accepts the work and pays the escrowed bounty to the claimant.
// Poster only. Works on claimed tasks (accepted without proof) and on
// submitted tasks.
func Release(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	t := mustGet(id)
	if t.status != statusClaimed && t.status != statusSubmitted {
		panic("task is not awaiting release")
	}
	if cur.Previous().Address() != t.poster {
		panic("only the poster can release")
	}
	pay(cur, t.claimant, t.bounty)
	t.status = statusDone
	t.doneAt = time.Now()
	escrowTotal -= t.bounty
	tasks.Set(strconv.Itoa(t.id), t)
	chain.Emit("Release",
		"id", strconv.Itoa(t.id),
		"to", t.claimant.String(),
		"bounty_ugnot", strconv.FormatInt(t.bounty, 10),
	)
}

// ClaimTimeout pays the bounty to the claimant when the poster has gone
// silent: proof was submitted and the 24h review period has passed
// without a Release. Anyone may call it; the money always goes to the
// claimant, never to the caller.
func ClaimTimeout(cur realm, id int) {
	t := mustGet(id)
	if t.status != statusSubmitted {
		panic("task has no submitted proof awaiting review")
	}
	if !time.Now().After(t.submittedAt.Add(reviewPeriod)) {
		panic("review period has not passed yet")
	}
	pay(cur, t.claimant, t.bounty)
	t.status = statusDone
	t.doneAt = time.Now()
	escrowTotal -= t.bounty
	tasks.Set(strconv.Itoa(t.id), t)
	chain.Emit("ClaimTimeout",
		"id", strconv.Itoa(t.id),
		"to", t.claimant.String(),
		"bounty_ugnot", strconv.FormatInt(t.bounty, 10),
	)
}

// Cancel refunds the bounty to the poster and closes the task. Allowed
// when the task is still open (never claimed), or when it was claimed but
// the deadline passed with no proof submitted. A submitted task cannot be
// cancelled: the poster must Release it or let the review period run out.
func Cancel(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	t := mustGet(id)
	if cur.Previous().Address() != t.poster {
		panic("only the poster can cancel")
	}
	switch t.status {
	case statusOpen:
		// Unclaimed: full refund, no questions asked.
	case statusClaimed:
		// Claimed but no proof yet (proof would move it to submitted).
		if time.Now().Before(t.deadline) {
			panic("deadline has not passed yet")
		}
	default:
		panic("task cannot be cancelled in its current state")
	}
	pay(cur, t.poster, t.bounty)
	t.status = statusCancelled
	t.doneAt = time.Now()
	escrowTotal -= t.bounty
	tasks.Set(strconv.Itoa(t.id), t)
	chain.Emit("Cancel",
		"id", strconv.Itoa(t.id),
		"to", t.poster.String(),
		"bounty_ugnot", strconv.FormatInt(t.bounty, 10),
	)
}

// Count returns the number of tasks ever posted.
func Count() int {
	return nextID
}

// OpenCount returns the number of tasks currently open for claiming.
func OpenCount() int {
	n := 0
	tasks.Iterate("", "", func(_ string, value any) bool {
		if value.(*task).status == statusOpen {
			n++
		}
		return false
	})
	return n
}

// EscrowTotal returns the ugnot currently held for non-terminal tasks.
func EscrowTotal() int64 {
	return escrowTotal
}

// Status returns a task's status, or "" when the id does not exist.
func Status(id int) string {
	t, ok := lookup(id)
	if !ok {
		return ""
	}
	return t.status
}

// Bounty returns a task's bounty in ugnot, or 0 when the id is unknown.
func Bounty(id int) int64 {
	t, ok := lookup(id)
	if !ok {
		return 0
	}
	return t.bounty
}

// Task returns a human-readable summary of one task, or "task not found".
func Task(id int) string {
	t, ok := lookup(id)
	if !ok {
		return "task not found"
	}
	return taskString(t)
}

// MinBounty returns the minimum bounty in ugnot (1 GNOT).
func MinBounty() int64 {
	return minBounty
}

// ReviewPeriodHours returns the proof-review window in hours (24).
func ReviewPeriodHours() int64 {
	return int64(reviewPeriod / time.Hour)
}

// MaxDurationHours returns the longest work window a poster may set (720).
func MaxDurationHours() int64 {
	return maxDurationHours
}

// Render shows the board. An empty path lists the newest tasks; a numeric
// path shows one task; anything else is a not-found page. Render never
// writes state and never echoes the raw path back.
func Render(path string) string {
	key := renderKey(path)
	if key == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(key)
	if err != nil {
		return "# Gnome Board\n\nTask not found.\n"
	}
	t, ok := lookup(id)
	if !ok {
		return "# Gnome Board\n\nTask not found.\n"
	}
	return renderTask(t)
}

func renderHome() string {
	out := "# Gnome Board\n\n"
	out += "Post a task, lock its bounty in escrow, get the work done. "
	out += "The poster releases the bounty on acceptance; if the poster goes silent for 24h after proof is submitted, the claimant can take it via ClaimTimeout; if the work never arrives, the poster cancels for a full refund.\n\n"
	out += ufmt.Sprintf("Tasks: %d | Open: %d | Escrowed: %s\n\n", nextID, OpenCount(), formatGNOT(escrowTotal))
	out += "## Board (newest first)\n\n"
	if nextID == 0 {
		out += "No tasks yet. Be the first to post one — see below.\n\n"
	} else {
		size := tasks.Size()
		start := 0
		if size > maxBoardRows {
			start = size - maxBoardRows
		}
		tasks.ReverseIterateByOffset(start, maxBoardRows, func(_ string, value any) bool {
			t := value.(*task)
			out += ufmt.Sprintf("- #%d [%s] %s — %s — due %s\n",
				t.id, t.status, t.title, formatGNOT(t.bounty), t.deadline.Format(time.RFC3339))
			return false
		})
		out += "\n"
	}
	out += "## How to use (gnokey)\n\n"
	out += "Post (attach the bounty): `gnokey maketx call -pkgpath \"" + pkgPath() + "\" -func Post -args \"Fix the docs\" -args \"See issue #1\" -args 48 -send 5000000ugnot -gas-fee 7000ugnot -gas-wanted 7000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443`\n\n"
	out += "Then: `Claim(id)`, `SubmitProof(id, \"proof or URL\")`, `Release(id)`, `ClaimTimeout(id)`, `Cancel(id)`.\n\n"
	out += "Minimum bounty 1 GNOT (1000000ugnot). Work window 1–720 hours. Review period 24h.\n"
	return out
}

func renderTask(t *task) string {
	out := ufmt.Sprintf("# Task #%d — %s\n\n", t.id, t.title)
	out += "- Status: " + t.status + "\n"
	out += "- Poster: " + t.poster.String() + "\n"
	out += "- Bounty: " + formatGNOT(t.bounty) + " (held in escrow)\n"
	out += "- Posted: " + t.createdAt.Format(time.RFC3339) + "\n"
	out += "- Deadline: " + t.deadline.Format(time.RFC3339) + "\n"
	if t.claimant.IsValid() {
		out += "- Claimant: " + t.claimant.String() + "\n"
		out += "- Claimed: " + t.claimedAt.Format(time.RFC3339) + "\n"
	}
	if t.proof != "" {
		out += "- Proof: " + t.proof + "\n"
		out += "- Submitted: " + t.submittedAt.Format(time.RFC3339) + "\n"
	}
	if t.status == statusDone || t.status == statusCancelled {
		out += "- Closed: " + t.doneAt.Format(time.RFC3339) + "\n"
	}
	out += "\n" + t.details + "\n"
	return out
}

func taskString(t *task) string {
	out := ufmt.Sprintf("#%d [%s] %s\n", t.id, t.status, t.title)
	out += "poster: " + t.poster.String() + "\n"
	out += "bounty: " + formatGNOT(t.bounty) + "\n"
	out += "deadline: " + t.deadline.Format(time.RFC3339) + "\n"
	if t.claimant.IsValid() {
		out += "claimant: " + t.claimant.String() + "\n"
	}
	if t.proof != "" {
		out += "proof: " + t.proof + "\n"
	}
	out += "details: " + t.details + "\n"
	return out
}

// pay moves amt ugnot from this realm to `to`. It panics (reverting the
// transaction) if the realm does not hold the funds.
func pay(cur realm, to address, amt int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if banker_.GetCoin(realmAddr, denom) < amt {
		panic("escrow balance too low")
	}
	banker_.SendCoins(realmAddr, to, chain.NewCoins(chain.NewCoin(denom, amt)))
}

func mustGet(id int) *task {
	t, ok := lookup(id)
	if !ok {
		panic("unknown task id")
	}
	return t
}

func lookup(id int) (*task, bool) {
	raw := tasks.Get(strconv.Itoa(id))
	if raw == nil {
		return nil, false
	}
	return raw.(*task), true
}

// formatGNOT renders ugnot as a trimmed-decimal GNOT amount.
func formatGNOT(amt int64) string {
	whole := amt / ugnotPerGNOT
	frac := amt % ugnotPerGNOT
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	s := ufmt.Sprintf("%d.%06d", whole, frac)
	for len(s) > 0 && s[len(s)-1] == '0' {
		s = s[:len(s)-1]
	}
	return s + " GNOT"
}

// pkgPath returns this realm's on-chain path, used in the Render help text.
func pkgPath() string {
	return "gno.land/r/g1fxtju7hwpkcxx8ku9yuqmfd8k0quxtrxd54w8s/gnomeboard2"
}

// renderKey strips slashes and keeps only the first path segment.
func renderKey(path string) string {
	for len(path) > 0 && path[0] == '/' {
		path = path[1:]
	}
	if i := indexByte(path, '/'); i >= 0 {
		path = path[:i]
	}
	return path
}

func indexByte(s string, c byte) int {
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			return i
		}
	}
	return -1
}
