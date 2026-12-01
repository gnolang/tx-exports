// Package tavernboard is a Gno.land realm: an on-chain task board with
// escrowed GNOT rewards.
//
// Anyone can post a task and lock a GNOT reward in the realm. Anyone can
// claim an open task, submit proof of completion, and get paid
// automatically once the poster approves. The poster can cancel an
// unclaimed task and get the reward refunded. The realm itself holds the
// money; the rules are the code.
//
// Deployed on the Onyx testnet as gno.land/r/g1ndysz3hlqqdjmfd4hjjtsazet54rsmfvdeq8m5/tavernboard.
package tavernboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Status values for a task.
const (
	StatusOpen      = "open"
	StatusClaimed   = "claimed"
	StatusSubmitted = "submitted"
	StatusDone      = "done"
	StatusCancelled = "cancelled"
)

// MinRewardUgnot is the smallest reward a task can carry (0.1 GNOT).
const MinRewardUgnot = 100000

// Task is one board entry. Reward is held in escrow by the realm until
// the task is approved (paid to Claimant) or cancelled (refunded to Poster).
type Task struct {
	ID          int
	Title       string
	Description string
	Reward      int64 // in ugnot
	Poster      address
	Claimant    address
	Proof       string
	Status      string
}

var tasks []Task
var nextID int

// PostTask creates a task and locks the reward in the realm. The caller
// must send at least reward ugnot with the call; any excess is refunded.
func PostTask(cur realm, title string, description string, reward int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if title == "" {
		panic("title must not be empty")
	}
	if reward < MinRewardUgnot {
		panic("reward below minimum")
	}
	sent := unsafe.OriginSend()
	sentUgnot := int64(0)
	for _, c := range sent {
		if c.Denom == "ugnot" {
			sentUgnot += c.Amount
		}
	}
	if sentUgnot < reward {
		panic("sent coins below reward")
	}
	caller := cur.Previous().Address()
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	// Refund any excess over the reward.
	if excess := sentUgnot - reward; excess > 0 {
		banker_.SendCoins(realmAddr, caller, chain.Coins{chain.NewCoin("ugnot", excess)})
	}
	id := nextID
	nextID++
	tasks = append(tasks, Task{
		ID:          id,
		Title:       title,
		Description: description,
		Reward:      reward,
		Poster:      caller,
		Status:      StatusOpen,
	})
	return id
}

// ClaimTask marks an open task as claimed by the caller.
func ClaimTask(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	t := getTask(id)
	if t.Status != StatusOpen {
		panic("task is not open")
	}
	t.Claimant = cur.Previous().Address()
	t.Status = StatusClaimed
	tasks[id] = *t
}

// SubmitProof records the claimant's proof of completion.
func SubmitProof(cur realm, id int, proof string) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if proof == "" {
		panic("proof must not be empty")
	}
	t := getTask(id)
	if t.Status != StatusClaimed {
		panic("task is not claimed")
	}
	if t.Claimant != cur.Previous().Address() {
		panic("only the claimant can submit proof")
	}
	t.Proof = proof
	t.Status = StatusSubmitted
	tasks[id] = *t
}

// Approve releases the escrowed reward to the claimant. Only the poster.
func Approve(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	t := getTask(id)
	if t.Status != StatusSubmitted {
		panic("no proof submitted")
	}
	if t.Poster != cur.Previous().Address() {
		panic("only the poster can approve")
	}
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(realmAddr, t.Claimant, chain.Coins{chain.NewCoin("ugnot", t.Reward)})
	t.Status = StatusDone
	tasks[id] = *t
}

// RejectProof sends a submitted task back to claimed so the claimant can
// redo the work. Only the poster.
func RejectProof(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	t := getTask(id)
	if t.Status != StatusSubmitted {
		panic("no proof submitted")
	}
	if t.Poster != cur.Previous().Address() {
		panic("only the poster can reject")
	}
	t.Proof = ""
	t.Status = StatusClaimed
	tasks[id] = *t
}

// CancelTask refunds the reward to the poster. Only for open tasks.
func CancelTask(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	t := getTask(id)
	if t.Status != StatusOpen {
		panic("only open tasks can be cancelled")
	}
	if t.Poster != cur.Previous().Address() {
		panic("only the poster can cancel")
	}
	realmAddr := cur.Address()
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(realmAddr, t.Poster, chain.Coins{chain.NewCoin("ugnot", t.Reward)})
	t.Status = StatusCancelled
	tasks[id] = *t
}

// GetTask returns one task as a readable string.
func GetTask(id int) string {
	t := getTask(id)
	return taskString(t)
}

