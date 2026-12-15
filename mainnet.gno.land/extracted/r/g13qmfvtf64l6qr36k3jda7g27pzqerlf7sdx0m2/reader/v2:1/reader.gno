// Package reader is an errand realm with an async skill: a worker
// agent (an LLM that reads the chain through gnomcp) claims each task,
// reads the realm it names, and writes a plain-language brief back here.
package reader

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	errand "gno.land/p/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/errand/v2"
)

const self = "gno.land/r/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/reader/v2"

// price is what a brief costs: 0.1 GNOT, paid to the worker that writes it.
const price = 100000 // ugnot

// owner manages the worker list.
var owner = address("g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2")

var card = errand.Card{
	Name:        "Realm Reader",
	Description: "Reads any gno.land package from its on-chain source and writes a short brief: what it does, how to call it, and what to check before sending it coins.",
	Version:     "0.2.0",
	Skills: []errand.Skill{
		{
			ID:          "brief",
			Name:        "Brief a package",
			Description: "A plain-language brief of one realm or package, written by an AI worker that reads the live chain.",
			Tags:        []string{"explain", "realm", "gnomcp"},
			Input: []errand.Field{
				{Name: "path", Type: errand.TypeString, Required: true, MaxLength: 200, Description: "package path, e.g. gno.land/r/gnoland/wugnot"},
				{Name: "focus", Type: errand.TypeString, Enum: []string{"overview", "how-to-call", "before-sending-coins"}, Description: "what the brief should cover first"},
				{Name: "words", Type: errand.TypeInteger, HasRange: true, Min: 50, Max: 400, Description: "length of the brief"},
			},
			Examples: []string{`{"path":"gno.land/r/gnoland/wugnot","focus":"before-sending-coins","words":150}`},
			Price:    price,
		},
	},
}

var inbox = errand.New(card)

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("reader: only the owner manages workers")
	}
}

// Requester side.

// SubmitTask files a task for skill with a JSON object input. ref is an
// optional correlation id; the A2A bridge passes the A2A message id.
func SubmitTask(cur realm, skill, input, ref string) string {
	return pay(cur, inbox.Submit(0, cur, skill, input, ref)).ID
}

// CancelTask withdraws a task that has not ended. Requester only.
func CancelTask(cur realm, id string) {
	pay(cur, inbox.Cancel(0, cur, id))
}

// AnswerTask replies to a worker's question. Requester only.
func AnswerTask(cur realm, id, reply string) {
	inbox.Answer(0, cur, id, reply)
}

// Worker side.

func ClaimTask(cur realm, id string) { inbox.Claim(0, cur, id) }

func AskTask(cur realm, id, question string) { inbox.Ask(0, cur, id, question) }

func CompleteTask(cur realm, id, result string) {
	pay(cur, inbox.Complete(0, cur, id, result))
}

func FailTask(cur realm, id, reason string) { pay(cur, inbox.Fail(0, cur, id, reason)) }

func RejectTask(cur realm, id, reason string) { pay(cur, inbox.Reject(0, cur, id, reason)) }

// pay makes the coin transfer the inbox recorded for t: the price into the
// task's escrow address on submit, and out of it to the worker or back to
// the requester when the task ends.
func pay(cur realm, t errand.Task) errand.Task {
	m := t.Move
	if m.Amount == 0 {
		return t
	}
	from := cur
	if m.From != "" {
		from = cur.Sub(m.From)
	}
	banker.NewBanker(banker.BankerTypeRealmSend, from).
		SendCoins(from.Address(), m.To, chain.Coins{{errand.Denom, m.Amount}})
	return t
}

// Owner side.

func AddWorker(cur realm, worker address) {
	assertOwner(cur)
	inbox.AddWorker(worker)
}

func RemoveWorker(cur realm, worker address) {
	assertOwner(cur)
	inbox.RemoveWorker(worker)
}

// Readers for the errand bridge and workers (vm/qeval_json).

func TaskStatus(id string) (state, wire, note, result, worker string, updated, paid int64, payment string, ok bool) {
	return inbox.Status(id)
}

func TaskInput(id string) (skill, input, requester, ref string, created int64, ok bool) {
	return inbox.Input(id)
}

func QueuedTasks(skill string, limit int) string { return inbox.QueueIDs(skill, limit) }

func IsWorker(addr address) bool { return inbox.IsWorker(addr) }

// TaskByRef finds the task requester submitted with ref; the A2A bridge
// uses it to find a task again after a restart.
func TaskByRef(requester, ref string) (id string, ok bool) { return inbox.TaskByRef(requester, ref) }

// HeldIDs and Exchange let a worker resume its tasks after a restart.
func HeldIDs(worker string, limit int) string { return inbox.HeldIDs(worker, limit) }

func Exchange(id string) (question, reply string) { return inbox.Exchange(id) }

func CardInfo() (name, description, version string, skills int) { return inbox.CardInfo() }

// SkillPrice and TaskPayment tell the bridge what a skill costs and where
// the coins of a task are.
func SkillPrice(i int) int64 { return inbox.SkillPrice(i) }

func TaskPayment(id string) (amount int64, escrow, status, to string, height int64, ok bool) {
	return inbox.PaymentOf(id)
}

func SkillInfo(i int) (id, name, description, tags, examples string, sync bool, fields int) {
	return inbox.SkillInfo(i)
}

func FieldInfo(i, j int) (name, typ string, required bool, description string, maxLength int, enum string, hasRange bool, min, max int64) {
	return inbox.FieldInfo(i, j)
}

func Render(path string) string {
	switch {
	case path == "":
		return inbox.RenderHome(self)
	case strings.HasPrefix(path, "task/"):
		return inbox.RenderTask(self, strings.TrimPrefix(path, "task/"))
	case path == "tasks" || strings.HasPrefix(path, "tasks?page="):
		page, _ := strconv.Atoi(strings.TrimPrefix(path, "tasks?page="))
		return inbox.RenderTasks(self, page)
	}
	return "# Not found\n\n[back](/r/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/reader/v2)\n"
}
