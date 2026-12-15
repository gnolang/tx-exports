// Package laporan keeps reporting lines on chain.
//
// A line is an ordered list of seats. Seat 0 files reports. Each seat above
// it either forwards a report one seat up or sends it back for correction,
// and only the top seat can accept it. A seat is held by an address, so the
// holder can be a person, an AI agent with its own key, or another realm.
//
// The realm stores a short summary and the SHA-256 of the full report. The
// full text stays off chain; the hash proves which text each seat acted on.
// "Laporan" is Indonesian for "report".
package laporan

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	minSeats     = 2
	maxSeats     = 8
	maxName      = 48
	maxRole      = 24
	maxText      = 280
	maxRevisions = 20
	maxInbox     = 100
)

type status int

const (
	pending status = iota
	returned
	accepted
)

func (s status) String() string {
	switch s {
	case pending:
		return "pending"
	case returned:
		return "returned"
	default:
		return "accepted"
	}
}

type seat struct {
	role   string
	holder address
}

type line struct {
	id      uint64
	name    string
	owner   address
	seats   []seat
	all     *avl.Tree // report key -> true
	open    *avl.Tree // report key -> true, reports not accepted yet
	changes []change  // every seat handover, oldest first
	created int64
}

type change struct {
	seat   int
	from   address
	to     address
	by     address
	height int64
	time   int64
}

type entry struct {
	action string
	seat   int
	role   string
	by     address
	note   string
	hash   string
	height int64
	time   int64
}

type report struct {
	id       uint64
	lineID   uint64
	summary  string
	hash     string
	revision int
	status   status
	at       int // seat that must act while pending
	history  []entry
}

var (
	lines      = avl.NewTree() // line key -> *line
	reports    = avl.NewTree() // report key -> *report
	seated     = avl.NewTree() // address -> *avl.Tree of line key -> true
	lastLine   uint64
	lastReport uint64
	base       string // realm path without the chain domain, for links
)

func init(cur realm) {
	base = strings.TrimPrefix(cur.PkgPath(), runtime.ChainDomain())
}

// CreateLine opens a reporting line owned by the caller and returns its ID.
//
// seats lists the seats from the bottom up as "Role:address" pairs separated
// by commas, for example "Worker:g1aaa...,Lead:g1bbb...,Boss:g1ccc...".
// The first seat files reports and the last seat accepts them. A line has
// 2 to 8 seats, and each seat needs its own address.
func CreateLine(cur realm, name string, seats string) uint64 {
	owner := caller(cur)
	name = cleanText("name", name, 1, maxName)
	parsed := parseSeats(seats)

	lastLine++
	l := &line{
		id:      lastLine,
		name:    name,
		owner:   owner,
		seats:   parsed,
		all:     avl.NewTree(),
		open:    avl.NewTree(),
		created: time.Now().Unix(),
	}
	lines.Set(key(l.id), l)
	for _, s := range parsed {
		seatAdd(s.holder, l.id)
	}

	chain.Emit("LineCreated",
		"line", utoa(l.id),
		"owner", owner.String(),
		"seats", strconv.Itoa(len(parsed)),
	)
	return l.id
}

// File submits a new report on a line and returns its ID. Only the holder of
// seat 0 can file. hash is the SHA-256 of the full report text, as 64
// lowercase hex characters.
func File(cur realm, lineID uint64, summary string, hash string) uint64 {
	who := caller(cur)
	l := mustLine(lineID)
	mustHold(l, 0, who)
	summary = cleanText("summary", summary, 1, maxText)
	hash = cleanHash(hash)

	lastReport++
	r := &report{
		id:       lastReport,
		lineID:   l.id,
		summary:  summary,
		hash:     hash,
		revision: 1,
		status:   pending,
		at:       1,
	}
	r.log("filed", l, 0, who, summary, hash)
	reports.Set(key(r.id), r)
	l.all.Set(key(r.id), true)
	l.open.Set(key(r.id), true)

	emit("ReportFiled", r, who)
	return r.id
}

// Forward passes a pending report one seat up. Only the holder of the seat
// the report is waiting on can forward it, and the top seat cannot: it
// decides with Accept or SendBack.
func Forward(cur realm, reportID uint64, note string) {
	who := caller(cur)
	r, l := mustReport(reportID)
	mustBePending(r)
	mustHold(l, r.at, who)
	if r.at == len(l.seats)-1 {
		panic("the top seat decides: use Accept or SendBack")
	}
	note = cleanText("note", note, 0, maxText)

	r.log("forwarded", l, r.at, who, note, "")
	r.at++
	emit("ReportForwarded", r, who)
}

