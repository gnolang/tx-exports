package stool

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"
)

func alice() address {
	return address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
}

func bob() address {
	return address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
}

func cara() address {
	return address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
}

func reset() {
	nextID = 0
	byID = avl.Tree{}
}

func TestOpenJoinLeaveAndWrite(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	if _, err := applyOpen(alice(), "short", 4, 30, now); err != stoolrules.ErrTopicLen {
		t.Fatal(err)
	}
	if _, err := applyOpen(alice(), "review my realm", 1, 30, now); err != stoolrules.ErrSeats {
		t.Fatal(err)
	}
	if _, err := applyOpen(alice(), "review my realm", 4, 10, now); err != stoolrules.ErrMinutes {
		t.Fatal(err)
	}
	id, err := applyOpen(alice(), "review my realm", 2, 30, now)
	if err != "" || id != "1" {
		t.Fatalf("open %s %q", id, err)
	}
	if applyJoin(alice(), id, now) != errSeated {
		t.Fatal("host already seated")
	}
	if applyJoin(bob(), "nope", now) != errBadID {
		t.Fatal("bad id")
	}
	if applyJoin(bob(), "99", now) != errMissing {
		t.Fatal("missing")
	}
	if applyJoin(bob(), id, now) != "" {
		t.Fatal("bob join")
	}
	if applyJoin(cara(), id, now) != errFull {
		t.Fatal("full")
	}
	if applyWrite(cara(), id, "hello note", now) != errNotSeated {
		t.Fatal("stranger note")
	}
	if applyWrite(bob(), id, "", now) != stoolrules.ErrNoteLen {
		t.Fatal("empty note")
	}
	if applyWrite(bob(), id, "I can stay.", now) != "" {
		t.Fatal("note")
	}
	if applyLeave(alice(), id, now) != errHostLeave {
		t.Fatal("host leave")
	}
	if applyLeave(cara(), id, now) != errNotSeated {
		t.Fatal("stranger leave")
	}
	if applyLeave(bob(), id, now) != "" {
		t.Fatal("bob leave")
	}
	if applyJoin(bob(), id, now) != "" {
		t.Fatal("a guest who left can sit again")
	}
	if applyLeave(bob(), id, now) != "" {
		t.Fatal("bob leave again")
	}
	if applyJoin(cara(), id, now) != "" {
		t.Fatal("cara takes the freed seat")
	}
	if applyJoin(bob(), id, now) != errFull {
		t.Fatal("still full")
	}
}

func TestHostPowers(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	id, err := applyOpen(alice(), "review my realm", 4, 15, now)
	if err != "" {
		t.Fatal(err)
	}
	if applyJoin(bob(), id, now) != "" {
		t.Fatal("join")
	}
	if applyKick(bob(), id, alice(), now) != errHostOnly {
		t.Fatal("guest kick")
	}
	if applyKick(alice(), id, alice(), now) != errKickHost {
		t.Fatal("kick host")
	}
	if applyKick(alice(), id, cara(), now) != errNotHere {
		t.Fatal("kick absent")
	}
	if applyClose(bob(), id, now) != errHostOnly {
		t.Fatal("guest close")
	}
	if _, err := applyExtend(bob(), id, 15, now); err != errHostOnly {
		t.Fatal("guest extend")
	}
	deadline, err := applyExtend(alice(), id, 15, now)
	if err != "" || deadline != now+30*60 {
		t.Fatalf("extend %d %q", deadline, err)
	}
	if _, err := applyExtend(alice(), id, 240, now); err != stoolrules.ErrLife {
		t.Fatalf("life %q", err)
	}
	if applyKick(alice(), id, bob(), now) != "" {
		t.Fatal("kick")
	}
	if applyJoin(bob(), id, now) != errKicked {
		t.Fatal("kicked guest sat back down")
	}
	if applyClose(alice(), id, now+10) != "" {
		t.Fatal("close")
	}
	if applyJoin(cara(), id, now+10) != stoolrules.ErrNotOpen {
		t.Fatal("join after close")
	}
	if applyWrite(bob(), id, "too late", now+10) != stoolrules.ErrNotOpen {
		t.Fatal("write after close")
	}
	if applyClose(alice(), id, now+10) != stoolrules.ErrNotOpen {
		t.Fatal("double close")
	}
}

