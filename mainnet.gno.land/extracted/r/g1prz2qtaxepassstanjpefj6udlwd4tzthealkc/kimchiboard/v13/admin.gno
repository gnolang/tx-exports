package kimchiboard

import (
	"chain"
	"strconv"
	"time"
)

// Admin powers and how they are limited.
//
// The admin manages the reporter set, the quorum and the history length.
// Changes that could let the admin push numbers through (adding a reporter,
// lowering the quorum) wait ChangeDelay seconds in a public queue, shown on
// the reporters page, before they take effect; anyone can apply a change once
// it is due, and every report applies due changes first. Changes that only
// make the board stricter or smaller (removing a reporter, raising the
// quorum, keeping fewer rounds) take effect at once. While the board has
// never accepted a report, every change takes effect at once, so it can be
// set up in one sitting. The admin key itself moves in two steps: the admin
// proposes a new address, which must accept.

// ChangeDelay is how long a queued change waits: one hour, six rounds.
const ChangeDelay int64 = 3600

// maxPending bounds the change queue.
const maxPending = 16

var (
	admin        address = "g1prz2qtaxepassstanjpefj6udlwd4tzthealkc"
	pendingAdmin address
	pending      []*Change
	nextChange   = 1
)

// Change is a queued admin change.
type Change struct {
	ID      int
	Kind    string // "add" or "quorum"
	Addr    address
	Name    string
	Sources string
	N       int
	Due     int64 // unix seconds
}

func mustAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("only the admin can do this")
	}
}

// Admin returns the admin address and the address it was offered to, if any.
func Admin() (current, proposed address) { return admin, pendingAdmin }

// ProposeAdmin offers the admin role to next, which takes it with AcceptAdmin.
func ProposeAdmin(cur realm, next address) {
	mustAdmin(cur)
	if !next.IsValid() {
		panic("invalid address")
	}
	pendingAdmin = next
	chain.Emit("AdminProposed", "next", next.String())
}

// AcceptAdmin makes the proposed address the admin.
func AcceptAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	who := cur.Previous().Address()
	if pendingAdmin == "" || who != pendingAdmin {
		panic("only the proposed admin can accept")
	}
	admin, pendingAdmin = who, ""
	chain.Emit("AdminChanged", "admin", who.String())
}

// AddReporter registers a reporting key, or re-activates or renames it. Once
// the board has accepted a report, this waits ChangeDelay in the queue and
// returns the change id; otherwise it applies at once and returns 0.
func AddReporter(cur realm, addr address, name, sources string) int {
	mustAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if len(name) == 0 || len(name) > 32 || len(sources) > 120 {
		panic("name must be 1 to 32 bytes, sources at most 120")
	}
	if v := reporters.Get(addr.String()); v != nil {
		r := v.(*Reporter)
		if r.Active && r.Name == name && r.Sources == sources {
			return 0 // nothing to change
		}
	}
	c := &Change{Kind: "add", Addr: addr, Name: name, Sources: sources}
	return queueOrApply(c)
}

// RemoveReporter deactivates a reporting key at once. Its past reports stay.
func RemoveReporter(cur realm, addr address) {
	mustAdmin(cur)
	v := reporters.Get(addr.String())
	if v == nil {
		panic("unknown reporter")
	}
	v.(*Reporter).Active = false
	// a queued add or rename of this key must not bring it back later
	var keep []*Change
	for _, c := range pending {
		if !(c.Kind == "add" && c.Addr == addr) {
			keep = append(keep, c)
		}
	}
	pending = keep
	// and its report in the round in progress stops counting now
	// its report stops counting in the round in progress, unless that round
	// is already confirmed or has ended: a confirmed round's values are only
	// moved by further reports, never by an admin action
	if current != nil && !current.Confirmed && time.Now().Unix() < RoundTime(current.ID+1) {
		for i := range current.Reports {
			if current.Reports[i].Reporter == addr {
				current.Reports[i].Excluded = true
			}
		}
		recompute(current)
		if current.Confirmed && current.ID > latestConfirmed {
			latestConfirmed = current.ID
		}
	}
	chain.Emit("ReporterRemoved", "addr", addr.String())
}

// SetQuorum sets how many reports confirm a round. Raising it applies at
// once; lowering it waits ChangeDelay. It returns the change id or 0.
func SetQuorum(cur realm, n int) int {
	mustAdmin(cur)
	if n < 1 || n > 16 {
		panic("quorum must be between 1 and 16")
	}
	if n >= quorum {
		// a queued lower quorum must not undo this raise later
		var keep []*Change
		for _, c := range pending {
			if c.Kind != "quorum" {
				keep = append(keep, c)
			}
		}
		pending = keep
		quorum = n
		chain.Emit("QuorumSet", "quorum", strconv.Itoa(n))
		return 0
	}
	return queueOrApply(&Change{Kind: "quorum", N: n})
}

// SetKeepRounds sets how many rounds the history keeps, between RawRounds
// and MaxKeepRounds. A smaller number takes effect as new rounds start.
func SetKeepRounds(cur realm, n int) {
	mustAdmin(cur)
	if n < RawRounds || n > MaxKeepRounds {
		panic("keep rounds must be between " + strconv.Itoa(RawRounds) + " and " + strconv.Itoa(MaxKeepRounds))
	}
	keepRounds = n
	chain.Emit("KeepRoundsSet", "rounds", strconv.Itoa(n))
}

// CancelChange drops a queued change.
func CancelChange(cur realm, id int) {
	mustAdmin(cur)
	var keep []*Change
	for _, c := range pending {
		if c.ID != id {
			keep = append(keep, c)
		}
	}
	if len(keep) == len(pending) {
		panic("no queued change " + strconv.Itoa(id))
	}
	pending = keep
	chain.Emit("ChangeCancelled", "id", strconv.Itoa(id))
}

// ApplyChanges applies every queued change that is due. Anyone can call it.
// It returns how many changes it applied.
func ApplyChanges(cur realm) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	return applyDue(time.Now().Unix())
}

func queueOrApply(c *Change) int {
	if len(order) == 0 {
		apply(c)
		return 0
	}
	if len(pending) >= maxPending {
		panic("the change queue is full")
	}
	c.ID = nextChange
	nextChange++
	c.Due = time.Now().Unix() + ChangeDelay
	pending = append(pending, c)
	chain.Emit("ChangeQueued", "id", strconv.Itoa(c.ID), "kind", c.Kind, "due", strconv.FormatInt(c.Due, 10))
	return c.ID
}

func applyDue(now int64) int {
	n := 0
	var keep []*Change
	for _, c := range pending {
		if now >= c.Due {
			apply(c)
			n++
		} else {
			keep = append(keep, c)
		}
	}
	if n > 0 {
		pending = keep
	}
	return n
}

func apply(c *Change) {
	switch c.Kind {
	case "add":
		if v := reporters.Get(c.Addr.String()); v != nil {
			r := v.(*Reporter)
			if !r.Active {
				// re-adding a removed key is a fresh start: not benched, no runs.
				// A rename or new sources for an active key keeps its bench.
				r.Benched, r.StarRun, r.CleanRun = false, 0, 0
			}
			r.Name, r.Sources, r.Active = c.Name, c.Sources, true
		} else {
			reporters.Set(c.Addr.String(), &Reporter{Addr: c.Addr, Name: c.Name, Sources: c.Sources, Active: true})
		}
		chain.Emit("ReporterAdded", "addr", c.Addr.String(), "name", c.Name)
	case "quorum":
		quorum = c.N
		chain.Emit("QuorumSet", "quorum", strconv.Itoa(c.N))
	}
}
