// Package kitty is a shared-expenses ledger for small groups.
//
// A group opens a kitty, members log what they paid and who it was for, and
// the realm keeps a running balance and computes the fewest payments needed to
// settle up. Members can settle in GNOT through the realm, or record a payment
// made some other way. Every money movement (expense, void, settlement,
// recorded payment), every join, removal, leave, close and reopen, and every
// comment, dispute, ack, nudge and settings change is an append-only event
// with an author; balances come only from events. Running balances are
// updated as each event is appended, and Audit replays the whole log to prove
// the two agree. Nicknames and pending join requests are plain state,
// changed in place (announced with chain events, not logged).
//
// The ledger renders as a page in gnoweb, so anyone in the group can check it
// from a link. See Render for the pages and the project README for gnokey
// commands.
package kitty

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	MaxMembers = 50
	MaxEvents  = 1000 // per kitty
	MaxNameLen = 64
	MaxNoteLen = 140
	MaxWeight  = 100 // largest weight in a weighted split
	MaxPending = 20  // open join requests per kitty
	MaxItems   = 20  // items on one receipt (AddItems)
	MaxItemLen = 280 // bytes of an itemized receipt

	// The last reservedEvents slots of the log only take full payments and
	// the close, so a full kitty can always be squared and closed (checkRoom).
	reservedEvents = MaxMembers

	// Comments, acks, nudges, disputes and settings changes have their own
	// shares of the log, so they cannot crowd out expenses; see checkRoom.
	MaxSocial            = 300
	MaxChatsPerMember    = 50
	MaxDisputesPerMember = 20
	MaxSettings          = 200

	// minPayment is the smallest partial payment Settle, SettleAll,
	// RecordPayment and Forgive accept (0.01 GNOT): paying everything owed is
	// always allowed, but dust payments cannot be used to fill the log.
	minPayment = 10_000

	// The exact "fewest payments" search doubles in cost with each person
	// who is not square. Pages (free queries) search up to 10 people; a
	// transaction that needs the plan (Settle with an empty `to`, SettleAll,
	// RecordPayment's rounding) up to 8, which keeps it under ~8M gas. Above that, the greedy plan is used: at
	// most n-1 payments.
	pageExactLimit = 10
	txExactLimit   = 8

	// cashDust is how close (in ugnot) a recorded cash payment must be to the
	// full amount owed, or to the planned payment, to count as exactly that:
	// 0.01 GNOT, one cent.
	cashDust = 10_000
)

// EventKind tells what an Event records. The numbers are stored in the log
// and read by indexers, so they are append-only: a new kind takes the next
// number, and an existing number never changes meaning.
type EventKind int

const (
	KindExpense EventKind = iota + 1 // someone paid for (some of) the group
	KindVoid                         // an earlier expense or payment no longer counts
	KindSettle                       // GNOT sent through the realm from one member to another
	KindPayment                      // a payment made outside the realm, confirmed by its receiver
	KindJoin                         // a member joined (Payer is the new member)
	KindClose                        // the creator closed the kitty, everyone square
	KindReopen                       // the creator reopened it
	KindLeave                        // the creator removed a member (Payer is the removed member)
	KindComment                      // a member commented on event Target (Note is the text)
	KindDispute                      // a sharer disputed expense Target (Note is the reason)
	KindResolve                      // the disputer withdrew dispute Ref on expense Target
	KindAck                          // a sharer saw expense Target
	KindNudge                        // creditor To reminded debtor Payer to pay
	KindSetting                      // a setting changed (Field; Note is the new value)
	KindLeft                         // a member left on their own (Payer, see Leave)
)

// moves reports whether an event changes balances.
func (k EventKind) moves() bool {
	return k == KindExpense || k == KindSettle || k == KindPayment
}

