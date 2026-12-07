package errand

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// cur is the realm placeholder the uassert panic helpers forward to.
var cur realm

var (
	alice  = testutils.TestAddress("alice") // requester
	bob    = testutils.TestAddress("bob")   // worker
	carol  = testutils.TestAddress("carol") // stranger
	realmA = testutils.TestAddress("realm") // the realm itself, for sync skills
)

func testCard() Card {
	return Card{
		Name:        "Test Desk",
		Description: "test",
		Version:     "0.0.1",
		Skills: []Skill{
			{
				ID:   "brief",
				Name: "Brief a realm",
				Input: []Field{
					{Name: "path", Type: TypeString, Required: true, MaxLength: 64},
					{Name: "focus", Type: TypeString, Enum: []string{"overview", "security"}},
					{Name: "words", Type: TypeInteger, HasRange: true, Min: 50, Max: 500},
					{Name: "deep", Type: TypeBoolean},
					{Name: "owner", Type: TypeAddress},
				},
				Examples: []string{`{"path":"gno.land/r/demo/x","focus":"overview"}`},
			},
			{
				ID:    "echo",
				Name:  "Echo",
				Sync:  true,
				Input: []Field{{Name: "text", Type: TypeString, Required: true}},
			},
		},
	}
}

func newInbox() *Inbox {
	in := New(testCard())
	in.AddWorker(bob)
	return in
}

func TestHappyPath(t *testing.T) {
	in := newInbox()
	task := in.Submit(alice, "brief", `{"path":"gno.land/r/demo/x"}`, "msg-1")
	uassert.Equal(t, "1", task.ID)
	uassert.Equal(t, string(StateSubmitted), string(task.State))
	uassert.Equal(t, 1, len(in.Queue("", 10)))

	in.Claim(bob, task.ID)
	uassert.Equal(t, 0, len(in.Queue("", 10)))

	done := in.Complete(bob, task.ID, "a brief")
	uassert.Equal(t, string(StateCompleted), string(done.State))
	uassert.Equal(t, "a brief", done.Result)
	uassert.Equal(t, bob.String(), done.Worker.String())
	uassert.Equal(t, 3, len(done.History))
	uassert.Equal(t, "TASK_STATE_COMPLETED", done.State.Wire())
}

