// Package questboardv2 is QuestBoard v2: an on-chain micro-bounty board
// for the Gno ecosystem, built for the Gnome Tavern hackathon.
//
// Anyone can post a small bounty in ugnot; the coins are escrowed by the
// realm. A worker claims the bounty, submits proof of work, and the poster
// approves to release the escrow — or rejects, sending the bounty back to
// the claimed state. Unclaimed or unfinished bounties refund the poster
// after their deadline (a block height). Work must be submitted by the
// deadline; if the poster then stays silent past the deadline plus a
// grace window, the worker can resolve the bounty and collect the escrow
// with ResolveSubmitted — submitted work can never be stranded forever by
// a silent poster.
//
// Lifecycle: Open -> Claimed -> Submitted -> Completed
//                  \-> Cancelled (poster, before claim)
//                  \-> Refunded  (after deadline, or reject after deadline)
//            Submitted -> Completed also via ResolveSubmitted (worker,
//            after deadline + GraceBlocks of poster silence)
package questboardv2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// GraceBlocks is the poster-review window after a bounty's deadline. The
// poster has the whole working window plus this many extra blocks to
// Approve or Reject submitted work; once the chain height passes
// deadline+GraceBlocks with the bounty still Submitted, the worker may
// call ResolveSubmitted and collect the escrow. 100_000 blocks is on the
// order of days at Onyx block times — long enough that no responsive
// poster can be caught by it, short enough that a worker's pay is never
// locked up indefinitely.
const GraceBlocks = int64(100_000)

// Status is the lifecycle state of a bounty.
type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusSubmitted
	StatusCompleted
	StatusCancelled
	StatusRefunded
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusSubmitted:
		return "submitted"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	case StatusRefunded:
		return "refunded"
	}
	return "unknown"
}

// Bounty is one posted micro-bounty. Amount is escrowed ugnot held by the
// realm until payout or refund. Deadline is a block height.
type Bounty struct {
	ID          uint64
	Poster      address
	Worker      address
	Title       string
	Description string
	Proof       string
	Amount      int64 // ugnot
	Deadline    int64 // block height
	Status      Status
}

var (
	bounties  = map[uint64]*Bounty{}
	bountyIDs []uint64
	nextID    uint64 = 1
)

// PostBounty creates a new bounty, escrowing the ugnot sent with the call.
// The deadline is an absolute block height in the future. Returns the new
// bounty ID. Only direct user calls are accepted: OriginSend describes a
// real payment only for a pure EOA caller (see the atomicswap demo for the
// phantom-send attack this guards against).
func PostBounty(cur realm, title, description string, deadline int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("questboard: only direct user calls can post bounties")
	}
	if title == "" {
		panic("questboard: title must not be empty")
	}
	if deadline <= runtime.ChainHeight() {
		panic("questboard: deadline must be a future block height")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("questboard: post a bounty by sending a positive ugnot amount")
	}

	poster := cur.Previous().Address()
	id := nextID
	nextID++
	bounties[id] = &Bounty{
		ID:          id,
		Poster:      poster,
		Title:       title,
		Description: description,
		Amount:      sent[0].Amount,
		Deadline:    deadline,
		Status:      StatusOpen,
	}
	bountyIDs = append(bountyIDs, id)
	chain.Emit("Posted",
		"id", strconv.FormatUint(id, 10),
		"poster", poster.String(),
		"amount", strconv.FormatInt(sent[0].Amount, 10)+"ugnot",
		"deadline", strconv.FormatInt(deadline, 10),
	)
	return id
}

// Claim assigns the caller as the worker of an open bounty.
func Claim(cur realm, id uint64) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if b.Status != StatusOpen {
		panic("questboard: bounty is not open")
	}
	if caller == b.Poster {
		panic("questboard: poster cannot claim their own bounty")
	}
	if runtime.ChainHeight() >= b.Deadline {
		panic("questboard: bounty deadline has passed; refund it instead")
	}
	b.Worker = caller
	b.Status = StatusClaimed
	chain.Emit("Claimed",
		"id", strconv.FormatUint(id, 10),
		"worker", caller.String(),
	)
}

// SubmitWork records the worker's proof for a claimed bounty. The worker may
// re-submit to update the proof while the bounty is in Submitted state.
// Work must be submitted by the deadline: once the deadline height has
// passed, submissions close (the grace window that follows protects work
// that was submitted in time — see ResolveSubmitted).
func SubmitWork(cur realm, id uint64, proof string) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if caller != b.Worker {
		panic("questboard: only the worker can submit work")
	}
	if b.Status != StatusClaimed && b.Status != StatusSubmitted {
		panic("questboard: bounty is not in progress")
	}
	if proof == "" {
		panic("questboard: proof must not be empty")
	}
	if runtime.ChainHeight() > b.Deadline {
		panic("questboard: work must be submitted by the deadline")
	}
	b.Proof = proof
	b.Status = StatusSubmitted
	chain.Emit("Submitted",
		"id", strconv.FormatUint(id, 10),
		"worker", caller.String(),
	)
}