// chatter reports whether an event is a comment, dispute, ack, nudge or
// setting: events that never move money and are capped (MaxSocial,
// MaxSettings) and blocked once the log reaches its reserved slots.
func (k EventKind) chatter() bool {
	return k >= KindComment && k <= KindSetting
}

func (k EventKind) String() string {
	switch k {
	case KindExpense:
		return "expense"
	case KindVoid:
		return "void"
	case KindSettle:
		return "settled in GNOT"
	case KindPayment:
		return "payment recorded"
	case KindJoin:
		return "member joined"
	case KindClose:
		return "closed"
	case KindReopen:
		return "reopened"
	case KindLeave:
		return "member removed"
	case KindComment:
		return "comment"
	case KindDispute:
		return "dispute"
	case KindResolve:
		return "dispute withdrawn"
	case KindAck:
		return "seen"
	case KindNudge:
		return "nudge"
	case KindSetting:
		return "setting"
	case KindLeft:
		return "member left"
	}
	return "unknown"
}

// Share is one member's part of an expense.
type Share struct {
	Member address
	Amount int64 // ugnot
}

// Event is one entry in a kitty's append-only log. Fields that do not apply
// to a kind are left zero.
type Event struct {
	ID     int // 1-based position in the log
	Kind   EventKind
	Author address
	Height int64
	Unix   int64 // block time, seconds

	// Expense: Payer paid Amount, split as Shares() (SharedBy[i] owes
	// ShareAmt[i]; kept as two flat slices because that is much cheaper to
	// store than a slice of structs).
	// Settle / Payment: Payer (From) paid Amount to To.
	Payer    address
	To       address
	Amount   int64
	SharedBy []address
	ShareAmt []int64
	Note     string

	// Settle: Refund is the part of the attached GNOT that was sent back to
	// the payer because it was more than they owed (ugnot, 0 if none).
	Refund int64

	// Void: Target is the ID of the voided event.
	Target int

	// Expense with several payers: PaidBy[i] paid PaidAmt[i], summing to
	// Amount, and Payer is PaidBy[0]. Empty for a single payer.
	PaidBy  []address
	PaidAmt []int64
	Items   string // itemized receipt, "pizza 12 ada,bo; wine 20 all"
	Base    int64  // amount before a surcharge ("84+10%"), 0 if none

	// Expense: the event it corrects (Correct) or repeats (Repeat).
	// Void by Correct: the replacement expense.
	Ref int

	Field string // Setting: which one ("name", "budget", "admin"...)
}

// Shares returns an expense's shares.
func (e *Event) Shares() []Share {
	out := make([]Share, len(e.SharedBy))
	for i, a := range e.SharedBy {
		out[i] = Share{Member: a, Amount: e.ShareAmt[i]}
	}
	return out
}

// Payers returns who paid an expense and how much.
func (e *Event) Payers() []Share {
	if len(e.PaidBy) == 0 {
		return []Share{{Member: e.Payer, Amount: e.Amount}}
	}
	out := make([]Share, len(e.PaidBy))
	for i, a := range e.PaidBy {
		out[i] = Share{Member: a, Amount: e.PaidAmt[i]}
	}
	return out
}

// When returns the event's block time.
func (e *Event) When() time.Time { return time.Unix(e.Unix, 0).UTC() }

// Member of a kitty. Order matters: equal-split remainders go to members in
// this order.
type Member struct {
	Addr     address
	Nickname string

	// Net is the member's running balance in ugnot (positive: is owed). It
	// is updated by append, from the event being appended and nothing else,
	// so it always equals a full replay of the log; Audit checks exactly
	// that. Keeping it on the Member (not in a separate tree) keeps the
	// storage deposit of the first expense small.
	Net int64

	Left    bool // left with Leave: kept for the history, out of new splits
	Invited bool // added by someone else, until they Confirm
	Bound   bool // has confirmed or acted here: charges bind them from then on

	// Weight is the member's default weight in "all" splits (SetWeight;
	// 0 means 1): a couple can count double in every everyone-split.
	Weight int64

	Chats    int // comments, acks and nudges posted (MaxChatsPerMember)
	Disputes int // disputes opened (MaxDisputesPerMember)
}

