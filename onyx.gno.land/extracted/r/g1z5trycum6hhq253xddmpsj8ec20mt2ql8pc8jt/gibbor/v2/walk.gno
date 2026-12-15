package gibbor

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Safe walks cover the minutes *before* an emergency.
//
// You start a check-in timer ("walk me home, 20 min"). If you check in before
// the deadline, nothing happens. If you don't — because your phone was taken,
// or you never got the chance to press SOS — your guardians see the walk turn
// OVERDUE on their inbox, and any of them can escalate it into a real SOS
// with one transaction. The deadline is enforced by block time, so nobody
// (not even Gibbor) has to be online watching a clock.

const (
	MinWalkMinutes = 5
	MaxWalkMinutes = 240
	MaxWalkTotal   = 8 * time.Hour
)

// Walk outcomes.
const (
	WalkOpen      = ""
	WalkArrived   = "arrived"
	WalkEscalated = "escalated"
)

var (
	walks           = avl.NewTree() // walkKey(id) -> *Walk (history)
	openWalks       = avl.NewTree() // owner address -> *Walk (one running walk per person)
	lastWalkID      uint64
	walkArrivals    int
	walkEscalations int
)

// Walk is a check-in timer.
type Walk struct {
	ID             uint64
	Owner          address
	Note           string // public, optional ("walking home from the library")
	LocationCommit string // salted sha256 of the starting position, "" if none
	Started        time.Time
	StartedHeight  int64
	Due            time.Time
	Extensions     int
	Ended          time.Time
	EndedHeight    int64
	EndedBy        address
	EndNote        string
	Outcome        string  // "" while running, then "arrived" or "escalated"
	Incident       uint64 // SOS opened by an escalation
}

// IDString is the public identifier ("7").
func (w *Walk) IDString() string { return strconv.FormatUint(w.ID, 10) }

// IsOpen reports whether the walk is still running.
func (w *Walk) IsOpen() bool { return w.Outcome == WalkOpen }

// IsOverdue reports whether the walk is running past its deadline.
func (w *Walk) IsOverdue() bool { return w.IsOpen() && time.Now().After(w.Due) }

// State is the machine-readable state: on_the_way, overdue, arrived, escalated.
func (w *Walk) State() string {
	switch {
	case w.Outcome != WalkOpen:
		return w.Outcome
	case w.IsOverdue():
		return "overdue"
	}
	return "on_the_way"
}

// Badge is the human label used in Render.
func (w *Walk) Badge() string {
	switch w.State() {
	case "overdue":
		return "🔴 Overdue"
	case WalkArrived:
		return "🟢 Arrived"
	case WalkEscalated:
		return "🚨 Escalated to SOS"
	}
	return "🔵 On the way"
}

