// Package stool is a board of short-lived tables.
// The account that signs a call is the person who sits, writes, or hosts.
// Display names are read from the nametag realm when the page is rendered.
package stool

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stoolrules"
	"gno.land/p/nt/avl/v0"
)

const (
	errDirect    = "direct calls only"
	errMissing   = "table not found"
	errBadID     = "not a table id"
	errSeated    = "already seated"
	errFull      = "table is full"
	errNotSeated = "not seated"
	errHostLeave = "host cannot leave; close the table"
	errHostOnly  = "only the host can do that"
	errKickHost  = "cannot kick the host"
	errNotHere   = "that person is not seated"
	errBoardFull = "this board is full"
	errAddr      = "not a gno address"
	errKicked    = "you were asked to leave this table"
	errCleared   = "cleared"
)

type seat struct {
	addr address
	at   int64
}

type note struct {
	author address
	body   string
	at     int64
}

type table struct {
	id       int
	host     address
	topic    string
	capacity int
	opened   int64
	deadline int64
	closed   bool
	closedAt int64
	seats    []seat
	notes    []note
	kicked   []address
}

var (
	nextID int
	byID   avl.Tree // id key -> *table. Ids are never reused.
)

// Open starts a table and sits the caller in the first seat.
// topic is plain text, 8 to 80 characters. seats includes the host and is
// 2 to 8. minutes is how long the table stays open, from 15 to 240.
// The returned string is the table id.
func Open(cur realm, topic string, seats int, minutes int) string {
	caller := mustUser(cur)
	id, err := applyOpen(caller, topic, seats, minutes, time.Now().Unix())
	if err != "" {
		panic(err)
	}
	chain.Emit(
		"TableOpened",
		"id", id,
		"host", caller.String(),
		"topic", topic,
		"seats", strconv.Itoa(seats),
		"minutes", strconv.Itoa(minutes),
	)
	return id
}

// Join sits the caller at an open table. The id is the string Open returned.
func Join(cur realm, id string) {
	caller := mustUser(cur)
	if err := applyJoin(caller, id, time.Now().Unix()); err != "" {
		panic(err)
	}
	chain.Emit("SeatJoined", "id", id, "addr", caller.String())
}

// Leave frees the caller's seat. The host cannot leave; they close the table.
func Leave(cur realm, id string) {
	caller := mustUser(cur)
	if err := applyLeave(caller, id, time.Now().Unix()); err != "" {
		panic(err)
	}
	chain.Emit("SeatLeft", "id", id, "addr", caller.String())
}

// Write adds a note. Only someone seated at an open table can write.
func Write(cur realm, id string, body string) {
	caller := mustUser(cur)
	if err := applyWrite(caller, id, body, time.Now().Unix()); err != "" {
		panic(err)
	}
	chain.Emit("NoteWritten", "id", id, "author", caller.String())
}

// Close ends the table now. Only the host can close it.
func Close(cur realm, id string) {
	caller := mustUser(cur)
	if err := applyClose(caller, id, time.Now().Unix()); err != "" {
		panic(err)
	}
	chain.Emit("TableClosed", "id", id, "by", caller.String())
}

// Kick removes a seated person. Only the host can kick, and not themselves.
// who is the g1 address of the person to remove.
func Kick(cur realm, id string, who string) {
	caller := mustUser(cur)
	addr := address(who)
	if !addr.IsValid() {
		panic(errAddr)
	}
	if err := applyKick(caller, id, addr, time.Now().Unix()); err != "" {
		panic(err)
	}
	chain.Emit("SeatKicked", "id", id, "who", addr.String(), "by", caller.String())
}

// Extend pushes the deadline out by minutes. Only the host can extend, and
// the new deadline cannot pass 240 minutes after the table opened.
func Extend(cur realm, id string, minutes int) {
	caller := mustUser(cur)
	deadline, err := applyExtend(caller, id, minutes, time.Now().Unix())
	if err != "" {
		panic(err)
	}
	chain.Emit("TableExtended", "id", id, "minutes", strconv.Itoa(minutes), "deadline", strconv.FormatInt(deadline, 10))
}

func applyOpen(caller address, topic string, seats, minutes int, now int64) (string, string) {
	if msg := stoolrules.ValidateTopic(topic); msg != "" {
		return "", msg
	}
	if msg := stoolrules.ValidateSeats(seats); msg != "" {
		return "", msg
	}
	if msg := stoolrules.ValidateMinutes(minutes); msg != "" {
		return "", msg
	}
	if err := makeRoom(now); err != "" {
		return "", err
	}
	open := 0
	each(func(t *table) bool {
		if t.host == caller && !isCooled(t, now) {
			open++
		}
		return false
	})
	if open >= stoolrules.MaxOpenPerHost {
		return "", stoolrules.HostCapMessage()
	}
	nextID++
	byID.Set(idKey(nextID), &table{
		id:       nextID,
		host:     caller,
		topic:    topic,
		capacity: seats,
		opened:   now,
		deadline: stoolrules.Deadline(now, minutes),
		seats:    []seat{{addr: caller, at: now}},
	})
	return strconv.Itoa(nextID), ""
}