// JoinRequest is someone asking to be added to a kitty.
type JoinRequest struct {
	Addr     address
	Nickname string
	Unix     int64
}

// Kitty is one group's ledger.
type Kitty struct {
	ID      int
	Name    string
	Creator address
	Created int64 // block time, unix seconds
	Members []*Member
	Closed  bool
	Pending []*JoinRequest // people who asked to join, oldest first

	// Settings, see settings.gno. Each change is logged as a KindSetting event.
	Desc       string
	Budget     int64  // in the kitty's unit x 1e6, 0 for none
	Due        int64  // settle-by date, unix seconds at 00:00 UTC, 0 for none
	Unit       string // "" means GNOT
	Admins     []address
	OpenJoin   bool     // RequestJoin adds the caller at once
	MaxExpense int64    // largest expense allowed (ugnot), 0 for no cap
	Hidden     bool     // left out of the home page's list and the search
	VoidHours  int      // void window in hours, 0 means 72
	presets    avl.Tree // name -> split spec (SavePreset)
	recurring  avl.Tree // key(event ID) -> *schedule (SetRecurring)

	money    int      // events that move money (expense, settle, payment, void)
	chats    int      // comment, ack and nudge events (MaxSocial)
	settings int      // setting events (MaxSettings)
	spent    int64    // sum of non-voided expenses, ugnot
	events   avl.Tree // key(event ID) -> *Event, the append-only log
	count    int      // number of events
	voids    avl.Tree // key(voided event ID) -> ID of the void event (int)

	// Indexes of the social events (no money), see social.gno.
	social   avl.Tree // key(event ID) -> *social, its comments and acks
	disputed avl.Tree // key(expense ID) -> []int, open dispute event IDs
	nudges   avl.Tree // "debtor>creditor" -> ID of the last nudge event
}

// EventCount returns how many events the kitty's log holds.
func (k *Kitty) EventCount() int { return k.count }

var (
	kitties   avl.Tree // zero-padded id -> *Kitty
	byMember  avl.Tree // address -> []int (kitty ids, oldest first)
	lastID    int
	totalSent int64 // ugnot forwarded through Settle, all kitties
	// Non-voided expenses across all kitties, for the home page. totalSpent
	// only adds up kitties that count in GNOT.
	totalExpenses int
	totalSpent    int64
	selfPath      string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
}

// NewKitty opens a kitty and returns its ID. The caller becomes its creator
// and first member. members is an optional comma-separated list of addresses,
// each optionally followed by ":nickname" (e.g. "g1abc...:ada,g1def...:bo").
// Use myNickname to name yourself (optional).
func NewKitty(cur realm, name, myNickname, members string) int {
	noSend()
	caller := cur.Previous().Address()
	name, err := cleanText(name, MaxNameLen)
	check(err)
	if name == "" {
		fail("name is required")
	}

	lastID++
	k := &Kitty{
		ID:      lastID,
		Name:    name,
		Creator: caller,
		Created: time.Now().Unix(),
	}
	k.addMember(caller, myNickname)
	for _, item := range splitList(members) {
		addr, nick := item, ""
		if i := strings.IndexByte(item, ':'); i >= 0 {
			addr, nick = item[:i], item[i+1:]
		}
		k.addMember(normAddr(addr), nick).Invited = true
	}
	kitties.Set(key(k.ID), k)
	sid := strconv.Itoa(k.ID)
	chain.Emit("KittyCreated", "id", sid, "creator", string(caller), "name", name)
	// Initial members get no log event (the log starts empty), but they are
	// announced like later joins so an indexer sees every member.
	for _, m := range k.Members {
		chain.Emit("MemberAdded", "id", sid, "member", string(m.Addr), "nickname", m.Nickname)
	}
	return k.ID
}

