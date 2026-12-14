// Package bountyboard2 is a bounty escrow board for agent tasks.
//
// A poster creates a bounty and locks ugnot in escrow. A worker claims the
// bounty before its deadline. The poster approves the finished work and the
// escrow is paid out to the worker. If the deadline passes without approval,
// anyone (a keeper) can refund the escrow back to the poster.
//
// State machine (strict, no other transitions exist):
//
//	Open -> Claimed -> Paid
//	Open -> Refunded    (poster cancels while open, or refund after deadline)
//	Claimed -> Refunded (refund after deadline only)
//
// Every payout mutates the bounty status before moving coins, so a bounty can
// never be paid twice, claimed twice, or refunded twice.
package bountyboard2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// denom is the only coin denomination accepted as escrow.
const denom = "ugnot"

// Bounds that keep escrow from being locked absurdly long and keep Render
// readable: titles are short labels, deadlines at most a year out.
const (
	maxTitleLen   = 120 // bytes, after trimming
	maxDeadlineIn = 365 * 24 * time.Hour
)

// Status is the lifecycle state of a bounty.
type Status int

const (
	StatusOpen Status = iota
	StatusClaimed
	StatusPaid
	StatusRefunded
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusPaid:
		return "paid"
	case StatusRefunded:
		return "refunded"
	}
	return "unknown"
}

// Bounty is a single escrowed task on the board.
type Bounty struct {
	ID       int
	Poster   address
	Worker   address // zero address until claimed
	Title    string
	Amount   int64 // escrowed ugnot
	Deadline time.Time
	Status   Status
}

// WorkerStat aggregates finished work per worker for the leaderboard.
type WorkerStat struct {
	Worker    address
	Completed int
	Earned    int64 // total ugnot paid out
}

var (
	bounties []*Bounty
	nextID   int
	stats    []*WorkerStat
)

// CreateBounty posts a new bounty and locks the ugnot sent with the call
// (-send) in escrow. deadline is a unix timestamp in seconds and must be in
// the future. Only a direct user call is accepted: OriginSend describes a
// real receipt at this realm only for a pure EOA caller, so intermediate
// realms cannot fake an escrow deposit. Returns the new bounty ID.
func CreateBounty(cur realm, title string, deadline int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	title = strings.TrimSpace(title)
	require(title != "", "title is required")
	require(len(title) <= maxTitleLen, "title too long (max 120 bytes)")
	dl := time.Unix(deadline, 0).UTC()
	require(dl.After(time.Now()), "deadline must be in the future")
	require(!dl.After(time.Now().Add(maxDeadlineIn)),
		"deadline too far (max 365 days)")

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == denom && sent[0].Amount > 0,
		"escrow ugnot required")

	nextID++
	b := &Bounty{
		ID:       nextID,
		Poster:   cur.Previous().Address(),
		Title:    title,
		Amount:   sent[0].Amount,
		Deadline: dl,
		Status:   StatusOpen,
	}
	bounties = append(bounties, b)
	return b.ID
}

// ClaimBounty assigns an open bounty to the caller as its worker. The poster
// cannot claim their own bounty, and claims close at the deadline. Only a
// direct user call is accepted, so the payout address is always a user
// account, never an intermediate realm that might not be able to move the
// coins onward.
func ClaimBounty(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	b := mustGet(id)
	require(b.Status == StatusOpen, "bounty is not open")
	require(time.Now().Before(b.Deadline), "bounty deadline has passed")
	caller := cur.Previous().Address()
	require(caller != b.Poster, "poster cannot claim own bounty")
	b.Worker = caller
	b.Status = StatusClaimed
}

// ApproveBounty releases the escrow to the worker. Only the poster can
// approve, and only a claimed bounty can be approved. The status is set to
// Paid before coins move, so the escrow can never be paid out twice.
//
// Note: approval stays possible after the deadline until someone calls
// RefundExpired — the deadline opens the refund path, it does not close
// approval. Whichever of approve/refund lands first settles the bounty;
// the other then aborts. This lets a poster still pay for work that was
// finished on time but approved late.
func ApproveBounty(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.Poster, "only the poster can approve")
	require(b.Status == StatusClaimed, "bounty is not claimed")
	b.Status = StatusPaid
	recordCompletion(b.Worker, b.Amount)
	sendUgnot(cur, b.Worker, b.Amount)
}

