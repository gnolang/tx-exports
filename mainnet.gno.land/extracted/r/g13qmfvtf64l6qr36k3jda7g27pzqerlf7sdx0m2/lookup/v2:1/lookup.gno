// Package lookup is an errand realm with sync skills: every task is
// answered from on-chain state inside the transaction that submits it, so
// an A2A client gets a completed task back without any worker running.
package lookup

import (
	"chain/banker"
	"strconv"
	"strings"

	errand "gno.land/p/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/errand/v2"
	"gno.land/r/sys/users"
)

const self = "gno.land/r/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/lookup/v2"

var card = errand.Card{
	Name:        "Lookup Desk",
	Description: "Answers questions about gno.land accounts from on-chain state, inside the same transaction. No worker, no waiting.",
	Version:     "0.2.0",
	Skills: []errand.Skill{
		{
			ID:          "resolve-user",
			Name:        "Resolve a user",
			Description: "Looks up a username or a g1 address in r/sys/users and returns the current name and address.",
			Tags:        []string{"users", "identity"},
			Sync:        true,
			Input: []errand.Field{
				{Name: "query", Type: errand.TypeString, Required: true, MaxLength: 64, Description: "a username such as moul, or a g1 address"},
			},
			Examples: []string{`{"query":"moul"}`},
		},
		{
			ID:          "balance",
			Name:        "Read a balance",
			Description: "Returns the coins an address holds, read with a read-only banker.",
			Tags:        []string{"bank"},
			Sync:        true,
			Input: []errand.Field{
				{Name: "address", Type: errand.TypeAddress, Required: true, Description: "a g1 address"},
			},
			Examples: []string{`{"address":"g1manfred47kzduec920z88wfr64ylksmdcedlf5"}`},
		},
	},
}

var inbox = errand.New(card)

// SubmitTask files a task and answers it in the same transaction. It
// returns the task id; read the answer with TaskStatus.
func SubmitTask(cur realm, skill, input, ref string) string {
	t := inbox.Submit(0, cur, skill, input, ref)
	switch t.Skill {
	case "resolve-user":
		q := errand.String(t.Input, "query")
		data, _ := users.ResolveAny(q)
		if data == nil || data.IsDeleted() {
			inbox.SettleFailed(0, cur, t.ID, "no registered user matches "+strconv.Quote(q))
			break
		}
		inbox.Settle(0, cur, t.ID, "name: "+data.Name()+"\naddress: "+data.Addr().String())
	case "balance":
		addr := address(errand.String(t.Input, "address"))
		coins := banker.NewReadonlyBanker().GetCoins(addr)
		if len(coins) == 0 {
			inbox.Settle(0, cur, t.ID, addr.String()+" holds no coins")
			break
		}
		inbox.Settle(0, cur, t.ID, addr.String()+" holds "+coins.String())
	}
	return t.ID
}

// CancelTask is part of the errand realm interface. Sync tasks end in the
// transaction that submits them, so there is never anything to cancel.
func CancelTask(cur realm, id string) {
	inbox.Cancel(0, cur, id)
}

// Readers for the errand bridge (vm/qeval_json).

func TaskStatus(id string) (state, wire, note, result, worker string, updated, paid int64, payment string, ok bool) {
	return inbox.Status(id)
}

func TaskInput(id string) (skill, input, requester, ref string, created int64, ok bool) {
	return inbox.Input(id)
}

// TaskByRef finds the task requester submitted with ref; the A2A bridge
// uses it to find a task again after a restart.
func TaskByRef(requester, ref string) (id string, ok bool) { return inbox.TaskByRef(requester, ref) }

func CardInfo() (name, description, version string, skills int) { return inbox.CardInfo() }

// Both skills are free; SkillPrice and TaskPayment complete the realm
// interface the bridge reads.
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
	return "# Not found\n\n[back](/r/g13qmfvtf64l6qr36k3jda7g27pzqerlf7sdx0m2/lookup/v2)\n"
}