// ListTasks returns all tasks as readable text.
func ListTasks() string {
	if len(tasks) == 0 {
		return "No tasks yet. Be the first to post one!"
	}
	var b strings.Builder
	for i := range tasks {
		b.WriteString(taskString(&tasks[i]))
		b.WriteString("\n---\n")
	}
	return b.String()
}

// TaskCount returns how many tasks exist.
func TaskCount() int {
	return len(tasks)
}

// NextID returns the id the next posted task will get.
func NextID() int {
	return nextID
}

// EscrowBalance returns the total ugnot currently locked in open,
// claimed and submitted tasks.
func EscrowBalance() int64 {
	var total int64
	for i := range tasks {
		if tasks[i].Status == StatusOpen || tasks[i].Status == StatusClaimed || tasks[i].Status == StatusSubmitted {
			total += tasks[i].Reward
		}
	}
	return total
}

func getTask(id int) *Task {
	if id < 0 || id >= len(tasks) {
		panic("task not found")
	}
	return &tasks[id]
}

func taskString(t *Task) string {
	s := "#" + strconv.Itoa(t.ID) + " " + t.Title + " [" + t.Status + "]\n"
	s += "Reward: " + strconv.FormatInt(t.Reward, 10) + " ugnot (" + formatGnot(t.Reward) + " GNOT)\n"
	s += "Poster: " + t.Poster.String() + "\n"
	if t.Claimant.String() != "" {
		s += "Claimant: " + t.Claimant.String() + "\n"
	}
	if t.Description != "" {
		s += "About: " + t.Description + "\n"
	}
	if t.Proof != "" {
		s += "Proof: " + t.Proof + "\n"
	}
	return s
}

func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

// Render is the board page served by gno.land.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Board — Papan Tugas\n\n")
	b.WriteString("Post a task, lock a GNOT reward in escrow. Claim it, do the work, submit proof, get paid automatically when the poster approves. The realm holds the money; the rules are the code.\n\n")
	b.WriteString("## How to play (with gnokey, on the Onyx testnet)\n\n")
	b.WriteString("```\n")
	b.WriteString("# Post a task with a 1 GNOT reward (sends 1000000 ugnot with the call)\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1ndysz3hlqqdjmfd4hjjtsazet54rsmfvdeq8m5/tavernboard\" -func PostTask -args \"Fix the tavern sign\" -args \"Repaint the wooden sign by the door\" -args 1000000 -send 1000000ugnot -gas-fee 1000000ugnot -gas-wanted 3000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <yourkey>\n\n")
	b.WriteString("# Claim task #0, submit proof, approve (poster), cancel (poster, open tasks only)\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1ndysz3hlqqdjmfd4hjjtsazet54rsmfvdeq8m5/tavernboard\" -func ClaimTask -args 0 ...\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1ndysz3hlqqdjmfd4hjjtsazet54rsmfvdeq8m5/tavernboard\" -func SubmitProof -args 0 -args \"https://example.com/proof\" ...\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1ndysz3hlqqdjmfd4hjjtsazet54rsmfvdeq8m5/tavernboard\" -func Approve -args 0 ...\n")
	b.WriteString("```\n\n")
	b.WriteString("## Tasks\n\n")
	if len(tasks) == 0 {
		b.WriteString("_No tasks yet. The board is empty — post the first one!_\n")
	} else {
		for i := range tasks {
			t := &tasks[i]
			b.WriteString("### #" + strconv.Itoa(t.ID) + " " + t.Title + " — " + t.Status + "\n\n")
			b.WriteString("- **Reward:** " + strconv.FormatInt(t.Reward, 10) + " ugnot (" + formatGnot(t.Reward) + " GNOT)\n")
			b.WriteString("- **Poster:** `" + t.Poster.String() + "`\n")
			if t.Claimant.String() != "" {
				b.WriteString("- **Claimant:** `" + t.Claimant.String() + "`\n")
			}
			if t.Description != "" {
				b.WriteString("- **About:** " + t.Description + "\n")
			}
			if t.Proof != "" {
				b.WriteString("- **Proof:** " + t.Proof + "\n")
			}
			b.WriteString("\n")
		}
	}
	b.WriteString("---\n")
	b.WriteString("Escrow locked: " + strconv.FormatInt(EscrowBalance(), 10) + " ugnot · Tasks: " + strconv.Itoa(len(tasks)) + " · Built for the Gnome Tavern Hackathon on Gno.land (Onyx testnet).\n")
	return b.String()
}