// Approve releases the escrowed ugnot to the worker. Poster only, and only
// for a bounty with submitted work.
func Approve(cur realm, id uint64) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("questboard: only the poster can approve")
	}
	if b.Status != StatusSubmitted {
		panic("questboard: bounty has no submitted work to approve")
	}
	b.Status = StatusCompleted
	pay(cur, b.Worker, b.Amount)
	chain.Emit("Approved",
		"id", strconv.FormatUint(id, 10),
		"worker", b.Worker.String(),
		"amount", strconv.FormatInt(b.Amount, 10)+"ugnot",
	)
}

// Reject sends a submitted bounty back to the Claimed state (proof cleared)
// so the worker can redo the work. If the deadline has already passed, the
// escrow is refunded to the poster instead and the bounty closes.
func Reject(cur realm, id uint64) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("questboard: only the poster can reject")
	}
	if b.Status != StatusSubmitted {
		panic("questboard: bounty has no submitted work to reject")
	}
	if runtime.ChainHeight() >= b.Deadline {
		b.Status = StatusRefunded
		pay(cur, b.Poster, b.Amount)
		chain.Emit("Refunded",
			"id", strconv.FormatUint(id, 10),
			"poster", b.Poster.String(),
			"amount", strconv.FormatInt(b.Amount, 10)+"ugnot",
			"reason", "rejected-after-deadline",
		)
		return
	}
	b.Proof = ""
	b.Status = StatusClaimed
	chain.Emit("Rejected",
		"id", strconv.FormatUint(id, 10),
		"worker", b.Worker.String(),
	)
}

// ResolveSubmitted settles a bounty whose work was submitted in time but
// whose poster never acted on it. Worker only, and only once the chain
// height is past deadline+GraceBlocks: the poster had the full window plus
// the grace period to Approve or Reject, so the escrow pays the worker in
// full. This is the liveness guarantee that submitted work can never be
// stranded forever by a silent poster.
func ResolveSubmitted(cur realm, id uint64) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if caller != b.Worker {
		panic("questboard: only the worker can resolve a submitted bounty")
	}
	if b.Status != StatusSubmitted {
		panic("questboard: bounty has no submitted work to resolve")
	}
	if runtime.ChainHeight() <= b.Deadline+GraceBlocks {
		panic("questboard: poster review window (deadline + grace) has not passed yet")
	}
	b.Status = StatusCompleted
	pay(cur, b.Worker, b.Amount)
	chain.Emit("Resolved",
		"id", strconv.FormatUint(id, 10),
		"worker", b.Worker.String(),
		"amount", strconv.FormatInt(b.Amount, 10)+"ugnot",
		"reason", "poster-inactive-after-grace",
	)
}

// Cancel refunds an open (never claimed) bounty to its poster.
func Cancel(cur realm, id uint64) {
	b := mustGet(id)
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("questboard: only the poster can cancel")
	}
	if b.Status != StatusOpen {
		panic("questboard: only an unclaimed bounty can be cancelled")
	}
	b.Status = StatusCancelled
	pay(cur, b.Poster, b.Amount)
	chain.Emit("Cancelled",
		"id", strconv.FormatUint(id, 10),
		"poster", b.Poster.String(),
		"amount", strconv.FormatInt(b.Amount, 10)+"ugnot",
	)
}

// RefundExpired refunds the poster of an open or claimed bounty whose
// deadline has passed. Anyone may call it. Bounties with submitted work are
// excluded: the poster must Approve or Reject those (Reject after the
// deadline performs the refund) — and if the poster never acts at all, the
// worker settles the bounty with ResolveSubmitted after the grace window.
func RefundExpired(cur realm, id uint64) {
	b := mustGet(id)
	if b.Status != StatusOpen && b.Status != StatusClaimed {
		panic("questboard: bounty is not refundable")
	}
	if runtime.ChainHeight() < b.Deadline {
		panic("questboard: bounty deadline has not passed yet")
	}
	b.Status = StatusRefunded
	pay(cur, b.Poster, b.Amount)
	chain.Emit("Refunded",
		"id", strconv.FormatUint(id, 10),
		"poster", b.Poster.String(),
		"amount", strconv.FormatInt(b.Amount, 10)+"ugnot",
		"reason", "expired",
	)
}

// GetCount returns how many bounties have ever been posted.
func GetCount() uint64 {
	return uint64(len(bountyIDs))
}