func TestExpiryAndHostCap(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	id, err := applyOpen(alice(), "review my realm", 2, 15, now)
	if err != "" {
		t.Fatal(err)
	}
	if applyJoin(bob(), id, now+15*60) != stoolrules.ErrNotOpen {
		t.Fatal("join at deadline")
	}
	if applyJoin(bob(), id, now+15*60-1) != "" {
		t.Fatal("join one second early")
	}

	reset()
	for i := 0; i < stoolrules.MaxOpenPerHost; i++ {
		topic := "table number " + itoa(i)
		if _, err := applyOpen(alice(), topic, 2, 30, now); err != "" {
			t.Fatal(err)
		}
	}
	if _, err := applyOpen(alice(), "one table more", 2, 30, now); err != stoolrules.HostCapMessage() {
		t.Fatalf("cap %q", err)
	}
	if applyClose(alice(), "1", now) != "" {
		t.Fatal("close one")
	}
	if _, err := applyOpen(alice(), "one table more", 2, 30, now); err != "" {
		t.Fatalf("after close %q", err)
	}
	// A cooled-by-time table does not count toward the host cap.
	reset()
	if _, err := applyOpen(alice(), "review my realm", 2, 15, now); err != "" {
		t.Fatal(err)
	}
	if _, err := applyOpen(alice(), "review my realm", 2, 15, now); err != "" {
		t.Fatal(err)
	}
	if _, err := applyOpen(alice(), "review my realm", 2, 15, now); err != "" {
		t.Fatal(err)
	}
	later := now + 15*60
	if _, err := applyOpen(alice(), "after they cool", 2, 15, later); err != "" {
		t.Fatalf("cooled cap %q", err)
	}
}

func TestBoardFullAndNotes(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	for i := 0; i < stoolrules.MaxTables; i++ {
		closedAt := now + int64(i)
		closed := true
		deadline := now + 60
		if i == 1 {
			// id 2 is still open and must survive a clear-out.
			closed = false
			deadline = now + 10_000
			closedAt = 0
		}
		storeTable(&table{
			id:       i + 1,
			host:     alice(),
			topic:    "filled already",
			capacity: 2,
			opened:   now,
			deadline: deadline,
			closed:   closed,
			closedAt: closedAt,
			seats:    []seat{{addr: alice(), at: now}},
		})
	}
	nextID = stoolrules.MaxTables
	id, err := applyOpen(bob(), "review my realm", 2, 15, now)
	if err != "" || id != "401" {
		t.Fatalf("open after clear %s %q", id, err)
	}
	if byID.Size() != stoolrules.MaxTables {
		t.Fatalf("size %d", byID.Size())
	}
	if byID.Get(idKey(1)) != nil {
		t.Fatal("oldest closed table was kept")
	}
	if byID.Get(idKey(2)) == nil {
		t.Fatal("open table was cleared")
	}
	if _, err := lookup("1"); err != errCleared {
		t.Fatalf("pruned link %q", err)
	}
	if !strings.Contains(renderTable("1", now), "This table has closed and was cleared.") {
		t.Fatal(renderTable("1", now))
	}
	if _, err := lookup("402"); err != errMissing {
		t.Fatalf("future id %q", err)
	}
	if _, err := lookup(id); err != "" {
		t.Fatal("new table missing")
	}

	reset()
	for i := 0; i < stoolrules.MaxTables; i++ {
		storeTable(&table{
			id:       i + 1,
			host:     address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"),
			topic:    "still open now",
			capacity: 2,
			opened:   now,
			deadline: now + 10_000,
			seats:    []seat{{addr: alice(), at: now}},
		})
	}
	nextID = stoolrules.MaxTables
	if _, err := applyOpen(bob(), "review my realm", 2, 15, now); err != errBoardFull {
		t.Fatalf("open board %q", err)
	}
	if byID.Size() != stoolrules.MaxTables {
		t.Fatal("open tables were cleared")
	}

	reset()
	id, err = applyOpen(alice(), "review my realm", 2, 30, now)
	if err != "" {
		t.Fatal(err)
	}
	for i := 0; i < stoolrules.MaxNotes; i++ {
		if err := applyWrite(alice(), id, "note "+itoa(i), now); err != "" {
			t.Fatal(err)
		}
	}
	if err := applyWrite(alice(), id, "one more note", now); err != notesFull() {
		t.Fatalf("notes %q", err)
	}
}

