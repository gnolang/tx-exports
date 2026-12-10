// Package tavernboard is the Tavern Board: an on-chain bounty board for
// Gno.land.
//
// Anyone can post a task and escrow a GNOT bounty with it. Another user
// claims the task, does the work, and the poster confirms completion —
// the escrowed bounty is then paid to the claimer. The poster can cancel
// an unclaimed task for a full refund, or reclaim the bounty of a claimed
// task whose deadline has passed without completion.
//
// Lifecycle:
//
//	Open -> Claimed -> Completed (bounty paid to claimer)
//	Open -> Cancelled (full refund to poster)
//	Claimed -> Reclaimed (full refund to poster, only after the deadline)
//
// Money rules:
//
//   - The bounty is the ugnot attached to the PostTask call
//     (gnokey maketx call -send <bounty>ugnot). It is held by this realm
//     until it is paid out or refunded; it is never spent anywhere else.
//   - PostTask only accepts a direct user call (maketx call). The
//     origin-send amount is only trustworthy when the caller is a pure
//     EOA: an intermediate code realm (or a maketx-run script) could
//     otherwise show an envelope that never reached this realm. See
//     docs/resources/effective-gno.md, "Verifying inbound Coin payments".
//   - Payouts and refunds move coins out of this realm's own balance
//     with a RealmSend banker, always to an address recorded on the task
//     (claimer or poster). The caller authorizes the move but can never
//     redirect it.
//   - All validation failures panic, so a failed call rolls the whole
//     transaction back — including any attached coins. A failed PostTask
//     can never strand a bounty in the realm.
//
// Time:
//
//   - Deadlines are unix seconds (time.Now().Unix()). A task can be
//     claimed while now < deadline. Reclaim needs now >= deadline.
//     Completion stays possible after the deadline: the poster decides
//     whether late work still deserves the bounty.
package tavernboard

import (
	"chain"
	"chain/banker"
	unsafe "chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Denom of the bounty coin. 1 GNOT = 1_000_000 ugnot.
const denomUgnot = "ugnot"

// realmPath is this realm's on-chain path. It must match the module line
// in gnomod.toml; change both together when deploying under your own
// namespace (for example gno.land/r/<your-g1-address>/tavernboard).
const realmPath = "gno.land/r/g1hyl3d6lxevpapq402f8ve6rqrc9rv8gusy0hgf/tavernboard"

// Input limits.
const (
	maxTitleLen = 120
	maxDescLen  = 1000
)

// TaskStatus is the lifecycle state of a task.
type TaskStatus uint8

// Task states.
const (
	StatusOpen TaskStatus = iota
	StatusClaimed
	StatusCompleted
	StatusCancelled
	StatusReclaimed
)

// String returns the human-readable status name.
func (s TaskStatus) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusClaimed:
		return "claimed"
	case StatusCompleted:
		return "completed"
	case StatusCancelled:
		return "cancelled"
	case StatusReclaimed:
		return "reclaimed"
	default:
		return "unknown"
	}
}

// Task is a single bounty task. The bounty itself sits in this realm's
// bank balance; the task records who it belongs to and where it may go.
type Task struct {
	ID          int64
	Poster      address
	Claimer     address
	Title       string
	Description string
	Bounty      int64 // ugnot held in escrow for this task
	Deadline    int64 // unix seconds; claimable while now < Deadline
	Status      TaskStatus
}

var (
	tasks      = map[int64]*Task{}
	taskOrder  []int64
	nextTaskID int64 = 1
	heldTotal  int64 // ugnot currently escrowed across open and claimed tasks
)

// nowUnix returns the current chain time as unix seconds.
func nowUnix() int64 {
	return time.Now().Unix()
}

// mustTask returns the task with the given id, or panics if there is none.
func mustTask(id int64) *Task {
	t, ok := tasks[id]
	if !ok {
		panic("tavernboard: task not found")
	}
	return t
}