func (w *Walk) close(outcome string, actor address, note string) {
	w.Outcome = outcome
	w.Ended = time.Now()
	w.EndedHeight = currentHeight()
	w.EndedBy = actor
	w.EndNote = note
	openWalks.Remove(w.Owner.String())
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

// StartWalk starts a safe walk: check in within `minutes` (5–240) or your
// guardians will see you as overdue and can escalate to an SOS.
// locationCommit (optional) seals your starting point like TriggerSOS does;
// note is optional and PUBLIC. Returns the walk id.
func StartWalk(cur realm, minutes int, locationCommit, note string) string {
	owner := cur.Previous().Address()
	return startWalk(owner, owner, minutes, locationCommit, note)
}

// StartWalkFor is StartWalk sent by the owner's authorised relayer.
func StartWalkFor(cur realm, owner address, minutes int, locationCommit, note string) string {
	relayer := cur.Previous().Address()
	assertRelayer(owner, relayer)
	return startWalk(owner, relayer, minutes, locationCommit, note)
}

// CheckIn ends your safe walk: you arrived.
func CheckIn(cur realm, message string) {
	owner := cur.Previous().Address()
	checkIn(owner, owner, message)
}

// CheckInFor is CheckIn sent by the owner's authorised relayer.
func CheckInFor(cur realm, owner address, message string) {
	relayer := cur.Previous().Address()
	assertRelayer(owner, relayer)
	checkIn(owner, relayer, message)
}

// ExtendWalk pushes your check-in deadline back by `minutes` (1–240).
// Only you can do it: a walk never lasts more than 8 hours in total.
func ExtendWalk(cur realm, minutes int) {
	owner := cur.Previous().Address()
	if minutes < 1 || minutes > MaxWalkMinutes {
		panic("minutes must be between 1 and " + strconv.Itoa(MaxWalkMinutes))
	}
	w := mustOpenWalk(owner)
	base := w.Due
	if now := time.Now(); now.After(base) {
		base = now
	}
	due := base.Add(time.Duration(minutes) * time.Minute)
	if due.Sub(w.Started) > MaxWalkTotal {
		panic("a safe walk cannot last more than 8 hours: check in and start a new one")
	}
	w.Due = due
	w.Extensions++
	chain.Emit("WalkExtended", "id", w.IDString(), "owner", owner.String(), "due", strconv.FormatInt(due.Unix(), 10))
}

// EscalateWalk turns an overdue safe walk into an SOS. Any guardian of the
// walker (or the walker's device relayer) can call it once the deadline has
// passed. The new SOS inherits the walk's sealed starting location.
// Returns the id of the new incident.
func EscalateWalk(cur realm, owner address) string {
	actor := cur.Previous().Address()
	u := mustGetUser(owner)
	if !u.IsGuardian(actor) && (u.Relayer == "" || u.Relayer != actor) {
		panic("only a guardian of this person (or their device relayer) can escalate their walk")
	}
	w := mustOpenWalk(owner)
	if !w.IsOverdue() {
		panic("this walk is not overdue yet: check-in is due " + fmtTime(w.Due))
	}
	note := "Missed safe-walk check-in"
	if w.Note != "" {
		note += ": " + w.Note
	}
	id := triggerSOS(owner, actor, w.LocationCommit, truncateRunes(note, MaxNoteLen), "missed safe-walk check-in · escalated")
	w.close(WalkEscalated, actor, "escalated to SOS #"+id)
	w.Incident = lastIncidentID
	walkEscalations++
	chain.Emit("WalkEscalated", "id", w.IDString(), "owner", owner.String(), "by", actor.String(), "incident", id)
	return id
}

// ---------------------------------------------------------------------------
// Read API
// ---------------------------------------------------------------------------

// WalkStats returns safe-walk counters.
func WalkStats() (total, running, arrived, escalated int) {
	return int(lastWalkID), openWalks.Size(), walkArrivals, walkEscalations
}

// WalkJSON returns a walk as JSON ({"found":false} if unknown).
func WalkJSON(id string) string {
	var b jsonBuilder
	b.open()
	w, ok := getWalkByIDString(id)
	b.boolean("found", ok)
	if ok {
		writeWalk(&b, w)
	}
	b.close()
	return b.String()
}

// WatchJSON returns the running walks of everyone guardian protects,
// overdue ones first.
func WatchJSON(guardian address) string {
	var b jsonBuilder
	b.raw("[")
	for i, w := range watchFor(guardian) {
		if i > 0 {
			b.raw(",")
		}
		var wb jsonBuilder
		wb.open()
		writeWalk(&wb, w)
		wb.close()
		b.raw(wb.String())
	}
	b.raw("]")
	return b.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func startWalk(owner, actor address, minutes int, locationCommit, note string) string {
	if minutes < MinWalkMinutes || minutes > MaxWalkMinutes {
		panic("minutes must be between " + strconv.Itoa(MinWalkMinutes) + " and " + strconv.Itoa(MaxWalkMinutes))
	}
	commit := normalizeCommit(locationCommit)
	note = cleanText(note, MaxNoteLen, "note")
	if openWalks.Has(owner.String()) {
		panic("you already have a safe walk running: check in or extend it")
	}
	u := getOrCreateUser(owner)
	now := time.Now()
	lastWalkID++
	w := &Walk{
		ID:             lastWalkID,
		Owner:          owner,
		Note:           note,
		LocationCommit: commit,
		Started:        now,
		StartedHeight:  currentHeight(),
		Due:            now.Add(time.Duration(minutes) * time.Minute),
	}
	walks.Set(incidentKey(w.ID), w)
	openWalks.Set(owner.String(), w)
	u.Walks++
	chain.Emit("WalkStarted",
		"id", w.IDString(),
		"owner", owner.String(),
		"due", strconv.FormatInt(w.Due.Unix(), 10),
		"guardians", strconv.Itoa(len(u.Guardians)),
		"via_relayer", strconv.FormatBool(actor != owner),
	)
	return w.IDString()
}

func checkIn(owner, actor address, message string) {
	w := mustOpenWalk(owner)
	message = cleanText(message, MaxNoteLen, "message")
	if message == "" {
		message = "Arrived safely"
	}
	late := time.Now().After(w.Due)
	w.close(WalkArrived, actor, message)
	walkArrivals++
	chain.Emit("WalkCompleted", "id", w.IDString(), "owner", owner.String(), "late", strconv.FormatBool(late))
}

func mustOpenWalk(owner address) *Walk {
	v := openWalks.Get(owner.String())
	if v == nil {
		panic("no safe walk running for this person")
	}
	return v.(*Walk)
}

// currentWalk returns the running walk of owner, if any.
func currentWalk(owner address) (*Walk, bool) {
	v := openWalks.Get(owner.String())
	if v == nil {
		return nil, false
	}
	return v.(*Walk), true
}

func getWalkByIDString(s string) (*Walk, bool) {
	id, ok := parseIncidentID(s)
	if !ok {
		return nil, false
	}
	v := walks.Get(incidentKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*Walk), true
}

// watchFor lists the running walks of the people guardian protects,
// overdue first, then by deadline.
func watchFor(guardian address) []*Walk {
	var out []*Walk
	v := protecting.Get(guardian.String())
	if v == nil {
		return out
	}
	for _, owner := range v.(*addrList).list {
		u, ok := getUser(owner)
		if !ok || !u.IsGuardian(guardian) {
			continue
		}
		if w, running := currentWalk(owner); running {
			out = append(out, w)
		}
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && walkBefore(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func walkBefore(a, b *Walk) bool {
	ao, bo := a.IsOverdue(), b.IsOverdue()
	if ao != bo {
		return ao
	}
	return a.Due.Before(b.Due)
}

// runningWalks lists up to n running walks, overdue first.
func runningWalks(n int) []*Walk {
	var out []*Walk
	openWalks.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Walk))
		return len(out) >= 50
	})
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && walkBefore(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	if len(out) > n {
		out = out[:n]
	}
	return out
}

func writeWalk(b *jsonBuilder, w *Walk) {
	b.num("id", int64(w.ID))
	b.str("owner", w.Owner.String())
	if u, ok := getUser(w.Owner); ok {
		b.str("alias", u.Alias)
	}
	b.str("state", w.State())
	b.str("note", w.Note)
	b.num("started", w.Started.Unix())
	b.num("height", w.StartedHeight)
	b.num("due", w.Due.Unix())
	b.num("now", time.Now().Unix())
	b.num("extensions", int64(w.Extensions))
	b.boolean("location_sealed", w.LocationCommit != "")
	if !w.IsOpen() {
		b.num("ended", w.Ended.Unix())
		b.str("ended_by", w.EndedBy.String())
		b.str("end_note", w.EndNote)
	}
	if w.Incident != 0 {
		b.num("incident", int64(w.Incident))
	}
}

// truncateRunes cuts s to at most max runes.
func truncateRunes(s string, max int) string {
	n := 0
	for i := range s {
		if n == max {
			return strings.TrimSpace(s[:i])
		}
		n++
	}
	return s
}
