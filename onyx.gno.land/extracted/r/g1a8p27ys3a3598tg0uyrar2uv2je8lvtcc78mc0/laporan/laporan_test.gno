package laporan

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	worker = testutils.TestAddress("worker")
	lead   = testutils.TestAddress("lead")
	boss   = testutils.TestAddress("boss")
	owner  = testutils.TestAddress("owner")
	other  = testutils.TestAddress("other")
)

const (
	hashA = "1111111111111111111111111111111111111111111111111111111111111111"
	hashB = "2222222222222222222222222222222222222222222222222222222222222222"
)

func threeSeats() string {
	return "Worker:" + worker.String() + ",Lead:" + lead.String() + ",Boss:" + boss.String()
}

// newLine opens a three-seat line owned by owner.
func newLine(cur realm) uint64 {
	testing.SetRealm(testing.NewUserRealm(owner))
	return CreateLine(cross(cur), "Video crew", threeSeats())
}

// newReport opens a line and files one report on it as the worker.
func newReport(cur realm) (lineID, reportID uint64) {
	lineID = newLine(cur)
	testing.SetRealm(testing.NewUserRealm(worker))
	reportID = File(cross(cur), lineID, "First cut is ready", hashA)
	return lineID, reportID
}

// mustPanic fails the test unless fn panics with a message containing want.
func mustPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	rec := revive(fn)
	if rec == nil {
		t.Fatalf("expected a panic containing %q, got none", want)
	}
	msg, ok := rec.(string)
	if !ok {
		t.Fatalf("expected a string panic containing %q", want)
	}
	if !strings.Contains(msg, want) {
		t.Fatalf("panic %q does not contain %q", msg, want)
	}
}

// mustPanicHere is mustPanic for read functions. They do not cross into the
// realm, so their panics are recovered in the usual way.
func mustPanicHere(t *testing.T, want string, fn func()) {
	t.Helper()
	defer func() {
		msg, ok := recover().(string)
		if !ok || !strings.Contains(msg, want) {
			t.Fatalf("expected a panic containing %q, got %q", want, msg)
		}
	}()
	fn()
}

func TestCreateLine(cur realm, t *testing.T) {
	before := LineCount()
	id := newLine(cur)
	if id != before+1 || LineCount() != id {
		t.Fatalf("line ID %d after count %d", id, before)
	}

	l := mustLine(id)
	if l.owner != owner || l.name != "Video crew" || len(l.seats) != 3 {
		t.Fatalf("line stored wrong: %v", l)
	}
	if l.seats[0].role != "Worker" || l.seats[0].holder != worker || l.seats[2].holder != boss {
		t.Fatalf("seats stored in the wrong order")
	}
}

func TestCreateLineTrimsSpaces(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateLine(cross(cur), "  Ops  ", " Worker : "+worker.String()+" , Boss : "+boss.String()+" ")
	l := mustLine(id)
	if l.name != "Ops" || l.seats[0].role != "Worker" || l.seats[1].holder != boss {
		t.Fatalf("spaces not trimmed: %v", l)
	}
}

func TestCreateLineRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	w, l, b := worker.String(), lead.String(), boss.String()
	nine := strings.Repeat("R:"+w+",", 8) + "R:" + w

	cases := []struct{ name, seats, want string }{
		{"", "A:" + w + ",B:" + b, "name is required"},
		{strings.Repeat("x", maxName+1), "A:" + w + ",B:" + b, "the limit is 48"},
		{"bad\nname", "A:" + w + ",B:" + b, "control character"},
		{"Crew", "A:" + w, "2 to 8 seats"},
		{"Crew", nine, "2 to 8 seats"},
		{"Crew", "A:" + w + "," + b, "must be written as Role:address"},
		{"Crew", "A:" + w + ",B:g1notanaddress", "invalid address"},
		{"Crew", "A:" + w + ",B:" + w, "share an address"},
		{"Crew", "A:" + w + ",A:" + b, "share the role name"},
		{"Crew", ":" + w + ",B:" + b, "role of seat 0 is required"},
		{"Crew", "A:" + w + "," + strings.Repeat("r", maxRole+1) + ":" + l, "the limit is 24"},
	}
	for _, c := range cases {
		mustPanic(t, c.want, func() { CreateLine(cross(cur), c.name, c.seats) })
	}
}