func TestRenderAndNametag(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice()))
	if nametag.Of(alice()) != "" {
		nametag.Clear(cross(cur))
	}
	id := Open(cross(cur), "review my realm", 4, 30)
	page := Render("table/" + id)
	if !strings.Contains(page, "**Open**") || !strings.Contains(page, "review my realm") {
		t.Fatal(page)
	}
	if !strings.Contains(page, "(host)") || !strings.Contains(page, "*empty*") {
		t.Fatal(page)
	}
	if !strings.Contains(page, "g1jg8m...sqf5") {
		t.Fatal(page)
	}
	if !strings.Contains(page, "$help&func=Join&id="+id) {
		t.Fatal(page)
	}
	nametag.Set(cross(cur), "Ada")
	page = Render("table/" + id)
	if !strings.Contains(page, "[Ada](") {
		t.Fatal(page)
	}
	Write(cross(cur), id, "Bring a question.")
	page = Render("/table/" + id)
	if !strings.Contains(page, "Bring a question.") {
		t.Fatal(page)
	}
	home := Render("")
	if !strings.Contains(home, "review my realm") || strings.Contains(home, "That path is not") {
		t.Fatal(home)
	}
	if !strings.Contains(home, "A host can keep 3 open tables.") {
		t.Fatal("rules missing")
	}
	who := Render("who/" + alice().String())
	if !strings.Contains(who, "# Ada") || !strings.Contains(who, "review my realm") {
		t.Fatal(who)
	}
	if !strings.Contains(Render("who/nope"), "not a gno address") {
		t.Fatal("bad who")
	}
	if !strings.Contains(Render("table/nope"), "not a table id") {
		t.Fatal("bad table")
	}
	if !strings.Contains(Render("table/99"), "No table with that id") {
		t.Fatal("missing table")
	}
	if !strings.Contains(Render("nope"), "not a table or a person") {
		t.Fatal("bad path")
	}

	testing.SetRealm(testing.NewUserRealm(bob()))
	Join(cross(cur), id)
	Write(cross(cur), id, "I am in.")
	if !strings.Contains(Render("table/"+id), "I am in.") {
		t.Fatal(Render("table/" + id))
	}
	guest := Render("who/" + bob().String())
	if !strings.Contains(guest, "review my realm") || !strings.Contains(guest, "No tables hosted") {
		t.Fatal(guest)
	}

	testing.SetRealm(testing.NewUserRealm(alice()))
	Close(cross(cur), id)
	closed := Render("table/" + id)
	if !strings.Contains(closed, "**Closed**") || !strings.Contains(closed, "This table is not open.") {
		t.Fatal(closed)
	}
	home = Render("")
	if !strings.Contains(home, "No open tables.") || !strings.Contains(home, "review my realm") {
		t.Fatal(home)
	}
}

func TestBlockTimeCoolsTheTable(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice()))
	id := Open(cross(cur), "time check topic", 2, 15)
	if !strings.Contains(Render("table/"+id), "**Open**") {
		t.Fatal(Render("table/" + id))
	}
	// 15 minutes is 900 seconds, and SkipHeights adds 5 seconds per height.
	testing.SkipHeights(180)
	cooled := Render("table/" + id)
	if !strings.Contains(cooled, "**Cooled**") {
		t.Fatalf("now=%d page=%s", time.Now().Unix(), cooled)
	}
	if strings.Contains(cooled, "$help&func=Join") {
		t.Fatal("cooled table still offers join")
	}
}

func TestHomeOrdersSoonestFirst(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	if _, err := applyOpen(alice(), "later table", 2, 60, now); err != "" {
		t.Fatal(err)
	}
	if _, err := applyOpen(bob(), "sooner table", 2, 15, now); err != "" {
		t.Fatal(err)
	}
	home := renderHome(now)
	sooner := strings.Index(home, "sooner table")
	later := strings.Index(home, "later table")
	if sooner < 0 || later < 0 || sooner > later {
		t.Fatalf("sooner=%d later=%d\n%s", sooner, later, home)
	}
}

func TestHomeRenderFullBoard(t *testing.T) {
	reset()
	now := int64(1_700_000_000)
	for i := 0; i < stoolrules.MaxTables; i++ {
		id := i + 1
		storeTable(&table{
			id:       id,
			host:     alice(),
			topic:    "board table " + itoa(id),
			capacity: 2,
			opened:   now,
			deadline: now + int64(stoolrules.MaxTables-i),
			seats:    []seat{{addr: alice(), at: now}},
		})
	}
	nextID = stoolrules.MaxTables
	sortSteps = 0
	page := renderHome(now)
	// 400 * log2(400) is about 3600. The old home sort did a linear scan
	// inside each comparison, so this ceiling also fails that version.
	// On gno v1.8.1-rc.1 this test, storing 400 tables and rendering,
	// used about 255e6 gas. A gnoweb query may spend up to 3e9.
	if sortSteps > 20000 {
		t.Fatalf("home sort comparisons %d", sortSteps)
	}
	soonest := strings.Index(page, ":table/"+itoa(stoolrules.MaxTables))
	next := strings.Index(page, ":table/"+itoa(stoolrules.MaxTables-1))
	if soonest < 0 || next < 0 || soonest > next {
		t.Fatalf("order soon=%d next=%d steps=%d", soonest, next, sortSteps)
	}
	if !strings.Contains(page, "Showing 20 of 400 open tables.") {
		t.Fatal(page)
	}
}

func storeTable(t *table) {
	byID.Set(idKey(t.id), t)
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var digits [20]byte
	i := len(digits)
	for n > 0 {
		i--
		digits[i] = byte('0' + n%10)
		n /= 10
	}
	return string(digits[i:])
}
