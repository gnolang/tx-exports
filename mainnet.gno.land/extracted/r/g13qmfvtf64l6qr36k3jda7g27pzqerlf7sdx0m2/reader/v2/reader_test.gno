package reader

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice  = testutils.TestAddress("alice")
	worker = testutils.TestAddress("worker")
	carol  = testutils.TestAddress("carol")
)

var fee = chain.Coins{{"ugnot", price}}

// pay sends the price with the next call, as gnokey maketx call -send
// does: the coins land in the realm's balance before SubmitTask runs.
func send(coins chain.Coins) {
	testing.SetOriginSend(coins)
	testing.IssueCoins(chain.PackageAddress(self), coins)
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf("ugnot")
}

func TestLifecycleThroughRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	AddWorker(cross(cur), worker)

	testing.SetRealm(testing.NewUserRealm(alice))
	send(fee)
	id := SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/gnoland/wugnot","words":100}`, "a2a-msg-1")
	uassert.Equal(t, "1", id)
	uassert.Equal(t, "1", QueuedTasks("brief", 5))
	amount, escrow, status, _, _, _ := TaskPayment(id)
	uassert.Equal(t, int64(price), amount)
	uassert.Equal(t, "held", status)
	uassert.Equal(t, int64(price), balance(address(escrow)))
	uassert.Equal(t, int64(0), balance(chain.PackageAddress(self)))

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimTask(cross(cur), id)
	AskTask(cross(cur), id, "overview or coins?")

	testing.SetRealm(testing.NewUserRealm(alice))
	AnswerTask(cross(cur), id, "coins")

	testing.SetRealm(testing.NewUserRealm(worker))
	before := balance(worker)
	CompleteTask(cross(cur), id, "wugnot wraps GNOT 1:1.")
	uassert.Equal(t, before+price, balance(worker))
	uassert.Equal(t, int64(0), balance(address(escrow)))
	_, _, status, to, _, _ := TaskPayment(id)
	uassert.Equal(t, "paid", status)
	uassert.Equal(t, worker.String(), to)

	state, wire, _, result, w, _, _, _, ok := TaskStatus(id)
	uassert.True(t, ok)
	uassert.Equal(t, "completed", state)
	uassert.Equal(t, "TASK_STATE_COMPLETED", wire)
	uassert.Equal(t, "wugnot wraps GNOT 1:1.", result)
	uassert.Equal(t, worker.String(), w)

	skill, input, requester, ref, _, ok := TaskInput(id)
	uassert.True(t, ok)
	uassert.Equal(t, "brief", skill)
	uassert.Equal(t, `{"path":"gno.land/r/gnoland/wugnot","words":100}`, input)
	uassert.Equal(t, alice.String(), requester)
	uassert.Equal(t, "a2a-msg-1", ref)
}

func TestOnlyOwnerManagesWorkers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "reader: only the owner manages workers", func() {
		AddWorker(cross(cur), alice)
	})
}

func TestStrangerCannotClaim(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	send(fee)
	id := SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/x"}`, "")
	uassert.AbortsWithMessage(t, cur, "errand: "+alice.String()+" is not a worker of this realm", func() {
		ClaimTask(cross(cur), id)
	})
}

func TestRefunds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	AddWorker(cross(cur), worker)

	// Canceled while queued: the requester gets the coins back.
	testing.SetRealm(testing.NewUserRealm(carol))
	send(fee)
	id := SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/a"}`, "")
	before := balance(carol)
	CancelTask(cross(cur), id)
	uassert.Equal(t, before+price, balance(carol))
	_, escrow, status, to, _, _ := TaskPayment(id)
	uassert.Equal(t, "refunded", status)
	uassert.Equal(t, carol.String(), to)
	uassert.Equal(t, int64(0), balance(address(escrow)))

	// Failed by the worker (for example a question left unanswered).
	send(fee)
	id = SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/b"}`, "")
	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimTask(cross(cur), id)
	AskTask(cross(cur), id, "which package?")
	FailTask(cross(cur), id, "no answer to the question within 15m0s")
	_, _, status, to, _, _ = TaskPayment(id)
	uassert.Equal(t, "refunded", status)
	uassert.Equal(t, carol.String(), to)
	// send() credits the realm without debiting carol, so carol now holds
	// both refunds.
	uassert.Equal(t, before+2*price, balance(carol))
}

func TestPriceIsExact(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	send(chain.Coins{{"ugnot", price - 1}})
	uassert.AbortsWithMessage(t, cur, "errand: skill brief costs 100000ugnot; sent 99999ugnot", func() {
		SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/x"}`, "")
	})
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "errand: skill brief costs 100000ugnot; sent ", func() {
		SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/x"}`, "")
	})
}

func TestCardReaders(t *testing.T) {
	name, _, version, skills := CardInfo()
	uassert.Equal(t, "Realm Reader", name)
	uassert.Equal(t, "0.2.0", version)
	uassert.Equal(t, int64(100000), SkillPrice(0))
	uassert.Equal(t, 1, skills)
	id, _, _, _, examples, sync, fields := SkillInfo(0)
	uassert.Equal(t, "brief", id)
	uassert.False(t, sync)
	uassert.Equal(t, 3, fields)
	uassert.True(t, examples != "")
	fname, typ, required, _, maxLength, _, _, _, _ := FieldInfo(0, 0)
	uassert.Equal(t, "path", fname)
	uassert.Equal(t, "string", typ)
	uassert.True(t, required)
	uassert.Equal(t, 200, maxLength)
	_, _, _, _, _, enum, _, _, _ := FieldInfo(0, 1)
	uassert.Equal(t, "overview\nhow-to-call\nbefore-sending-coins", enum)
}
