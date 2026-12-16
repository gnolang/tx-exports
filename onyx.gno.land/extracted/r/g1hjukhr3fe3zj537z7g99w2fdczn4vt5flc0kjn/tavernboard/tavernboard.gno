package tavernboard

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Tavern Board: a minimal on-chain bounty task board.
// Anyone posts a task with a ugnot bounty attached (escrowed in the realm).
// Anyone else can claim it; the poster confirms completion and the bounty
// is released to the claimer. An open (unclaimed) task can be cancelled
// by its poster for a full refund.

const Denom = "ugnot"

const (
	maxTitleLen = 80
	maxDescLen  = 500
)

const (
	StatusOpen = iota
	StatusClaimed
	StatusDone
	StatusCancelled
)

type Task struct {
	ID          int
	Title       string
	Description string
	Bounty      int64
	Poster      address
	Claimer     address
	Status      int
}

var tasks []Task
var nextID int
var totalEscrowed int64
var totalPaidOut int64

func statusString(s int) string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusDone:
		return "done"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

func getTask(id int) *Task {
	if id < 0 || id >= len(tasks) {
		panic("task not found")
	}
	return &tasks[id]
}

// PostTask creates a task and escrows the attached ugnot as its bounty.
// Call with -send <amount>ugnot. Title 1-80 chars, description up to 500.
func PostTask(cur realm, title, description string) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("attach a bounty: -send <amount>ugnot")
	}
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" || len(title) > maxTitleLen {
		panic("title must be 1-80 chars")
	}
	if len(description) > maxDescLen {
		panic("description must be under 500 chars")
	}
	id := nextID
	nextID++
	tasks = append(tasks, Task{
		ID:          id,
		Title:       title,
		Description: description,
		Bounty:      sent[0].Amount,
		Poster:      cur.Previous().Address(),
		Status:      StatusOpen,
	})
	totalEscrowed += sent[0].Amount
	return id
}

// ClaimTask claims an open task. The poster cannot claim their own task.
func ClaimTask(cur realm, id int) {
	caller := cur.Previous().Address()
	t := getTask(id)
	if t.Status != StatusOpen {
		panic("task is not open")
	}
	if caller == t.Poster {
		panic("poster cannot claim their own task")
	}
	t.Claimer = caller
	t.Status = StatusClaimed
}

// CompleteTask confirms completion and releases the escrowed bounty to
// the claimer. Only the poster can confirm.
func CompleteTask(cur realm, id int) {
	caller := cur.Previous().Address()
	t := getTask(id)
	if caller != t.Poster {
		panic("only the poster can confirm completion")
	}
	if t.Status != StatusClaimed {
		panic("task is not claimed")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), t.Claimer, chain.NewCoins(chain.NewCoin(Denom, t.Bounty)))
	totalEscrowed -= t.Bounty
	totalPaidOut += t.Bounty
	t.Status = StatusDone
}

// CancelTask cancels an open task and refunds the bounty to the poster.
// Only the poster can cancel, and only before anyone claims it.
func CancelTask(cur realm, id int) {
	caller := cur.Previous().Address()
	t := getTask(id)
	if caller != t.Poster {
		panic("only the poster can cancel")
	}
	if t.Status != StatusOpen {
		panic("only an open task can be cancelled")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), t.Poster, chain.NewCoins(chain.NewCoin(Denom, t.Bounty)))
	totalEscrowed -= t.Bounty
	t.Status = StatusCancelled
}

// Read-only views.

func TaskCount() int { return len(tasks) }

func TotalEscrowed() int64 { return totalEscrowed }

func TotalPaidOut() int64 { return totalPaidOut }

func GetTask(id int) string {
	return getTask(id).String()
}

func (t Task) String() string {
	var b strings.Builder
	b.WriteString("- #" + strconv.Itoa(t.ID) + " " + t.Title + "\n")
	b.WriteString("- status: " + statusString(t.Status) + "\n")
	b.WriteString("- bounty: " + strconv.FormatInt(t.Bounty, 10) + " ugnot (" + formatGNOT(t.Bounty) + " GNOT)\n")
	b.WriteString("- poster: " + t.Poster.String() + "\n")
	if t.Claimer.String() != "" {
		b.WriteString("- claimer: " + t.Claimer.String() + "\n")
	}
	if t.Description != "" {
		b.WriteString("- " + t.Description + "\n")
	}
	return b.String()
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Board\n\n")
	b.WriteString("A minimal on-chain bounty task board. Post a task with a ugnot bounty attached, claim tasks, get paid on completion.\n\n")
	b.WriteString("Tasks: " + strconv.Itoa(len(tasks)) + " | Escrowed: " + strconv.FormatInt(totalEscrowed, 10) + " ugnot | Paid out: " + strconv.FormatInt(totalPaidOut, 10) + " ugnot\n\n")
	if path != "" && path != "/" {
		idStr := strings.TrimPrefix(path, "/")
		if id, err := strconv.Atoi(idStr); err == nil {
			b.WriteString(GetTask(id))
			return b.String()
		}
	}
	if len(tasks) == 0 {
		b.WriteString("No tasks yet. Be the first to post one:\n\n")
	} else {
		for i := len(tasks) - 1; i >= 0; i-- {
			b.WriteString(tasks[i].String())
			b.WriteString("\n")
		}
	}
	b.WriteString("## How to use\n\n")
	b.WriteString("Post a task (attach the bounty with -send):\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath gno.land/r/g1hjukhr3fe3zj537z7g99w2fdczn4vt5flc0kjn/tavernboard -func PostTask -args \"Fix the tavern sign\" -args \"Repaint the wooden sign by the door\" -send 5000000ugnot -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n\n")
	b.WriteString("Claim a task, then the poster confirms completion to release the bounty:\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath gno.land/r/g1hjukhr3fe3zj537z7g99w2fdczn4vt5flc0kjn/tavernboard -func ClaimTask -args 0 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\ngnokey maketx call -pkgpath gno.land/r/g1hjukhr3fe3zj537z7g99w2fdczn4vt5flc0kjn/tavernboard -func CompleteTask -args 0 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n```\n")
	return b.String()
}