// Balances returns "address:ugnot" pairs for a kitty, comma-separated, in
// member order. Positive: is owed. Negative: owes.
func Balances(id int) string {
	k := mustGet(id)
	parts := []string{}
	for _, m := range k.Members {
		parts = append(parts, string(m.Addr)+":"+strconv.FormatInt(m.Net, 10))
	}
	return strings.Join(parts, ",")
}

// Transfers returns the suggested "who pays whom" list as
// "from>to:ugnot" items, comma-separated.
func Transfers(id int) string {
	k := mustGet(id)
	parts := []string{}
	for _, t := range k.transfers() {
		parts = append(parts, t.From+">"+t.To+":"+strconv.FormatInt(t.Amount, 10))
	}
	return strings.Join(parts, ",")
}

// Audit replays a kitty's whole event log and checks that it gives exactly
// the balances and total spent the kitty shows, that balances sum to zero,
// and that the void index matches the void events in the log. The replay
// never reads the cached balances or the void index. It returns "ok" or a
// description of the first mismatch.
func Audit(id int) string {
	k := mustGet(id)
	r := k.replay()
	if r.err != "" {
		return r.err
	}
	var sum int64
	for _, m := range k.Members {
		if m.Net != r.net[m.Addr] {
			return "mismatch for " + string(m.Addr) + ": shown " + strconv.FormatInt(m.Net, 10) +
				", replay " + strconv.FormatInt(r.net[m.Addr], 10)
		}
		sum += m.Net
		delete(r.net, m.Addr)
	}
	for a, n := range r.net {
		if n != 0 {
			return "mismatch for non-member " + string(a) + ": replay " + strconv.FormatInt(n, 10)
		}
	}
	if sum != 0 {
		return "balances sum to " + strconv.FormatInt(sum, 10)
	}
	if r.spent != k.spent {
		return "spent mismatch: shown " + strconv.FormatInt(k.spent, 10) + ", replay " + strconv.FormatInt(r.spent, 10)
	}
	if len(r.voided) != k.voids.Size() {
		return "void mismatch: index has " + strconv.Itoa(k.voids.Size()) + ", log has " + strconv.Itoa(len(r.voided))
	}
	for target, by := range r.voided {
		if k.voidOf(target) != by {
			return "void mismatch for #" + strconv.Itoa(target) + ": index " + strconv.Itoa(k.voidOf(target)) +
				", log " + strconv.Itoa(by)
		}
	}
	return "ok"
}

// KittyCount returns how many kitties exist.
func KittyCount() int { return lastID }

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func getKitty(id int) *Kitty {
	// Out-of-range IDs never reach key(), which pads to 10 digits.
	if id < 1 || id > lastID {
		return nil
	}
	v := kitties.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Kitty)
}

func mustGet(id int) *Kitty {
	k := getKitty(id)
	if k == nil {
		fail("kitty %d not found", id)
	}
	return k
}

// memberCall is the common start of a member's money call: no coins, an open
// kitty, a member caller.
func memberCall(cur realm, id int) (*Kitty, address) {
	noSend()
	k := mustGet(id)
	k.mustBeOpen()
	return k, k.mustMember(cur.Previous().Address()).Addr
}

func (k *Kitty) mustBeOpen() {
	if k.Closed {
		fail("kitty %d is closed; its creator can reopen it", k.ID)
	}
}

func (k *Kitty) mustBeCreator(a address) {
	if a != k.Creator {
		fail("only the creator of kitty %d can do this", k.ID)
	}
}

// mustManage lets the creator and admins through and returns the caller.
func (k *Kitty) mustManage(a address) address {
	if a != k.Creator && !k.isAdmin(a) {
		fail("only the creator or an admin of kitty %d can do this", k.ID)
	}
	return a
}

func (k *Kitty) member(a address) *Member {
	for _, m := range k.Members {
		if m.Addr == a {
			return m
		}
	}
	return nil
}