func TestInputRequiredRoundTrip(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"gno.land/r/demo/x"}`, "").ID
	in.Claim(bob, id)
	in.Ask(bob, id, "which function?")
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from input-required to completed", func() {
		in.Complete(bob, id, "too early")
	})
	uassert.PanicsWithMessage(t, cur, "errand: only the requester of task 1 can do this", func() {
		in.Answer(carol, id, "Transfer")
	})
	back := in.Answer(alice, id, "Transfer")
	uassert.Equal(t, string(StateWorking), string(back.State))
	uassert.Equal(t, "Transfer", back.Note)
	in.Complete(bob, id, "done")
}

func TestOnlyWorkersClaim(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	uassert.PanicsWithMessage(t, cur, "errand: "+carol.String()+" is not a worker of this realm", func() {
		in.Claim(carol, id)
	})
	in.Claim(bob, id)
	in.AddWorker(carol)
	uassert.PanicsWithMessage(t, cur, "errand: task 1 is not held by "+carol.String(), func() {
		in.Complete(carol, id, "stolen")
	})
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from working to working", func() {
		in.Claim(carol, id)
	})
}

func TestRemovedWorkerCannotFinish(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	in.Claim(bob, id)
	in.RemoveWorker(bob)
	uassert.PanicsWithMessage(t, cur, "errand: "+bob.String()+" is no longer a worker of this realm", func() {
		in.Complete(bob, id, "late")
	})
	in.Cancel(alice, id)
}

func TestCancel(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	uassert.PanicsWithMessage(t, cur, "errand: only the requester of task 1 can do this", func() {
		in.Cancel(bob, id)
	})
	in.Cancel(alice, id)
	uassert.Equal(t, 0, len(in.Queue("", 10)))
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from canceled to working", func() {
		in.Claim(bob, id)
	})
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from canceled to canceled", func() {
		in.Cancel(alice, id)
	})
}

func TestCompletedIsFinal(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	in.Claim(bob, id)
	in.Complete(bob, id, "ok")
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from completed to canceled", func() {
		in.Cancel(alice, id)
	})
	uassert.PanicsWithMessage(t, cur, "errand: task 1 cannot go from completed to failed", func() {
		in.Fail(bob, id, "oops")
	})
}

func TestReject(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	r := in.Reject(bob, id, "not a realm path")
	uassert.Equal(t, string(StateRejected), string(r.State))
	uassert.Equal(t, "not a realm path", r.Note)
	uassert.Equal(t, 0, len(in.Queue("", 10)))
}

func TestSyncSkill(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "echo", `{"text":"hi"}`, "").ID
	uassert.Equal(t, 0, len(in.Queue("", 10)))
	uassert.PanicsWithMessage(t, cur, "errand: skill echo is sync; the realm finishes it", func() {
		in.Claim(bob, id)
	})
	uassert.PanicsWithMessage(t, cur, "errand: skill echo is sync; the realm finishes it", func() {
		in.Complete(bob, id, "x")
	})
	done := in.Settle(realmA, id, "hi")
	uassert.Equal(t, string(StateCompleted), string(done.State))
	uassert.Equal(t, realmA.String(), done.Worker.String())

	// An async task cannot be settled by the realm.
	aid := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	uassert.PanicsWithMessage(t, cur, "errand: skill brief is async; a worker must finish it", func() {
		in.Settle(realmA, aid, "x")
	})
}

func TestSyncSettleOnlyInSubmittingTx(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "echo", `{"text":"hi"}`, "").ID
	testing.SkipHeights(1)
	uassert.PanicsWithMessage(t, cur, "errand: sync task 1 can only be settled in the transaction that submitted it", func() {
		in.Settle(realmA, id, "late")
	})
	id2 := in.Submit(alice, "echo", `{"text":"x"}`, "").ID
	f := in.SettleFailed(realmA, id2, "no such user")
	uassert.Equal(t, string(StateFailed), string(f.State))
}

func TestInputValidation(t *testing.T) {
	in := newInbox()
	cases := []struct{ input, msg string }{
		{`{}`, "errand: input field path is required"},
		{`{"path":""}`, "errand: input field path is required"},
		{`not json`, "errand: input is not valid JSON"},
		{`["a"]`, "errand: input must be a JSON object"},
		{`{"path":"p","extra":1}`, `errand: skill brief has no input field "extra"`},
		{`{"path":1}`, "errand: input field path must be a string"},
		{`{"path":"` + strings.Repeat("x", 65) + `"}`, "errand: input field path is longer than 64 bytes"},
		{`{"path":"p","focus":"vibes"}`, `errand: input field focus must be one of "overview", "security"`},
		{`{"path":"p","words":10}`, "errand: input field words must be between 50 and 500"},
		{`{"path":"p","words":100.5}`, "errand: input field words must be an integer"},
		{`{"path":"p","deep":"yes"}`, "errand: input field deep must be true or false"},
		{`{"path":"p","owner":"g1nope"}`, "errand: input field owner is not a valid address"},
	}
	for _, c := range cases {
		msg := ""
		func() {
			defer func() {
				if r := recover(); r != nil {
					msg = r.(string)
				}
			}()
			in.Submit(alice, "brief", c.input, "")
		}()
		if !strings.HasPrefix(msg, c.msg) {
			t.Errorf("input %s: got %q, want prefix %q", c.input, msg, c.msg)
		}
	}
	uassert.Equal(t, 0, in.Size())

	ok := in.Submit(alice, "brief", `{"path":"p","focus":"security","words":120,"deep":true,"owner":"`+alice.String()+`"}`, "")
	uassert.Equal(t, "1", ok.ID)
	uassert.Equal(t, "p", String(ok.Input, "path"))
	uassert.Equal(t, int64(120), Int(ok.Input, "words"))
	uassert.True(t, Bool(ok.Input, "deep"))
}

func TestUnknownSkillAndLimits(t *testing.T) {
	in := newInbox()
	uassert.PanicsWithMessage(t, cur, `errand: unknown skill "nope"`, func() {
		in.Submit(alice, "nope", `{}`, "")
	})
	uassert.PanicsWithMessage(t, cur, "errand: ref is longer than 128 bytes", func() {
		in.Submit(alice, "brief", `{"path":"p"}`, strings.Repeat("r", 129))
	})
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	in.Claim(bob, id)
	uassert.PanicsWithMessage(t, cur, "errand: result is longer than 8192 bytes", func() {
		in.Complete(bob, id, strings.Repeat("r", MaxResultBytes+1))
	})
	uassert.PanicsWithMessage(t, cur, "errand: result is empty", func() {
		in.Complete(bob, id, "")
	})
}

func TestTaskIDs(t *testing.T) {
	in := newInbox()
	in.Submit(alice, "brief", `{"path":"p"}`, "")
	for _, bad := range []string{"", "0", "01", "+1", "x", "1 "} {
		_, ok := in.Task(bad)
		uassert.False(t, ok, "id "+bad)
	}
	_, ok := in.Task("1")
	uassert.True(t, ok)
}

func TestCopiesDoNotLeak(t *testing.T) {
	in := newInbox()
	task := in.Submit(alice, "brief", `{"path":"p"}`, "")
	task.History[0].Note = "tampered"
	again, _ := in.Task(task.ID)
	uassert.Equal(t, "", again.History[0].Note)

	c := in.Card()
	c.Skills[0].Input[1].Enum[0] = "tampered"
	uassert.Equal(t, "overview", in.Card().Skills[0].Input[1].Enum[0])
}

func TestCardValidation(t *testing.T) {
	bad := []struct {
		mutate func(c *Card)
		msg    string
	}{
		{func(c *Card) { c.Name = "" }, "errand: card name must be 1 to 64 bytes"},
		{func(c *Card) { c.Skills = nil }, "errand: card declares no skill"},
		{func(c *Card) { c.Skills[1].ID = "brief" }, "errand: duplicate skill brief"},
		{func(c *Card) { c.Skills[0].ID = "Brief" }, `errand: skill id "Brief" must be 1 to 32 of [a-z0-9-]`},
		{func(c *Card) { c.Skills[0].Input[0].Type = "float" }, `errand: skill brief: field path: unknown type "float"`},
		{func(c *Card) { c.Skills[0].Input[2].Min = 900 }, "errand: skill brief: field words: Min > Max"},
		{func(c *Card) { c.Skills[0].Examples = []string{`{"focus":"overview"}`} }, "errand: input field path is required"},
	}
	for _, b := range bad {
		c := testCard()
		b.mutate(&c)
		uassert.PanicsWithMessage(t, cur, b.msg, func() { New(c) })
	}
}

func TestQueueBySkillAndRecent(t *testing.T) {
	in := newInbox()
	in.Submit(alice, "brief", `{"path":"a"}`, "")
	in.Submit(alice, "echo", `{"text":"x"}`, "") // sync: never queued
	in.Submit(alice, "brief", `{"path":"b"}`, "")
	q := in.Queue("brief", 10)
	urequire.Equal(t, 2, len(q))
	uassert.Equal(t, "1", q[0].ID)
	uassert.Equal(t, "3", q[1].ID)
	uassert.Equal(t, 1, len(in.Queue("brief", 1)))

	r := in.Recent(0, 2)
	urequire.Equal(t, 2, len(r))
	uassert.Equal(t, "3", r[0].ID)
	uassert.Equal(t, "2", r[1].ID)
}

func TestRender(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"gno.land/r/demo/x"}`, "[click](http://evil)").ID
	in.Claim(bob, id)
	in.Complete(bob, id, "# Heading\n\n[link](http://evil) **bold**")

	home := in.RenderHome("gno.land/r/test/desk")
	uassert.True(t, strings.Contains(home, "## Skills"), home)
	uassert.True(t, strings.Contains(home, "/r/test/desk$help&func=SubmitTask"), home)
	uassert.True(t, strings.Contains(home, "[1](/r/test/desk:task/1)"), home)

	page := in.RenderTask("gno.land/r/test/desk", id)
	uassert.True(t, strings.Contains(page, "TASK_STATE_COMPLETED"), page)
	uassert.False(t, strings.Contains(page, "[click](http://evil)"), page)

	uassert.True(t, strings.Contains(in.RenderTask("gno.land/r/test/desk", "99"), "Task not found"))
}