// payOut sends amount ugnot from this realm's own balance to `to`.
// The RealmSend banker can only send from the realm's own address, and
// it panics (rolling the transaction back) if the balance is short.
func payOut(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denomUgnot, amount)})
}

// PostTask posts a new bounty task and escrows the attached ugnot as its
// bounty. Call with gnokey maketx call -send <bounty>ugnot. Returns the
// new task id.
//
// The bounty is exactly the ugnot attached to the call: it must be
// positive, and no other denom may be attached.
func PostTask(cur realm, title, description string, deadline int64) int64 {
	// Payment verification, kept as a pair (see package docs): only a
	// direct EOA call may post, because only then is the origin-send
	// envelope guaranteed to have landed at this realm.
	if !cur.Previous().IsUserCall() {
		panic("tavernboard: PostTask must be called directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend()
	bounty := sent.AmountOf(denomUgnot)
	if bounty <= 0 {
		panic("tavernboard: bounty must be positive ugnot attached with the call")
	}
	for _, c := range sent {
		if c.Denom != denomUgnot {
			panic("tavernboard: only ugnot is accepted as bounty")
		}
	}
	if title == "" || len(title) > maxTitleLen {
		panic("tavernboard: title must be 1-120 characters")
	}
	if len(description) > maxDescLen {
		panic("tavernboard: description must be at most 1000 characters")
	}
	if deadline <= nowUnix() {
		panic("tavernboard: deadline must be in the future")
	}
	id := nextTaskID
	nextTaskID++
	tasks[id] = &Task{
		ID:          id,
		Poster:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		Bounty:      bounty,
		Deadline:    deadline,
		Status:      StatusOpen,
	}
	taskOrder = append(taskOrder, id)
	heldTotal += bounty
	return id
}

// ClaimTask claims an open task for the caller. The poster cannot claim
// their own task, and an expired task cannot be claimed.
func ClaimTask(cur realm, id int64) {
	t := mustTask(id)
	caller := cur.Previous().Address()
	if t.Status != StatusOpen {
		panic("tavernboard: task is not open")
	}
	if nowUnix() >= t.Deadline {
		panic("tavernboard: task deadline has passed")
	}
	if caller == t.Poster {
		panic("tavernboard: poster cannot claim their own task")
	}
	t.Claimer = caller
	t.Status = StatusClaimed
}

// CompleteTask confirms a claimed task as done and pays the escrowed
// bounty to the claimer. Only the poster can confirm. Completion stays
// possible after the deadline: the poster decides whether late work
// still deserves the bounty.
func CompleteTask(cur realm, id int64) {
	t := mustTask(id)
	caller := cur.Previous().Address()
	if caller != t.Poster {
		panic("tavernboard: only the poster can confirm completion")
	}
	if t.Status != StatusClaimed {
		panic("tavernboard: task is not claimed")
	}
	t.Status = StatusCompleted
	heldTotal -= t.Bounty
	payOut(cur, t.Claimer, t.Bounty)
}

// CancelTask cancels an open (unclaimed) task and refunds the full bounty
// to the poster. Only the poster can cancel, and only before anyone has
// claimed the task.
func CancelTask(cur realm, id int64) {
	t := mustTask(id)
	caller := cur.Previous().Address()
	if caller != t.Poster {
		panic("tavernboard: only the poster can cancel")
	}
	if t.Status != StatusOpen {
		panic("tavernboard: only an open task can be cancelled")
	}
	t.Status = StatusCancelled
	heldTotal -= t.Bounty
	payOut(cur, t.Poster, t.Bounty)
}

// ReclaimTask refunds the bounty of a claimed task to the poster when its
// deadline has passed without completion. Only the poster can reclaim,
// and only a claimed, expired task can be reclaimed. (An open expired
// task is refunded through CancelTask instead.)
func ReclaimTask(cur realm, id int64) {
	t := mustTask(id)
	caller := cur.Previous().Address()
	if caller != t.Poster {
		panic("tavernboard: only the poster can reclaim")
	}
	if t.Status != StatusClaimed {
		panic("tavernboard: only a claimed task can be reclaimed")
	}
	if nowUnix() < t.Deadline {
		panic("tavernboard: task has not expired yet")
	}
	t.Status = StatusReclaimed
	heldTotal -= t.Bounty
	payOut(cur, t.Poster, t.Bounty)
}

//----------------------------------------
// Queries

// RealmAddress returns this realm's address, where bounties are escrowed.
func RealmAddress() address {
	return chain.PackageAddress(realmPath)
}

// GetTask returns a copy of the task with the given id, and whether it
// exists.
func GetTask(id int64) (Task, bool) {
	t, ok := tasks[id]
	if !ok {
		return Task{}, false
	}
	return *t, true
}

// ListTasks returns all tasks in posting order.
func ListTasks() []Task {
	out := make([]Task, 0, len(taskOrder))
	for _, id := range taskOrder {
		out = append(out, *tasks[id])
	}
	return out
}

// ListTasksByStatus returns the tasks whose status name is status
// ("open", "claimed", "completed", "cancelled", "reclaimed"), in posting
// order. An unknown status matches nothing.
func ListTasksByStatus(status string) []Task {
	out := []Task{}
	for _, id := range taskOrder {
		if tasks[id].Status.String() == status {
			out = append(out, *tasks[id])
		}
	}
	return out
}

// TaskCount returns the number of tasks ever posted.
func TaskCount() int64 {
	return int64(len(taskOrder))
}

// HeldTotal returns the ugnot currently escrowed across open and claimed
// tasks. It is bookkeeping: GetBalance is the realm's actual bank
// balance, which can be higher if anyone sends ugnot to the realm
// without posting a task.
func HeldTotal() int64 {
	return heldTotal
}

// GetBalance returns this realm's actual ugnot bank balance.
func GetBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(RealmAddress(), denomUgnot)
}

//----------------------------------------
// Render

// sanitizeText strips markdown-special characters from user-supplied
// text so Render output cannot smuggle in links, images, headers, or
// other markup. Newlines become spaces; everything else passes through
// unchanged.
func sanitizeText(s string) string {
	out := make([]byte, 0, len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '[', ']', '(', ')', '#', '*', '_', '`', '|', '<', '>', '\\', '\n', '\r':
			out = append(out, ' ')
		default:
			out = append(out, c)
		}
	}
	return string(out)
}

