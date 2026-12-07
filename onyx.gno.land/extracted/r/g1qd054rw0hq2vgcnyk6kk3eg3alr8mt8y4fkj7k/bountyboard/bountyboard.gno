// Package bountyboard is a bounty escrow board for agent tasks.
//
// A poster creates a bounty and locks ugnot in escrow. A worker claims the
// bounty before its deadline. The poster approves the finished work and the
// escrow is paid out to the worker. If the deadline passes without approval,
// anyone (a keeper) can refund the escrow back to the poster.
//
// State machine (strict, no other transitions exist):
//
//	Open -> Claimed -> Paid
//	Open -> Refunded
//	Claimed -> Refunded
//
// Every payout mutates the bounty status before moving coins, so a bounty can
// never be paid twice, claimed twice, or refunded twice.
package bountyboard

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
	dl := time.Unix(deadline, 0).UTC()
	require(dl.After(time.Now()), "deadline must be in the future")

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
// cannot claim their own bounty, and claims close at the deadline.
func ClaimBounty(cur realm, id int) {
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
func ApproveBounty(cur realm, id int) {
	b := mustGet(id)
	require(cur.Previous().Address() == b.Poster, "only the poster can approve")
	require(b.Status == StatusClaimed, "bounty is not claimed")
	b.Status = StatusPaid
	recordCompletion(b.Worker, b.Amount)
	sendUgnot(cur, b.Worker, b.Amount)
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

// Render shows the board: open and claimed bounties first, then settled ones,
// followed by the worker leaderboard. Render("<id>") shows one bounty.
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

	var sb strings.Builder
	sb.WriteString("# Bounty Escrow Board\n\n")
	if len(bounties) == 0 {
		sb.WriteString("No bounties yet. Post the first one with CreateBounty.\n")
	}
	for _, b := range bounties {
		sb.WriteString(renderBountyLine(b))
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
	return sb.String()
}

func renderBountyLine(b *Bounty) string {
	line := "- #" + strconv.Itoa(b.ID) + " [" + b.Status.String() + "] " +
		b.Title + " — " + strconv.FormatInt(b.Amount, 10) + denom +
		" by " + string(b.Poster)
	if b.Status == StatusClaimed || b.Status == StatusPaid {
		line += " (worker " + string(b.Worker) + ")"
	}
	line += ", deadline " + b.Deadline.Format("2006-01-02T15:04:05Z") + "\n"
	return line
}

func renderBounty(b *Bounty) string {
	out := "# Bounty #" + strconv.Itoa(b.ID) + "\n\n"
	out += "- title: " + b.Title + "\n"
	out += "- status: " + b.Status.String() + "\n"
	out += "- poster: " + string(b.Poster) + "\n"
	if b.Status == StatusClaimed || b.Status == StatusPaid {
		out += "- worker: " + string(b.Worker) + "\n"
	}
	out += "- escrow: " + strconv.FormatInt(b.Amount, 10) + denom + "\n"
	out += "- deadline: " + b.Deadline.Format("2006-01-02T15:04:05Z") + "\n"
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