func TestOpenTaskCap(t *testing.T) {
	in := newInbox()
	for i := 0; i < MaxOpenPerRequester; i++ {
		in.Submit(alice, "brief", `{"path":"p"}`, "")
	}
	uassert.PanicsWithMessage(t, cur, "errand: "+alice.String()+" already has 10 open tasks", func() {
		in.Submit(alice, "brief", `{"path":"p"}`, "")
	})
	in.Submit(alice, "echo", `{"text":"sync tasks never stay open"}`, "")
	in.Cancel(alice, "1")
	in.Claim(bob, "2")
	in.Complete(bob, "2", "done")
	in.Submit(alice, "brief", `{"path":"p"}`, "")
	in.Submit(alice, "brief", `{"path":"p"}`, "")
	uassert.PanicsWithMessage(t, cur, "errand: "+alice.String()+" already has 10 open tasks", func() {
		in.Submit(alice, "brief", `{"path":"p"}`, "")
	})
	in.Submit(bob, "brief", `{"path":"p"}`, "") // other requesters are not affected
}

func TestRefsAreUniquePerRequester(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "a2a-task-1").ID
	uassert.PanicsWithMessage(t, cur, `errand: ref "a2a-task-1" is already used by task 1`, func() {
		in.Submit(alice, "brief", `{"path":"p"}`, "a2a-task-1")
	})
	got, ok := in.TaskByRef(alice.String(), "a2a-task-1")
	uassert.True(t, ok)
	uassert.Equal(t, id, got)

	// Another requester may use the same ref; empty refs are never indexed.
	other := in.Submit(carol, "brief", `{"path":"p"}`, "a2a-task-1").ID
	got, _ = in.TaskByRef(carol.String(), "a2a-task-1")
	uassert.Equal(t, other, got)
	in.Submit(alice, "brief", `{"path":"p"}`, "")
	in.Submit(alice, "brief", `{"path":"p"}`, "")
	_, ok = in.TaskByRef(alice.String(), "")
	uassert.False(t, ok)
}