func applyJoin(caller address, id string, now int64) string {
	t, err := live(id, now)
	if err != "" {
		return err
	}
	if seated(t, caller) {
		return errSeated
	}
	if wasKicked(t, caller) {
		return errKicked
	}
	if len(t.seats) >= t.capacity {
		return errFull
	}
	t.seats = append(t.seats, seat{addr: caller, at: now})
	return ""
}

func applyLeave(caller address, id string, now int64) string {
	t, err := live(id, now)
	if err != "" {
		return err
	}
	if t.host == caller {
		return errHostLeave
	}
	if !seated(t, caller) {
		return errNotSeated
	}
	t.seats = without(t.seats, caller)
	return ""
}

func applyWrite(caller address, id, body string, now int64) string {
	t, err := live(id, now)
	if err != "" {
		return err
	}
	if msg := stoolrules.ValidateNote(body); msg != "" {
		return msg
	}
	if !seated(t, caller) {
		return errNotSeated
	}
	if len(t.notes) >= stoolrules.MaxNotes {
		return notesFull()
	}
	t.notes = append(t.notes, note{author: caller, body: body, at: now})
	return ""
}

func applyClose(caller address, id string, now int64) string {
	t, err := live(id, now)
	if err != "" {
		return err
	}
	if t.host != caller {
		return errHostOnly
	}
	t.closed = true
	t.closedAt = now
	return ""
}

func applyKick(caller address, id string, who address, now int64) string {
	t, err := live(id, now)
	if err != "" {
		return err
	}
	if t.host != caller {
		return errHostOnly
	}
	if who == t.host {
		return errKickHost
	}
	if !seated(t, who) {
		return errNotHere
	}
	t.seats = without(t.seats, who)
	if !wasKicked(t, who) {
		t.kicked = append(t.kicked, who)
	}
	return ""
}

func applyExtend(caller address, id string, minutes int, now int64) (int64, string) {
	t, err := live(id, now)
	if err != "" {
		return 0, err
	}
	if t.host != caller {
		return 0, errHostOnly
	}
	next, msg := stoolrules.ExtendDeadline(t.opened, t.deadline, now, minutes)
	if msg != "" {
		return 0, msg
	}
	t.deadline = next
	return next, ""
}

func live(id string, now int64) (*table, string) {
	t, err := lookup(id)
	if err != "" {
		return nil, err
	}
	if isCooled(t, now) {
		return nil, stoolrules.ErrNotOpen
	}
	return t, ""
}

func lookup(id string) (*table, string) {
	n, err := parseID(id)
	if err != "" {
		return nil, err
	}
	if v := byID.Get(idKey(n)); v != nil {
		return v.(*table), ""
	}
	// Ids are issued 1..nextID with no gaps, and a removed id is never reused.
	if n <= nextID {
		return nil, errCleared
	}
	return nil, errMissing
}

// makeRoom drops the oldest cooled tables until one more table fits.
// Open tables stay. If every stored table is still open, the board is full.
func makeRoom(now int64) string {
	for byID.Size() >= stoolrules.MaxTables {
		id := oldestCooled(now)
		if id == 0 {
			return errBoardFull
		}
		byID.Remove(idKey(id))
		chain.Emit("TableCleared", "id", strconv.Itoa(id))
	}
	return ""
}

func oldestCooled(now int64) int {
	bestID := 0
	var bestEnded int64
	each(func(t *table) bool {
		if !isCooled(t, now) {
			return false
		}
		endedAt := t.deadline
		if t.closed {
			endedAt = t.closedAt
		}
		if bestID == 0 || endedAt < bestEnded || (endedAt == bestEnded && t.id < bestID) {
			bestID = t.id
			bestEnded = endedAt
		}
		return false
	})
	return bestID
}

func each(fn func(*table) bool) {
	byID.Iterate("", "", func(_ string, value any) bool {
		return fn(value.(*table))
	})
}

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func wasKicked(t *table, addr address) bool {
	for _, k := range t.kicked {
		if k == addr {
			return true
		}
	}
	return false
}

func parseID(id string) (int, string) {
	n, err := strconv.Atoi(id)
	if err != nil || n <= 0 || strconv.Itoa(n) != id {
		return 0, errBadID
	}
	return n, ""
}

func seated(t *table, addr address) bool {
	for _, s := range t.seats {
		if s.addr == addr {
			return true
		}
	}
	return false
}

func without(seats []seat, addr address) []seat {
	next := make([]seat, 0, len(seats))
	for _, s := range seats {
		if s.addr != addr {
			next = append(next, s)
		}
	}
	return next
}

func isCooled(t *table, now int64) bool {
	return stoolrules.Cooled(t.closed, t.deadline, now)
}

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errDirect)
	}
	return prev.Address()
}

func notesFull() string {
	return "this table already has " + strconv.Itoa(stoolrules.MaxNotes) + " notes"
}
