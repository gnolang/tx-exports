package realmreader

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice  = testutils.TestAddress("alice")
	worker = testutils.TestAddress("worker")
)

func TestLifecycleThroughRealm(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	AddWorker(cross(cur), worker)

	testing.SetRealm(testing.NewUserRealm(alice))
	id := SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/gnoland/wugnot","words":100}`, "a2a-msg-1")
	uassert.Equal(t, "1", id)
	uassert.Equal(t, "1", QueuedTasks("brief", 5))

	testing.SetRealm(testing.NewUserRealm(worker))
	ClaimTask(cross(cur), id)
	AskTask(cross(cur), id, "overview or coins?")

	testing.SetRealm(testing.NewUserRealm(alice))
	AnswerTask(cross(cur), id, "coins")

	testing.SetRealm(testing.NewUserRealm(worker))
	CompleteTask(cross(cur), id, "wugnot wraps GNOT 1:1.")

	state, wire, _, result, w, _, ok := TaskStatus(id)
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
	uassert.AbortsWithMessage(t, cur, "realmreader: only the owner manages workers", func() {
		AddWorker(cross(cur), alice)
	})
}

func TestStrangerCannotClaim(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := SubmitTask(cross(cur), "brief", `{"path":"gno.land/r/demo/x"}`, "")
	uassert.AbortsWithMessage(t, cur, "errand: "+alice.String()+" is not a worker of this realm", func() {
		ClaimTask(cross(cur), id)
	})
}

func TestCardReaders(t *testing.T) {
	name, _, version, skills := CardInfo()
	uassert.Equal(t, "Realm Reader", name)
	uassert.Equal(t, "0.1.0", version)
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