func TestAcceptedAfterEverySeat(cur realm, t *testing.T) {
	_, id := newReport(cur)
	if StatusOf(id) != "pending" || AwaitingOf(id) != lead.String() {
		t.Fatalf("new report should wait on the lead, got %s / %s", StatusOf(id), AwaitingOf(id))
	}

	testing.SetRealm(testing.NewUserRealm(lead))
	Forward(cross(cur), id, "Evidence checked")
	if AwaitingOf(id) != boss.String() {
		t.Fatalf("forwarded report should wait on the boss")
	}

	testing.SetRealm(testing.NewUserRealm(boss))
	Accept(cross(cur), id, "")
	if StatusOf(id) != "accepted" || AwaitingOf(id) != "" {
		t.Fatalf("accepted report still waits: %s / %s", StatusOf(id), AwaitingOf(id))
	}

	r, l := mustReport(id)
	if len(r.history) != 3 || r.history[0].action != "filed" || r.history[1].action != "forwarded" || r.history[2].action != "accepted" {
		t.Fatalf("history is wrong: %v", r.history)
	}
	if r.history[1].by != lead || r.history[1].role != "Lead" || r.history[1].note != "Evidence checked" {
		t.Fatalf("forward entry is wrong: %v", r.history[1])
	}
	if l.open.Has(key(id)) || !l.all.Has(key(id)) {
		t.Fatalf("accepted report should leave the open set and stay in the full set")
	}
}

func TestNobodySkipsASeat(cur realm, t *testing.T) {
	_, id := newReport(cur)

	testing.SetRealm(testing.NewUserRealm(boss))
	mustPanic(t, "only seat 1 (Lead)", func() { Accept(cross(cur), id, "") })
	mustPanic(t, "only seat 1 (Lead)", func() { SendBack(cross(cur), id, "no") })

	testing.SetRealm(testing.NewUserRealm(worker))
	mustPanic(t, "only seat 1 (Lead)", func() { Forward(cross(cur), id, "") })

	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(t, "only seat 1 (Lead)", func() { Forward(cross(cur), id, "") })

	testing.SetRealm(testing.NewUserRealm(lead))
	mustPanic(t, "only the top seat can accept", func() { Accept(cross(cur), id, "") })
	Forward(cross(cur), id, "")
	mustPanic(t, "only seat 2 (Boss)", func() { Forward(cross(cur), id, "") })

	testing.SetRealm(testing.NewUserRealm(boss))
	mustPanic(t, "the top seat decides", func() { Forward(cross(cur), id, "") })
}

func TestOwnerHasNoSayOverReports(cur realm, t *testing.T) {
	lineID, id := newReport(cur)

	testing.SetRealm(testing.NewUserRealm(owner))
	mustPanic(t, "only seat 1 (Lead)", func() { Forward(cross(cur), id, "") })
	mustPanic(t, "only seat 0 (Worker)", func() { File(cross(cur), lineID, "Mine", hashA) })
}