// SendBack returns a pending report to seat 0 for correction. Only the holder
// of the seat the report is waiting on can send it back, and the note must
// say what to fix.
func SendBack(cur realm, reportID uint64, note string) {
	who := caller(cur)
	r, l := mustReport(reportID)
	mustBePending(r)
	mustHold(l, r.at, who)
	note = cleanText("note", note, 1, maxText)

	r.log("sent back", l, r.at, who, note, "")
	r.status = returned
	r.at = 0
	emit("ReportSentBack", r, who)
}

// Accept closes a report for good. Only the top seat can accept, and only
// after every seat below it has forwarded the current revision.
func Accept(cur realm, reportID uint64, note string) {
	who := caller(cur)
	r, l := mustReport(reportID)
	mustBePending(r)
	mustHold(l, r.at, who)
	if r.at != len(l.seats)-1 {
		panic("only the top seat can accept: use Forward or SendBack")
	}
	note = cleanText("note", note, 0, maxText)

	r.log("accepted", l, r.at, who, note, "")
	r.status = accepted
	l.open.Remove(key(r.id))
	emit("ReportAccepted", r, who)
}

// Revise answers a report that was sent back. Only the holder of seat 0 can
// revise. The new revision starts again at seat 1, and earlier revisions stay
// in the history.
func Revise(cur realm, reportID uint64, summary string, hash string) {
	who := caller(cur)
	r, l := mustReport(reportID)
	if r.status != returned {
		panic("report " + utoa(r.id) + " is " + r.status.String() + ", only a returned report can be revised")
	}
	mustHold(l, 0, who)
	if r.revision > maxRevisions {
		panic("report " + utoa(r.id) + " reached the limit of " + strconv.Itoa(maxRevisions) + " revisions: file a new report")
	}
	summary = cleanText("summary", summary, 1, maxText)
	hash = cleanHash(hash)
	if summary == r.summary && hash == r.hash {
		panic("nothing changed: a revision needs a new summary or a new hash")
	}

	r.summary = summary
	r.hash = hash
	r.revision++
	r.status = pending
	r.at = 1
	r.log("revised", l, 0, who, summary, hash)
	emit("ReportRevised", r, who)
}

// Reassign hands a seat to a new holder. Only the line owner can reassign.
// Reports waiting on that seat now wait on the new holder; the history keeps
// the address that acted at the time. An owner can hand a seat to an address
// it controls, so every handover is recorded and shown on the line's page.
func Reassign(cur realm, lineID uint64, seatIndex int, holder address) {
	who := caller(cur)
	l := mustLine(lineID)
	mustOwn(l, who)
	if seatIndex < 0 || seatIndex >= len(l.seats) {
		panic("line " + utoa(l.id) + " has seats 0 to " + strconv.Itoa(len(l.seats)-1))
	}
	if !holder.IsValid() {
		panic("invalid holder address")
	}
	for i, s := range l.seats {
		if s.holder == holder {
			panic(holder.String() + " already holds seat " + strconv.Itoa(i) + " on this line")
		}
	}

	old := l.seats[seatIndex].holder
	l.seats[seatIndex].holder = holder
	seatRemove(old, l.id)
	seatAdd(holder, l.id)
	l.changes = append(l.changes, change{
		seat:   seatIndex,
		from:   old,
		to:     holder,
		by:     who,
		height: runtime.ChainHeight(),
		time:   time.Now().Unix(),
	})

	chain.Emit("SeatReassigned",
		"line", utoa(l.id),
		"seat", strconv.Itoa(seatIndex),
		"from", old.String(),
		"to", holder.String(),
	)
}

// TransferLine gives ownership of a line to another address. The owner only
// manages seats; it cannot act on a report without holding a seat.
func TransferLine(cur realm, lineID uint64, owner address) {
	who := caller(cur)
	l := mustLine(lineID)
	mustOwn(l, who)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if owner == l.owner {
		panic(owner.String() + " already owns this line")
	}

	l.owner = owner
	chain.Emit("LineTransferred",
		"line", utoa(l.id),
		"from", who.String(),
		"to", owner.String(),
	)
}

// LineCount returns how many lines exist.
func LineCount() uint64 { return lastLine }

// ReportCount returns how many reports were filed across all lines.
func ReportCount() uint64 { return lastReport }

// StatusOf returns "pending", "returned" or "accepted".
func StatusOf(reportID uint64) string {
	r, _ := mustReport(reportID)
	return r.status.String()
}