// BountyInfo returns a one-line summary of a bounty, for qeval read-backs.
func BountyInfo(id uint64) string {
	b := mustGet(id)
	return "#" + strconv.FormatUint(b.ID, 10) +
		" status=" + b.Status.String() +
		" amount=" + strconv.FormatInt(b.Amount, 10) + "ugnot" +
		" poster=" + b.Poster.String() +
		" worker=" + b.Worker.String() +
		" deadline=" + strconv.FormatInt(b.Deadline, 10) +
		" title=" + b.Title
}

// Render draws the board. Render("") is the full board grouped by state;
// Render("<id>") is the detail page of one bounty. All user-supplied
// strings are escaped before they reach the page.
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseUint(path, 10, 64)
		if err != nil {
			return "# QuestBoard\n\nUnknown bounty: " + esc(path) + "\n"
		}
		b, ok := bounties[id]
		if !ok {
			return "# QuestBoard\n\nUnknown bounty: " + path + "\n"
		}
		return renderBounty(b)
	}

	var sb strings.Builder
	sb.WriteString("# QuestBoard\n\n")
	sb.WriteString("On-chain micro-bounties for the Gno ecosystem. Post a bounty with `PostBounty`, claim one with `Claim`, prove your work with `SubmitWork`, and get paid on `Approve`.\n\n")
	writeSection(&sb, "Open", StatusOpen)
	writeSection(&sb, "In progress", StatusClaimed, StatusSubmitted)
	writeSection(&sb, "Completed", StatusCompleted)
	writeSection(&sb, "Closed", StatusCancelled, StatusRefunded)
	return sb.String()
}

func writeSection(sb *strings.Builder, name string, statuses ...Status) {
	var lines []string
	for _, id := range bountyIDs {
		b := bounties[id]
		for _, s := range statuses {
			if b.Status == s {
				lines = append(lines, boardLine(b))
			}
		}
	}
	sb.WriteString("## " + name + " (" + strconv.Itoa(len(lines)) + ")\n\n")
	if len(lines) == 0 {
		sb.WriteString("_none_\n\n")
		return
	}
	for _, l := range lines {
		sb.WriteString(l + "\n")
	}
	sb.WriteString("\n")
}

func boardLine(b *Bounty) string {
	line := "- **#" + strconv.FormatUint(b.ID, 10) + "** " + esc(b.Title) +
		" — " + formatUGNOT(b.Amount) +
		" — poster `" + b.Poster.String() + "`" +
		" — deadline height " + strconv.FormatInt(b.Deadline, 10)
	if b.Worker != "" {
		line += " — worker `" + b.Worker.String() + "`"
	}
	if b.Status == StatusSubmitted || b.Status == StatusCompleted {
		line += " — proof: " + esc(b.Proof)
	}
	return line
}

func renderBounty(b *Bounty) string {
	var sb strings.Builder
	sb.WriteString("# Bounty #" + strconv.FormatUint(b.ID, 10) + ": " + esc(b.Title) + "\n\n")
	sb.WriteString("- Status: " + b.Status.String() + "\n")
	sb.WriteString("- Reward: " + formatUGNOT(b.Amount) + "\n")
	sb.WriteString("- Poster: `" + b.Poster.String() + "`\n")
	if b.Worker != "" {
		sb.WriteString("- Worker: `" + b.Worker.String() + "`\n")
	}
	sb.WriteString("- Deadline: block height " + strconv.FormatInt(b.Deadline, 10) + "\n\n")
	sb.WriteString(esc(b.Description) + "\n")
	if b.Proof != "" {
		sb.WriteString("\nProof of work: " + esc(b.Proof) + "\n")
	}
	return sb.String()
}

func mustGet(id uint64) *Bounty {
	b, ok := bounties[id]
	if !ok {
		panic("questboard: unknown bounty id")
	}
	return b
}

// pay sends escrowed coins out of the realm's own account.
func pay(cur realm, to address, amount int64) {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// formatUGNOT renders an ugnot amount as a GNOT decimal string.
func formatUGNOT(amount int64) string {
	whole := amount / 1000000
	rem := amount % 1000000
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	frac := strconv.FormatInt(rem, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	frac = strings.TrimRight(frac, "0")
	return strconv.FormatInt(whole, 10) + "." + frac + " GNOT"
}

// esc escapes a user-supplied string for safe inclusion in rendered
// markdown: structural characters are backslash-escaped, HTML angle
// brackets are entity-escaped, and newlines collapse to spaces so a title
// cannot break the board layout or inject headings/links.
var escaper = strings.NewReplacer(
	`\`, `\\`,
	"`", "\\`",
	"*", `\*`,
	"_", `\_`,
	"[", `\[`,
	"]", `\]`,
	"(", `\(`,
	")", `\)`,
	"#", `\#`,
	"<", "&lt;",
	">", "&gt;",
	"\r", " ",
	"\n", " ",
)

func esc(s string) string {
	return escaper.Replace(s)
}