func (k *Kitty) mustMember(a address) *Member {
	m := k.member(a)
	if m == nil {
		fail("%s is not a member of kitty %d", string(a), k.ID)
	}
	if m.Left {
		fail("%s left kitty %d", k.label(a), k.ID)
	}
	return m
}

// active returns the members who have not left, in order.
func (k *Kitty) active() []*Member {
	out := []*Member{}
	for _, m := range k.Members {
		if !m.Left {
			out = append(out, m)
		}
	}
	return out
}

func (k *Kitty) byNickname(nick string) *Member {
	if nick == "" {
		return nil // members without a nickname are not "" by name
	}
	for _, m := range k.Members {
		if m.Nickname == nick {
			return m
		}
	}
	return nil
}

// resolve turns an address or a nickname into the address of a member who
// has not left.
func (k *Kitty) resolve(s string) address {
	s = strings.TrimSpace(s)
	if s == "" {
		fail("a member name or address is required")
	}
	a := normAddr(s)
	if m := k.byNickname(strings.ToLower(s)); m != nil {
		a = m.Addr
	} else if !a.IsValid() {
		fail("%q is neither a member nickname nor a valid address", s)
	}
	return k.mustMember(a).Addr
}

// find returns the member (left or not) named by a nickname or address.
func (k *Kitty) find(s string) *Member {
	if m := k.byNickname(normNick(s)); m != nil {
		return m
	}
	return k.member(normAddr(s))
}

func (k *Kitty) label(a address) string {
	if m := k.member(a); m != nil && m.Nickname != "" {
		return m.Nickname
	}
	return shortAddr(a)
}

func index(a address, id int) {
	ids := []int{}
	if v := byMember.Get(string(a)); v != nil {
		ids = v.([]int)
	}
	byMember.Set(string(a), append(ids, id))
}

func unindex(a address, id int) {
	v := byMember.Get(string(a))
	if v == nil {
		return
	}
	ids := v.([]int)
	out := []int{}
	for _, x := range ids {
		if x != id {
			out = append(out, x)
		}
	}
	byMember.Set(string(a), out)
}

func (k *Kitty) append(e *Event) *Event {
	if k.count >= MaxEvents {
		fail("kitty %d is full (%d events): open a new one", k.ID, MaxEvents)
	}
	k.checkRoom(e)
	if m := k.member(e.Author); m != nil && e.Kind != KindVoid && e.Kind != KindLeft {
		m.Bound = true // acting in a kitty accepts it
	}
	k.count++
	e.ID = k.count
	e.Height = runtime.ChainHeight()
	e.Unix = time.Now().Unix()
	k.events.Set(key(e.ID), e)
	feedAdd(k.ID, e)
	if e.Kind.moves() || e.Kind == KindVoid {
		k.money++
	}
	if e.Kind == KindVoid {
		k.voids.Set(key(e.Target), e.ID)
		k.apply(k.event(e.Target), -1)
	} else {
		k.apply(e, 1)
	}
	return e
}