// AwaitingOf returns the address that must act on a report next, or "" once
// the report is accepted.
func AwaitingOf(reportID uint64) string {
	r, l := mustReport(reportID)
	if r.status == accepted {
		return ""
	}
	return l.seats[r.at].holder.String()
}

// HashOf returns the SHA-256 of the current revision of a report.
func HashOf(reportID uint64) string {
	r, _ := mustReport(reportID)
	return r.hash
}

// Inbox returns the IDs of the reports waiting on addr, oldest first and
// separated by commas. It returns at most 100 IDs. An agent can poll it to
// learn what it has to do next.
//
// Anyone can open a line that seats addr, so an agent should poll LineInbox
// with the lines it trusts instead of acting on everything listed here.
func Inbox(addr string) string {
	return joinIDs(inbox(address(addr)))
}

// LineInbox is Inbox limited to one line.
func LineInbox(lineID uint64, addr string) string {
	return joinIDs(collect(mustLine(lineID), address(addr), nil))
}

func joinIDs(ids []uint64) string {
	out := make([]string, len(ids))
	for i, id := range ids {
		out[i] = utoa(id)
	}
	return strings.Join(out, ",")
}

func inbox(addr address) []uint64 {
	var ids []uint64
	v := seated.Get(addr.String())
	if v == nil {
		return ids
	}
	v.(*avl.Tree).Iterate("", "", func(lineKey string, _ any) bool {
		ids = collect(lines.Get(lineKey).(*line), addr, ids)
		return len(ids) >= maxInbox
	})
	return ids
}

// collect appends the reports of l that wait on addr, up to maxInbox in all.
func collect(l *line, addr address, ids []uint64) []uint64 {
	l.open.Iterate("", "", func(reportKey string, _ any) bool {
		r := reports.Get(reportKey).(*report)
		if l.seats[r.at].holder == addr {
			ids = append(ids, r.id)
		}
		return len(ids) >= maxInbox
	})
	return ids
}

func (r *report) log(action string, l *line, seatIndex int, by address, note, hash string) {
	r.history = append(r.history, entry{
		action: action,
		seat:   seatIndex,
		role:   l.seats[seatIndex].role,
		by:     by,
		note:   note,
		hash:   hash,
		height: runtime.ChainHeight(),
		time:   time.Now().Unix(),
	})
}

func emit(typ string, r *report, by address) {
	chain.Emit(typ,
		"report", utoa(r.id),
		"line", utoa(r.lineID),
		"revision", strconv.Itoa(r.revision),
		"by", by.String(),
	)
}

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	return cur.Previous().Address()
}

func mustLine(id uint64) *line {
	v := lines.Get(key(id))
	if v == nil {
		panic("line " + utoa(id) + " does not exist")
	}
	return v.(*line)
}

func mustReport(id uint64) (*report, *line) {
	v := reports.Get(key(id))
	if v == nil {
		panic("report " + utoa(id) + " does not exist")
	}
	r := v.(*report)
	return r, lines.Get(key(r.lineID)).(*line)
}

func mustBePending(r *report) {
	if r.status != pending {
		panic("report " + utoa(r.id) + " is " + r.status.String() + ", not pending")
	}
}

func mustHold(l *line, seatIndex int, who address) {
	s := l.seats[seatIndex]
	if s.holder != who {
		panic("only seat " + strconv.Itoa(seatIndex) + " (" + s.role + ") can do this, and " + who.String() + " does not hold it")
	}
}

func mustOwn(l *line, who address) {
	if l.owner != who {
		panic("only the owner of line " + utoa(l.id) + " can do this")
	}
}

func seatAdd(addr address, lineID uint64) {
	var t *avl.Tree
	if v := seated.Get(addr.String()); v != nil {
		t = v.(*avl.Tree)
	} else {
		t = avl.NewTree()
		seated.Set(addr.String(), t)
	}
	t.Set(key(lineID), true)
}

func seatRemove(addr address, lineID uint64) {
	v := seated.Get(addr.String())
	if v == nil {
		return
	}
	t := v.(*avl.Tree)
	t.Remove(key(lineID))
	if t.Size() == 0 {
		seated.Remove(addr.String())
	}
}

// key turns an ID into a fixed-width string so that tree order is ID order.
func key(id uint64) string {
	s := utoa(id)
	return strings.Repeat("0", 20-len(s)) + s
}

func utoa(n uint64) string { return strconv.FormatUint(n, 10) }
