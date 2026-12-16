// Package sixbells matches volunteers to six consecutive UTC shifts.
package sixbells

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const limit = 12
const dateLayout = "2006-01-02"

type board struct {
	day    string
	start  int64
	host   address
	people []address
	masks  []string
}

var rooms = avl.NewTree()

func lookup(id int) *board {
	b, _ := rooms.Get(strconv.Itoa(id)).(*board)
	return b
}

func (b *board) locked() bool {
	return time.Now().Unix() >= b.start
}

// Open creates a public volunteer roster for a future UTC day.
// No organizer can edit someone else's offer or lock the board early.
func Open(cur realm, day string) int {
	if !cur.Previous().IsUserCall() || len(unsafe.OriginSend()) != 0 {
		panic("call directly without attaching coins")
	}
	if len(day) != 10 {
		panic("use YYYY-MM-DD")
	}
	start, err := time.Parse(dateLayout, day)
	now := time.Now().Unix()
	if err != nil || start.Format(dateLayout) != day || start.Unix() <= now || start.Unix() > now+366*86400 {
		panic("choose a future UTC day within one year")
	}
	id := rooms.Size() + 1
	host := cur.Previous().Address()
	rooms.Set(strconv.Itoa(id), &board{day: day, start: start.Unix(), host: host})
	chain.Emit("RoomOpened", "room", strconv.Itoa(id), "host", host.String(), "day", day)
	return id
}

// Offer replaces only the direct caller's six bits. 000000 withdraws.
func Offer(cur realm, room int, windows string) {
	if !cur.Previous().IsUserCall() || len(unsafe.OriginSend()) != 0 {
		panic("call directly without attaching coins")
	}
	b := lookup(room)
	if b == nil || b.locked() {
		panic("unknown or locked room")
	}
	if !valid(windows) {
		panic("offer six binary digits in UTC order")
	}
	who := cur.Previous().Address()
	n := len(b.people)
	i := 0
	for i < n && b.people[i] != who {
		i++
	}
	switch {
	case i == n && windows == empty:
		panic("no active offer to withdraw")
	case i == n:
		if n == limit {
			panic("room full")
		}
		b.people = append(b.people, who)
		b.masks = append(b.masks, windows)
	case windows == empty:
		copy(b.people[i:], b.people[i+1:])
		copy(b.masks[i:], b.masks[i+1:])
		b.people = b.people[:n-1]
		b.masks = b.masks[:n-1]
	default:
		b.masks[i] = windows
	}
	chain.Emit("Availability", "room", strconv.Itoa(room), "who", who.String(), "windows", windows)
}

// Audit returns coverage and the six positions where one new volunteer
// can increase it. The mask remains a mathematical diagnosis after lock.
func Audit(room int) (int, string, bool) {
	b := lookup(room)
	if b == nil {
		panic("unknown room")
	}
	s := solve(b.masks)
	return s.total, s.need, b.locked()
}

// Shift returns the account covering a one-based bell or "" for a gap.
func Shift(room, bell int) address {
	b := lookup(room)
	if b == nil || bell < 1 || bell > bells {
		panic("unknown room or bell")
	}
	p := solve(b.masks).staff[bell-1]
	if p == 0 {
		return ""
	}
	return b.people[p-1]
}
