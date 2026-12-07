package susucircle

import (
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

// MaxLiveCircles caps how many open or active circles one address can sit
// in at once. It keeps per-user pages small and makes spamming the listing
// with empty circles pointless.
const MaxLiveCircles = 10

// payout is one line of a circle's history: who collected which round.
type payout struct {
	round     int
	recipient address
	amount    int64
	height    int64
	at        time.Time
}

// refund records coins handed back when a circle is cancelled or an
// overdue round is resolved.
type refund struct {
	member address
	amount int64
}

// resolution records how an overdue round was closed out.
type resolution struct {
	round      int
	by         address
	at         time.Time
	height     int64
	deadline   time.Time
	defaulters []address
}

// record is one address's payment history across all circles.
type record struct {
	onTime    int
	late      int
	defaulted int
	circles   int // circles this address has been in when they started
}

func (r *record) score() int { return susu.ReliabilityScore(r.onTime, r.late, r.defaulted) }

// circle is the realm's private record of one savings circle. It is never
// returned to callers; read-only views copy out the fields they need.
type circle struct {
	id           seqid.ID
	name         string
	organiser    address
	size         int
	contribution int64
	status       susu.Status

	// roundMinutes is how long each round has to be funded; deadline is
	// when the current round is due.
	roundMinutes int
	deadline     time.Time

	// inviteOnly circles only seat addresses on invited.
	inviteOnly bool
	invited    []address

	// members is the join order, which is also the payout order.
	members []address

	// round is the round being collected, 1-based. It is 0 while the
	// circle is open and stays at the final round once completed.
	round int

	// paid[i] is true once members[i] has paid into the current round,
	// and late[i] when that payment came after the deadline.
	paid      []bool
	late      []bool
	paidCount int

	history  []payout
	refunds  []refund
	resolved *resolution

	createdAt     time.Time
	createdHeight int64
}

var (
	ids seqid.ID

	// circles holds every circle ever created, keyed by id.Binary() so
	// iteration runs in creation order.
	circles avl.Tree // string -> *circle

	// openIdx and activeIdx index the circles that are still in play, so
	// the home page never has to scan finished ones.
	openIdx   avl.Tree // string -> *circle
	activeIdx avl.Tree // string -> *circle

	// byMember lists, per address, every circle it has a seat in.
	byMember avl.Tree // address string -> []seqid.ID

	// reliability holds every address's payment record.
	reliability avl.Tree // address string -> *record

	// held is the sum of every pot currently waiting to be paid out. The
	// realm's ugnot balance must never drop below it.
	held int64

	// paidOutTotal is the lifetime sum of all pots delivered.
	paidOutTotal int64
	payoutCount  int
)

func key(id seqid.ID) string { return id.Binary() }

func getCircle(id uint64) (*circle, bool) {
	v := circles.Get(key(seqid.ID(id)))
	if v == nil {
		return nil, false
	}
	return v.(*circle), true
}

func mustGetCircle(id uint64) *circle {
	c, ok := getCircle(id)
	if !ok {
		panic("susucircle: no circle with id " + strconv.FormatUint(id, 10))
	}
	return c
}

// memberIndex returns addr's seat in c (0-based), or -1.
func (c *circle) memberIndex(addr address) int {
	for i, m := range c.members {
		if m == addr {
			return i
		}
	}
	return -1
}

// pot is what the circle currently holds for the round being collected.
func (c *circle) pot() int64 {
	return int64(c.paidCount) * c.contribution
}

// recipient is the member who collects the current round, if any.
func (c *circle) recipient() (address, bool) {
	if c.status != susu.StatusActive {
		return "", false
	}
	idx, err := susu.RecipientIndex(c.round, c.size)
	if err != nil {
		return "", false
	}
	return c.members[idx], true
}

// setStatus moves c to a new status and keeps the open/active indexes in
// step with it.
func (c *circle) setStatus(s susu.Status) {
	k := key(c.id)
	openIdx.Remove(k)
	activeIdx.Remove(k)
	switch s {
	case susu.StatusOpen:
		openIdx.Set(k, c)
	case susu.StatusActive:
		activeIdx.Set(k, c)
	}
	c.status = s
}

func circlesOf(addr address) []seqid.ID {
	v := byMember.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.([]seqid.ID)
}

// liveCount counts addr's seats in circles that are open or active.
func liveCount(addr address) int {
	n := 0
	for _, id := range circlesOf(addr) {
		c := mustGetCircle(uint64(id))
		if c.status == susu.StatusOpen || c.status == susu.StatusActive {
			n++
		}
	}
	return n
}

func indexMember(addr address, id seqid.ID) {
	list := circlesOf(addr)
	// Build a fresh slice rather than appending in place, so no two
	// stored lists can ever share a backing array.
	next := make([]seqid.ID, len(list), len(list)+1)
	copy(next, list)
	byMember.Set(addr.String(), append(next, id))
}

func unindexMember(addr address, id seqid.ID) {
	list := circlesOf(addr)
	next := make([]seqid.ID, 0, len(list))
	for _, x := range list {
		if x != id {
			next = append(next, x)
		}
	}
	if len(next) == 0 {
		byMember.Remove(addr.String())
		return
	}
	byMember.Set(addr.String(), next)
}

// num is the circle's id as people type it: "1", "2", ...
func (c *circle) num() string { return strconv.FormatUint(uint64(c.id), 10) }

// isInvited reports whether addr is on c's allowlist.
func (c *circle) isInvited(addr address) bool {
	for _, a := range c.invited {
		if a == addr {
			return true
		}
	}
	return false
}

// openRound starts collecting the given round, with a fresh deadline.
func (c *circle) openRound(round int, now time.Time) {
	c.round = round
	c.paid = make([]bool, c.size)
	c.late = make([]bool, c.size)
	c.paidCount = 0
	c.deadline = susu.RoundDeadline(now, c.roundMinutes)
}

// recordOf returns addr's reliability record, creating it on first use.
func recordOf(addr address) *record {
	if v := reliability.Get(addr.String()); v != nil {
		return v.(*record)
	}
	r := &record{}
	reliability.Set(addr.String(), r)
	return r
}

// peekRecord returns a copy of addr's record without creating one.
func peekRecord(addr address) record {
	if v := reliability.Get(addr.String()); v != nil {
		return *(v.(*record))
	}
	return record{}
}