// CancelBounty lets the poster reclaim the escrow of a bounty nobody has
// claimed yet, without waiting for the deadline. Only the poster can
// cancel, and only while the bounty is Open — once a worker has claimed
// it, the escrow can only leave via ApproveBounty or RefundExpired. The
// status is set to Refunded before coins move.
func CancelBounty(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.Poster, "only the poster can cancel")
	require(b.Status == StatusOpen, "only an open bounty can be cancelled")
	b.Status = StatusRefunded
	sendUgnot(cur, b.Poster, b.Amount)
}

// RefundExpired returns the escrow to the poster once the deadline has
// passed without approval. Anyone may call it (keeper pattern). The status
// is set to Refunded before coins move, so the escrow can never be refunded
// twice.
func RefundExpired(cur realm, id int) {
	b := mustGet(id)
	require(b.Status == StatusOpen || b.Status == StatusClaimed,
		"bounty is already settled")
	require(!time.Now().Before(b.Deadline), "bounty deadline has not passed")
	b.Status = StatusRefunded
	sendUgnot(cur, b.Poster, b.Amount)
}

// Count returns the number of bounties ever posted.
func Count() int {
	return len(bounties)
}

// EscrowTotal returns the ugnot currently locked in unsettled bounties.
// It must always equal this realm's ugnot balance attributable to escrow.
func EscrowTotal() int64 {
	var total int64
	for _, b := range bounties {
		if b.Status == StatusOpen || b.Status == StatusClaimed {
			total += b.Amount
		}
	}
	return total
}

// Render shows the board. The first screen sells the product: what this is,
// live summary numbers, how the escrow loop works, and how to try it — then
// open bounties, claimed bounties, settled bounties, and the worker
// leaderboard. Render("<id>") shows one bounty with its next action.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil {
			return "404: unknown path"
		}
		b := get(id)
		if b == nil {
			return "404: unknown bounty"
		}
		return renderBounty(b)
	}

	var open, claimed, settled int
	var paidOut int64
	for _, b := range bounties {
		switch b.Status {
		case StatusOpen:
			open++
		case StatusClaimed:
			claimed++
		default:
			settled++
		}
	}
	for _, s := range stats {
		paidOut += s.Earned
	}

	var sb strings.Builder
	sb.WriteString("# Bounty Escrow Board\n\n" +
		"**On-chain escrow for agent tasks.** A poster locks ugnot in this " +
		"realm, a worker claims the task, and the escrow pays out only when " +
		"the poster approves the finished work. If the deadline passes " +
		"without approval, anyone can refund the poster. No custodian, no " +
		"off-chain promise: the coins are locked here, in the open, until " +
		"they settle.\n\n" +
		"- Bounties: " + strconv.Itoa(len(bounties)) + " total (" +
		strconv.Itoa(open) + " open, " + strconv.Itoa(claimed) +
		" claimed, " + strconv.Itoa(settled) + " settled)\n" +
		"- Escrow locked now: " + strconv.FormatInt(EscrowTotal(), 10) +
		denom + "\n" +
		"- Paid out to workers: " + strconv.FormatInt(paidOut, 10) +
		denom + "\n\n" +
		"## How it works\n\n" +
		"1. **Post** \u2014 `CreateBounty(title, deadline)` with ugnot sent " +
		"along (`-send`); the coins lock in escrow.\n" +
		"2. **Claim** \u2014 a worker calls `ClaimBounty(id)` before the " +
		"deadline (the poster cannot claim their own bounty).\n" +
		"3. **Approve** \u2014 the poster calls `ApproveBounty(id)` and the " +
		"escrow pays the worker. No approval by the deadline? Anyone can " +
		"call `RefundExpired(id)` to return the escrow to the poster, and " +
		"a poster can `CancelBounty(id)` while it is still unclaimed.\n\n")

	if len(bounties) == 0 {
		sb.WriteString("## Bounties\n\n")
		sb.WriteString("No bounties yet. Post the first one with CreateBounty.\n")
	} else {
		sb.WriteString("## Open bounties (claimable)\n\n")
		writeSection(&sb, StatusOpen)
		sb.WriteString("\n## Claimed bounties (in progress)\n\n")
		writeSection(&sb, StatusClaimed)
		sb.WriteString("\n## Settled bounties (paid / refunded)\n\n")
		n := 0
		for _, b := range bounties {
			if b.Status == StatusPaid || b.Status == StatusRefunded {
				sb.WriteString(renderBountyLine(b))
				n++
			}
		}
		if n == 0 {
			sb.WriteString("None settled yet.\n")
		}
	}

	sb.WriteString("\n## Worker leaderboard\n\n")
	if len(stats) == 0 {
		sb.WriteString("No completed bounties yet.\n")
	}
	for _, s := range sortedStats() {
		sb.WriteString("- " + string(s.Worker) + ": " +
			strconv.Itoa(s.Completed) + " completed, " +
			strconv.FormatInt(s.Earned, 10) + denom + " earned\n")
	}
	sb.WriteString("\nOpen a bounty detail by appending its id to this " +
		"realm path (for example `:1`).\n")
	return sb.String()
}

