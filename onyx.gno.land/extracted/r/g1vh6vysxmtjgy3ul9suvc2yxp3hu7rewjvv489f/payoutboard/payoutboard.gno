// Package payoutboard is Tavern Payout Board: an escrow job board realm
// for Gno.land, built for the Gnome Tavern Hackathon.
//
// A poster locks ugnot in escrow when posting a job. A worker claims the
// job, submits proof of work, and the poster releases the escrow to the
// worker. If nobody completes the job before the deadline, the poster can
// refund the escrow. Every state transition is on-chain; the realm never
// releases funds except to the recorded worker (release) or back to the
// recorded poster (refund after deadline).
package payoutboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

type status int

const (
	statusOpen status = iota
	statusClaimed
	statusSubmitted
	statusPaid
	statusRefunded
)

func (s status) String() string {
	switch s {
	case statusOpen:
		return "open"
	case statusClaimed:
		return "claimed"
	case statusSubmitted:
		return "submitted"
	case statusPaid:
		return "paid"
	case statusRefunded:
		return "refunded"
	}
	return "unknown"
}

type job struct {
	id       int
	poster   address
	worker   address
	title    string
	details  string
	proof    string
	amount   int64 // ugnot locked in escrow
	deadline time.Time
	state    status
}

var (
	jobs    avl.Tree // id string -> *job
	counter int
	paidOut int64 // total ugnot released to workers
)

// PostJob posts a job and locks the sent ugnot in escrow.
// Only direct user calls are accepted: OriginSend describes a real receipt
// only when the caller is a pure EOA (maketx call -send <amount>ugnot).
// durationHours is how long the job stays open before a refund is allowed.
func PostJob(cur realm, title, details string, durationHours int) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 chars")
	}
	if len(details) > 1000 {
		panic("details too long (max 1000 chars)")
	}
	if durationHours < 1 || durationHours > 24*90 {
		panic("duration must be 1 hour to 90 days")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("send exactly one ugnot amount as escrow")
	}
	counter++
	j := &job{
		id:       counter,
		poster:   cur.Previous().Address(),
		title:    title,
		details:  details,
		amount:   sent[0].Amount,
		deadline: time.Now().Add(time.Duration(durationHours) * time.Hour),
		state:    statusOpen,
	}
	jobs.Set(strconv.Itoa(j.id), j)
	return j.id
}

// ClaimJob lets a worker claim an open job. The poster cannot claim own job.
func ClaimJob(cur realm, id int) {
	j := mustGet(id)
	caller := cur.Previous().Address()
	if j.state != statusOpen {
		panic("job is not open")
	}
	if caller == j.poster {
		panic("poster cannot claim own job")
	}
	if time.Now().After(j.deadline) {
		panic("job deadline passed")
	}
	j.worker = caller
	j.state = statusClaimed
}

// SubmitProof records proof of work (URL or text) from the claimed worker.
func SubmitProof(cur realm, id int, proof string) {
	j := mustGet(id)
	if j.state != statusClaimed {
		panic("job is not claimed")
	}
	if cur.Previous().Address() != j.worker {
		panic("only the worker can submit proof")
	}
	if proof == "" || len(proof) > 500 {
		panic("proof must be 1-500 chars")
	}
	j.proof = proof
	j.state = statusSubmitted
}

// ReleasePay releases the escrow to the worker. Only the poster, and only
// after proof was submitted. This is the payout moment the board exists for:
// funds were locked before work started, so the worker never works on trust.
func ReleasePay(cur realm, id int) {
	j := mustGet(id)
	if cur.Previous().Address() != j.poster {
		panic("only the poster can release pay")
	}
	if j.state != statusSubmitted {
		panic("proof not submitted yet")
	}
	j.state = statusPaid
	paidOut += j.amount
	send(cur, j.worker, j.amount)
}

// Refund returns the escrow to the poster after the deadline if the job was
// never paid. A submitted job can still be refunded after deadline+7d grace
// so a poster cannot lock a worker's pay forever by going silent, and a
// worker cannot block a refund forever either.
func Refund(cur realm, id int) {
	j := mustGet(id)
	if cur.Previous().Address() != j.poster {
		panic("only the poster can refund")
	}
	switch j.state {
	case statusOpen, statusClaimed:
		if time.Now().Before(j.deadline) {
			panic("deadline not reached")
		}
	case statusSubmitted:
		if time.Now().Before(j.deadline.Add(7 * 24 * time.Hour)) {
			panic("submitted job: refund opens 7 days after deadline")
		}
	default:
		panic("job already settled")
	}
	j.state = statusRefunded
	send(cur, j.poster, j.amount)
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func mustGet(id int) *job {
	v := jobs.Get(strconv.Itoa(id))
	if v == nil {
		panic("unknown job ID")
	}
	return v.(*job)
}

// Stats returns board counters for clients and the demo.
func Stats() (total int, paidUgnot int64) {
	return counter, paidOut
}

// Render shows the board (path "") or one job (path = id).
func Render(path string) string {
	if path != "" {
		v := jobs.Get(path)
		if v == nil {
			return "# 404\n\nUnknown job ID."
		}
		return renderJob(v.(*job))
	}
	out := "# Tavern Payout Board\n\n"
	out += "Escrow job board on Gno.land: posters lock ugnot before work starts, "
	out += "workers claim, submit proof, and get paid from escrow. "
	out += "No trust-me payouts.\n\n"
	out += ufmt.Sprintf("Jobs posted: %d · Total paid out: %dugnot\n\n", counter, paidOut)
	if counter == 0 {
		out += "No jobs yet. Post the first one with `PostJob` and `-send <amount>ugnot`.\n"
		return out
	}
	out += "| ID | Title | Escrow | Status | Deadline (UTC) |\n|---|---|---|---|---|\n"
	max := 20
	start := counter - max
	if start < 0 {
		start = 0
	}
	for id := counter; id > start; id-- {
		j := mustGet(id)
		out += ufmt.Sprintf("| %d | %s | %dugnot | %s | %s |\n",
			j.id, sanitize.InlineText(j.title), j.amount, j.state,
			j.deadline.Format("2006-01-02 15:04"))
	}
	return out
}

func renderJob(j *job) string {
	out := ufmt.Sprintf("# Job #%d: %s\n\n", j.id, sanitize.InlineText(j.title))
	out += ufmt.Sprintf("- Status: **%s**\n", j.state)
	out += ufmt.Sprintf("- Escrow: %dugnot\n", j.amount)
	out += ufmt.Sprintf("- Poster: `%s`\n", j.poster)
	if j.worker != "" {
		out += ufmt.Sprintf("- Worker: `%s`\n", j.worker)
	}
	out += ufmt.Sprintf("- Deadline (UTC): %s\n\n", j.deadline.Format("2006-01-02 15:04"))
	if j.details != "" {
		out += "## Details\n\n" + sanitize.InlineText(j.details) + "\n\n"
	}
	if j.proof != "" {
		out += "## Proof of work\n\n" + sanitize.InlineText(j.proof) + "\n"
	}
	return out
}