// renderTask renders one task as markdown.
func renderTask(t *Task) string {
	out := "## Task " + strconv.FormatInt(t.ID, 10) + ": " + sanitizeText(t.Title) + "\n\n"
	out += "Status: **" + t.Status.String() + "** — bounty **" + strconv.FormatInt(t.Bounty, 10) + "ugnot** — deadline (unix): " + strconv.FormatInt(t.Deadline, 10) + "\n\n"
	out += "Poster: " + t.Poster.String() + "\n\n"
	if t.Claimer.String() != "" {
		out += "Claimer: " + t.Claimer.String() + "\n\n"
	}
	if t.Description != "" {
		out += sanitizeText(t.Description) + "\n\n"
	}
	return out
}

// Render draws the board for gnoweb. Render("") lists every task;
// Render("/<id>") shows a single task. User-supplied titles and
// descriptions are sanitized before being printed.
func Render(path string) string {
	out := "# Tavern Board\n\n"
	out += "Escrowed bounties: **" + strconv.FormatInt(heldTotal, 10) + "ugnot** across " + strconv.Itoa(len(taskOrder)) + " tasks. Realm balance: **" + strconv.FormatInt(GetBalance(), 10) + "ugnot**.\n\n"
	trimmed := strings.TrimPrefix(path, "/")
	if trimmed != "" {
		if id, err := strconv.Atoi(trimmed); err == nil {
			if t, ok := GetTask(int64(id)); ok {
				return out + renderTask(&t)
			}
		}
	}
	for _, id := range taskOrder {
		out += renderTask(tasks[id])
	}
	return out
}