// checkRoom enforces the log's limits before e is appended.
//
// The last reservedEvents slots only take full payments and the close. Each
// full payment brings at least one member to zero, so a kitty of at most
// MaxMembers members can always be settled and closed in that space, however
// the rest of the log was filled. Voids, partial payments and leaving are
// refused there: they would let anyone use up the reserve.
//
// Comments, acks and nudges share MaxSocial and each member may post at most
// MaxChatsPerMember of them, so one member cannot use up the share. Disputes
// are limited per member instead, so they always stay possible. Settings
// share MaxSettings, except the creator's own levers (admins, the creator
// role, open join when the creator sets it) and stopping a recurring expense.
func (k *Kitty) checkRoom(e *Event) {
	if k.count >= MaxEvents-reservedEvents {
		switch e.Kind {
		case KindClose:
		case KindSettle, KindPayment:
			if full := k.payable(e.Payer, e.To); e.Amount != full {
				fail("kitty %d is almost full (%d events): only payments of the whole amount (%s %s) and closing are allowed",
					k.ID, k.count, gnot(full), k.unit())
			}
		default:
			fail("kitty %d is almost full (%d events): only payments of the whole amount and closing are allowed; open a new kitty for new expenses",
				k.ID, k.count)
		}
	}
	switch e.Kind {
	case KindComment, KindAck, KindNudge:
		if k.chats >= MaxSocial {
			fail("kitty %d has reached its %d comments, acks and nudges", k.ID, MaxSocial)
		}
		if m := k.member(e.Author); m != nil {
			if m.Chats >= MaxChatsPerMember {
				fail("you have posted %d comments, acks and nudges in kitty %d, the most one member can", MaxChatsPerMember, k.ID)
			}
			m.Chats++
		}
		k.chats++
	case KindDispute:
		if m := k.member(e.Author); m != nil {
			if m.Disputes >= MaxDisputesPerMember {
				fail("you have opened %d disputes in kitty %d, the most one member can", MaxDisputesPerMember, k.ID)
			}
			m.Disputes++
		}
	case KindSetting:
		if e.Field == "admin" || e.Field == "creator" ||
			(e.Field == "openjoin" && e.Author == k.Creator) ||
			(e.Field == "recurring" && strings.HasSuffix(e.Note, "=")) {
			return
		}
		if k.settings >= MaxSettings {
			fail("kitty %d has reached its %d settings changes", k.ID, MaxSettings)
		}
		k.settings++
	}
}

// apply adds (sign 1) or removes (sign -1) one event's effect on balances.
func (k *Kitty) apply(e *Event, sign int64) {
	switch e.Kind {
	case KindExpense:
		k.spent += sign * e.Amount // per kitty: <= MaxEvents x 1e15, no overflow
		if k.Unit == "" {          // the unit is fixed once money moved
			totalSpent = satAdd(totalSpent, sign*e.Amount)
		}
		totalExpenses += int(sign)
		for _, p := range e.Payers() {
			k.addNet(p.Member, sign*p.Amount)
		}
		for _, s := range e.Shares() {
			k.addNet(s.Member, -sign*s.Amount)
		}
	case KindSettle, KindPayment:
		// The payer's debt shrinks, the receiver is owed less.
		k.addNet(e.Payer, sign*e.Amount)
		k.addNet(e.To, -sign*e.Amount)
	}
}

// addNet moves a member's balance. Every address in an event is a member
// (members are only removed before the first money event), so a non-member
// here is a bug: it aborts rather than drop money from the books.
func (k *Kitty) addNet(a address, delta int64) {
	m := k.member(a)
	if m == nil {
		fail("internal error: %s is not a member of kitty %d", string(a), k.ID)
	}
	m.Net += delta // |amounts| <= 1e15, <= 1000 events: no overflow
}

// balance returns a member's current balance in ugnot (positive: is owed),
// or 0 for a non-member.
func (k *Kitty) balance(a address) int64 {
	if m := k.member(a); m != nil {
		return m.Net
	}
	return 0
}

// balances returns every member's balance, in member order.
func (k *Kitty) balances() []settle.Balance {
	out := make([]settle.Balance, len(k.Members))
	for i, m := range k.Members {
		out[i] = settle.Balance{ID: string(m.Addr), Amount: m.Net}
	}
	return out
}

func (k *Kitty) event(n int) *Event {
	if n < 1 || n > k.count {
		return nil
	}
	v := k.events.Get(key(n))
	if v == nil {
		return nil
	}
	return v.(*Event)
}

// voidOf returns the ID of the event that voided event n, or 0.
func (k *Kitty) voidOf(n int) int {
	v := k.voids.Get(key(n))
	if v == nil {
		return 0
	}
	return v.(int)
}