func TestHeldTasks(t *testing.T) {
	in := newInbox()
	a := in.Submit(alice, "brief", `{"path":"a"}`, "").ID
	b := in.Submit(alice, "brief", `{"path":"b"}`, "").ID
	c := in.Submit(alice, "brief", `{"path":"c"}`, "").ID
	uassert.Equal(t, "", in.HeldIDs(bob.String(), 10))
	in.Claim(bob, a)
	in.Claim(bob, b)
	in.Claim(bob, c)
	in.Ask(bob, b, "which one?")
	uassert.Equal(t, a+","+b+","+c, in.HeldIDs(bob.String(), 10))
	uassert.Equal(t, a, in.HeldIDs(bob.String(), 1))

	in.Complete(bob, a, "done")
	in.Cancel(alice, c)
	uassert.Equal(t, b, in.HeldIDs(bob.String(), 10))
	uassert.Equal(t, "", in.HeldIDs(carol.String(), 10))
}

func TestExchange(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "brief", `{"path":"p"}`, "").ID
	in.Claim(bob, id)
	q, r := in.Exchange(id)
	uassert.Equal(t, "", q)
	in.Ask(bob, id, "which one?")
	q, r = in.Exchange(id)
	uassert.Equal(t, "which one?", q)
	uassert.Equal(t, "", r)
	in.Answer(alice, id, "the second")
	q, r = in.Exchange(id)
	uassert.Equal(t, "which one?", q)
	uassert.Equal(t, "the second", r)
}

func TestRenderKeepsLineBreaks(t *testing.T) {
	in := newInbox()
	id := in.Submit(alice, "echo", `{"text":"x"}`, "").ID
	in.Settle(realmA, id, "name: moul\naddress: g1abc\n\nsecond paragraph")
	page := in.RenderTask("gno.land/r/test/desk", id)
	uassert.True(t, strings.Contains(page, "name: moul  \n"), page)
	uassert.False(t, strings.Contains(page, "g1abc  \n"), page)
	home := in.RenderHome("gno.land/r/test/desk")
	uassert.True(t, strings.Contains(home, "- `path` (string, required): at most 64 bytes"), home)
	uassert.True(t, strings.Contains(home, "Workers: "+bob.String()), home)
}