func TestSendBackAndRevise(cur realm, t *testing.T) {
	_, id := newReport(cur)

	testing.SetRealm(testing.NewUserRealm(lead))
	Forward(cross(cur), id, "")
	testing.SetRealm(testing.NewUserRealm(boss))
	mustPanic(t, "note is required", func() { SendBack(cross(cur), id, "  ") })
	SendBack(cross(cur), id, "Audio clips at 0:42")
	if StatusOf(id) != "returned" || AwaitingOf(id) != worker.String() {
		t.Fatalf("returned report should wait on the worker")
	}

	mustPanic(t, "is returned, not pending", func() { Accept(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(lead))
	mustPanic(t, "is returned, not pending", func() { Forward(cross(cur), id, "") })
	mustPanic(t, "only seat 0 (Worker)", func() { Revise(cross(cur), id, "Fixed", hashB) })

	testing.SetRealm(testing.NewUserRealm(worker))
	mustPanic(t, "nothing changed", func() { Revise(cross(cur), id, "First cut is ready", hashA) })
	Revise(cross(cur), id, "First cut, audio fixed", hashB)
	if StatusOf(id) != "pending" || AwaitingOf(id) != lead.String() || HashOf(id) != hashB {
		t.Fatalf("revision should restart at the lead with the new hash")
	}

	// The boss rejected revision 1, so revision 2 needs the lead again.
	testing.SetRealm(testing.NewUserRealm(boss))
	mustPanic(t, "only seat 1 (Lead)", func() { Accept(cross(cur), id, "") })

	r, _ := mustReport(id)
	if r.revision != 2 || r.history[0].hash != hashA || r.history[len(r.history)-1].hash != hashB {
		t.Fatalf("history should keep the hash of each revision: %v", r.history)
	}
}

func TestMiddleSeatCanSendBack(cur realm, t *testing.T) {
	_, id := newReport(cur)

	testing.SetRealm(testing.NewUserRealm(lead))
	SendBack(cross(cur), id, "Missing the render log")
	if StatusOf(id) != "returned" {
		t.Fatalf("the lead should be able to send a report back")
	}
}

func TestAcceptedReportIsFinal(cur realm, t *testing.T) {
	_, id := newReport(cur)
	testing.SetRealm(testing.NewUserRealm(lead))
	Forward(cross(cur), id, "")
	testing.SetRealm(testing.NewUserRealm(boss))
	Accept(cross(cur), id, "Ship it")

	mustPanic(t, "is accepted, not pending", func() { SendBack(cross(cur), id, "Changed my mind") })
	mustPanic(t, "is accepted, not pending", func() { Accept(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(worker))
	mustPanic(t, "only a returned report can be revised", func() { Revise(cross(cur), id, "Again", hashB) })
}

func TestRevisionLimit(cur realm, t *testing.T) {
	_, id := newReport(cur)
	hashes := []string{hashA, hashB}

	for i := 0; i < maxRevisions; i++ {
		testing.SetRealm(testing.NewUserRealm(lead))
		SendBack(cross(cur), id, "Again")
		testing.SetRealm(testing.NewUserRealm(worker))
		Revise(cross(cur), id, "Take", hashes[(i+1)%2])
	}
	testing.SetRealm(testing.NewUserRealm(lead))
	SendBack(cross(cur), id, "Again")
	testing.SetRealm(testing.NewUserRealm(worker))
	mustPanic(t, "reached the limit of 20 revisions", func() { Revise(cross(cur), id, "One more", hashA) })
}

func TestFileRejectsBadInput(cur realm, t *testing.T) {
	lineID := newLine(cur)
	testing.SetRealm(testing.NewUserRealm(worker))

	mustPanic(t, "line 999999 does not exist", func() { File(cross(cur), 999999, "Hi", hashA) })
	mustPanic(t, "summary is required", func() { File(cross(cur), lineID, "", hashA) })
	mustPanic(t, "the limit is 280", func() { File(cross(cur), lineID, strings.Repeat("x", maxText+1), hashA) })
	mustPanic(t, "not valid UTF-8", func() { File(cross(cur), lineID, "bad \xff byte", hashA) })
	mustPanic(t, "64 lowercase hex", func() { File(cross(cur), lineID, "Hi", "abc") })
	mustPanic(t, "64 lowercase hex", func() { File(cross(cur), lineID, "Hi", strings.ToUpper(strings.Repeat("ab", 32))) })
	mustPanic(t, "64 lowercase hex", func() { File(cross(cur), lineID, "Hi", strings.Repeat("zz", 32)) })
	mustPanic(t, "report 999999 does not exist", func() { Forward(cross(cur), 999999, "") })
}

func TestTwoSeatLine(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	lineID := CreateLine(cross(cur), "Pair", "Maker:"+worker.String()+",Checker:"+boss.String())
	testing.SetRealm(testing.NewUserRealm(worker))
	id := File(cross(cur), lineID, "Done", hashA)

	testing.SetRealm(testing.NewUserRealm(boss))
	mustPanic(t, "the top seat decides", func() { Forward(cross(cur), id, "") })
	Accept(cross(cur), id, "")
	if StatusOf(id) != "accepted" {
		t.Fatalf("a two-seat line should accept in one step")
	}
}

func TestReassign(cur realm, t *testing.T) {
	lineID, id := newReport(cur)
	lid := lineID

	testing.SetRealm(testing.NewUserRealm(lead))
	mustPanic(t, "only the owner of line", func() { Reassign(cross(cur), lineID, 1, other) })

	testing.SetRealm(testing.NewUserRealm(owner))
	mustPanic(t, "has seats 0 to 2", func() { Reassign(cross(cur), lineID, 3, other) })
	mustPanic(t, "has seats 0 to 2", func() { Reassign(cross(cur), lineID, -1, other) })
	mustPanic(t, "invalid holder address", func() { Reassign(cross(cur), lineID, 1, address("nope")) })
	mustPanic(t, "already holds seat 2", func() { Reassign(cross(cur), lineID, 1, boss) })
	mustPanic(t, "already holds seat 1", func() { Reassign(cross(cur), lineID, 1, lead) })

	Reassign(cross(cur), lineID, 1, other)
	if AwaitingOf(id) != other.String() {
		t.Fatalf("the pending report should follow the seat to its new holder")
	}
	if LineInbox(lid, lead.String()) != "" || LineInbox(lid, other.String()) != utoa(id) {
		t.Fatalf("inbox did not follow the seat: old %q new %q", LineInbox(lid, lead.String()), LineInbox(lid, other.String()))
	}

	testing.SetRealm(testing.NewUserRealm(lead))
	mustPanic(t, "only seat 1 (Lead)", func() { Forward(cross(cur), id, "") })
	testing.SetRealm(testing.NewUserRealm(other))
	Forward(cross(cur), id, "")

	r, _ := mustReport(id)
	if r.history[1].by != other {
		t.Fatalf("history should record the address that acted")
	}
	l := mustLine(lineID)
	if len(l.changes) != 1 || l.changes[0].from != lead || l.changes[0].to != other || l.changes[0].by != owner {
		t.Fatalf("the handover should be recorded: %v", l.changes)
	}
}

func TestTransferLine(cur realm, t *testing.T) {
	lineID := newLine(cur)

	testing.SetRealm(testing.NewUserRealm(other))
	mustPanic(t, "only the owner of line", func() { TransferLine(cross(cur), lineID, other) })

	testing.SetRealm(testing.NewUserRealm(owner))
	mustPanic(t, "invalid owner address", func() { TransferLine(cross(cur), lineID, address("")) })
	mustPanic(t, "already owns this line", func() { TransferLine(cross(cur), lineID, owner) })
	TransferLine(cross(cur), lineID, other)

	mustPanic(t, "only the owner of line", func() { Reassign(cross(cur), lineID, 1, owner) })
	testing.SetRealm(testing.NewUserRealm(other))
	Reassign(cross(cur), lineID, 1, owner)
}

func TestInbox(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	solo := testutils.TestAddress("inbox-worker")
	mid := testutils.TestAddress("inbox-lead")
	top := testutils.TestAddress("inbox-boss")
	seats := "Worker:" + solo.String() + ",Lead:" + mid.String() + ",Boss:" + top.String()
	lineA := CreateLine(cross(cur), "A", seats)
	lineB := CreateLine(cross(cur), "B", seats)

	testing.SetRealm(testing.NewUserRealm(solo))
	r1 := File(cross(cur), lineA, "One", hashA)
	r2 := File(cross(cur), lineB, "Two", hashA)
	r3 := File(cross(cur), lineA, "Three", hashA)

	if got, want := Inbox(mid.String()), utoa(r1)+","+utoa(r3)+","+utoa(r2); got != want {
		t.Fatalf("lead inbox = %q, want %q", got, want)
	}
	if Inbox(solo.String()) != "" || Inbox(top.String()) != "" {
		t.Fatalf("nothing should wait on the worker or the boss yet")
	}

	if got, want := LineInbox(lineA, mid.String()), utoa(r1)+","+utoa(r3); got != want {
		t.Fatalf("lead inbox on line A = %q, want %q", got, want)
	}
	mustPanicHere(t, "line 999999 does not exist", func() { LineInbox(999999, mid.String()) })

	testing.SetRealm(testing.NewUserRealm(mid))
	Forward(cross(cur), r1, "")
	SendBack(cross(cur), r2, "Redo")
	if Inbox(mid.String()) != utoa(r3) || Inbox(top.String()) != utoa(r1) || Inbox(solo.String()) != utoa(r2) {
		t.Fatalf("inboxes wrong after forward and send back")
	}

	testing.SetRealm(testing.NewUserRealm(top))
	Accept(cross(cur), r1, "")
	if Inbox(top.String()) != "" {
		t.Fatalf("an accepted report should leave every inbox")
	}
	if Inbox("not-an-address") != "" || Inbox(testutils.TestAddress("nobody").String()) != "" {
		t.Fatalf("unknown addresses should have an empty inbox")
	}
}