// eachEvent calls fn for events oldest first (or newest first if reverse)
// until fn returns false.
func (k *Kitty) eachEvent(reverse bool, fn func(e *Event) bool) {
	cb := func(_ string, v any) bool { return !fn(v.(*Event)) }
	if reverse {
		k.events.ReverseIterate("", "", cb)
	} else {
		k.events.Iterate("", "", cb)
	}
}

// replayResult is what replay folds out of the log.
type replayResult struct {
	net    map[address]int64
	spent  int64
	voided map[int]int // voided event ID -> ID of the void event
	err    string      // first malformed void found, or ""
}

// replay recomputes balances and the total spent from scratch by folding the
// whole event log. It is the definition of a balance: it reads only the
// events, never the cached balances or the void index, so Audit can compare
// it against both. Pass 1 collects the void events (checking each targets an
// earlier expense or payment, once); pass 2 folds every event not voided.
func (k *Kitty) replay() replayResult {
	r := replayResult{net: map[address]int64{}, voided: map[int]int{}}
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind != KindVoid {
			return true
		}
		t := k.event(e.Target)
		switch {
		case e.Target < 1 || e.Target >= e.ID || t == nil:
			r.err = "void mismatch: #" + strconv.Itoa(e.ID) + " targets #" + strconv.Itoa(e.Target) + ", not an earlier event"
		case t.Kind != KindExpense && t.Kind != KindPayment:
			r.err = "void mismatch: #" + strconv.Itoa(e.ID) + " targets #" + strconv.Itoa(e.Target) + ", a " + t.Kind.String() + " event"
		case r.voided[e.Target] != 0:
			r.err = "void mismatch: #" + strconv.Itoa(e.Target) + " is voided twice"
		default:
			r.voided[e.Target] = e.ID
			return true
		}
		return false
	})
	if r.err != "" {
		return r
	}
	k.eachEvent(false, func(e *Event) bool {
		if !e.Kind.moves() || r.voided[e.ID] != 0 {
			return true
		}
		if e.Kind != KindExpense { // settle, payment: the payer's debt shrinks
			r.net[e.Payer] += e.Amount
			r.net[e.To] -= e.Amount
			return true
		}
		r.spent += e.Amount
		var paid, owed int64
		for i, a := range e.PaidBy {
			r.net[a] += e.PaidAmt[i]
			paid += e.PaidAmt[i]
		}
		if len(e.PaidBy) == 0 {
			r.net[e.Payer] += e.Amount
			paid = e.Amount
		}
		for i, a := range e.SharedBy {
			r.net[a] -= e.ShareAmt[i]
			owed += e.ShareAmt[i]
		}
		if paid != e.Amount || owed != e.Amount {
			r.err = "expense #" + strconv.Itoa(e.ID) + ": paid " + strconv.FormatInt(paid, 10) + " and shares " +
				strconv.FormatInt(owed, 10) + " do not both equal " + strconv.FormatInt(e.Amount, 10)
			return false
		}
		return true
	})
	return r
}

// transfers is the "who pays whom" plan shown on the pages: the true minimum
// number of payments for up to pageExactLimit people who are not square.
func (k *Kitty) transfers() []settle.Transfer {
	return k.plan(pageExactLimit)
}

func (k *Kitty) plan(limit int) []settle.Transfer {
	ts, err := settle.MinimalN(k.balances(), limit)
	check(err)
	return ts
}

// openCount is the number of members who are not square.
func (k *Kitty) openCount() int {
	n := 0
	for _, m := range k.Members {
		if k.balance(m.Addr) != 0 {
			n++
		}
	}
	return n
}

// noSend aborts if coins are attached to the call. Only Settle and SettleAll
// take GNOT; coins sent to any other function would stay in the realm for
// good.
func noSend() {
	if len(unsafe.OriginSend()) > 0 {
		fail("only Settle takes GNOT (and SettleAll); remove the -send amount")
	}
}