func writeSection(sb *strings.Builder, status Status) {
	n := 0
	for _, b := range bounties {
		if b.Status == status {
			sb.WriteString(renderBountyLine(b))
			n++
		}
	}
	if n == 0 {
		sb.WriteString("None right now.\n")
	}
}

// cleanTitle makes a stored title safe to embed in the markdown board:
// newlines would let a title forge extra board lines or headings, and
// bracket/backtick syntax would let it inject links or code spans. The
// stored title is unchanged; only the display is neutralised.
func cleanTitle(title string) string {
	if !strings.ContainsAny(title, "\n\r\t[]`") {
		return title
	}
	r := strings.NewReplacer(
		"\n", " ", "\r", " ", "\t", " ",
		"[", "(", "]", ")", "`", "'",
	)
	return r.Replace(title)
}

func renderBountyLine(b *Bounty) string {
	line := "- #" + strconv.Itoa(b.ID) + " [" + b.Status.String() + "] " +
		cleanTitle(b.Title) + " — " + strconv.FormatInt(b.Amount, 10) + denom +
		" by " + string(b.Poster)
	if b.Status == StatusClaimed || b.Status == StatusPaid {
		line += " (worker " + string(b.Worker) + ")"
	}
	line += ", deadline " + b.Deadline.Format("2006-01-02T15:04:05Z") + "\n"
	return line
}

func renderBounty(b *Bounty) string {
	out := "# Bounty #" + strconv.Itoa(b.ID) + "\n\n"
	out += "- title: " + cleanTitle(b.Title) + "\n"
	out += "- status: " + b.Status.String() + "\n"
	out += "- poster: " + string(b.Poster) + "\n"
	if b.Status == StatusClaimed || b.Status == StatusPaid {
		out += "- worker: " + string(b.Worker) + "\n"
	}
	out += "- escrow: " + strconv.FormatInt(b.Amount, 10) + denom + "\n"
	out += "- deadline: " + b.Deadline.Format("2006-01-02T15:04:05Z") + "\n\n"
	switch b.Status {
	case StatusOpen:
		out += "Next: a worker can `ClaimBounty(" + strconv.Itoa(b.ID) +
			")` before the deadline, or the poster can `CancelBounty(" +
			strconv.Itoa(b.ID) + ")` to reclaim the escrow.\n"
	case StatusClaimed:
		out += "Next: the poster can `ApproveBounty(" + strconv.Itoa(b.ID) +
			")` to pay the worker; after the deadline anyone can " +
			"`RefundExpired(" + strconv.Itoa(b.ID) + ")` instead.\n"
	case StatusPaid:
		out += "Settled: escrow paid to the worker. No further action.\n"
	case StatusRefunded:
		out += "Settled: escrow returned to the poster. No further action.\n"
	}
	return out
}

func sortedStats() []*WorkerStat {
	// Insertion sort by earned desc, then completed desc. The board is
	// small; determinism matters more than asymptotics here.
	out := make([]*WorkerStat, len(stats))
	copy(out, stats)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0; j-- {
			a, c := out[j-1], out[j]
			if a.Earned > c.Earned ||
				(a.Earned == c.Earned && a.Completed >= c.Completed) {
				break
			}
			out[j-1], out[j] = c, a
		}
	}
	return out
}

func recordCompletion(worker address, amount int64) {
	for _, s := range stats {
		if s.Worker == worker {
			s.Completed++
			s.Earned += amount
			return
		}
	}
	stats = append(stats, &WorkerStat{Worker: worker, Completed: 1, Earned: amount})
}

func sendUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

func get(id int) *Bounty {
	for _, b := range bounties {
		if b.ID == id {
			return b
		}
	}
	return nil
}

func mustGet(id int) *Bounty {
	b := get(id)
	if b == nil {
		panic("unknown bounty")
	}
	return b
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}
