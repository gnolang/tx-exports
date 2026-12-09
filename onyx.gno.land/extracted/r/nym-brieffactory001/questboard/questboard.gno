// Package questboard is an escrowed, crowd-fundable bounty board.
//
// A poster pins a quest and locks its GNOT reward in this realm. Anyone can
// boost the reward. Hunters submit a link to their work before the deadline.
// The poster then has a review window to award the whole escrow to one
// hunter. If nobody is awarded in time, anyone can expire the quest and every
// contributor is refunded exactly what they put in. The board publishes each
// poster's record, including quests that expired with unpaid submissions, so
// stiffing hunters is visible to everyone.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	Denom = "ugnot"

	MinReward      = int64(1_000_000) // 1 GNOT
	MinBoost       = int64(100_000)   // 0.1 GNOT
	MinOpenBlocks  = int64(20)
	MaxOpenBlocks  = int64(700_000) // ~1 month on onyx
	ReviewBlocks   = int64(22_800)  // ~1 day for the poster to pick a winner
	MaxTitleLen    = 80
	MaxDetailsLen  = 1000
	MaxLinkLen     = 200
	MaxNoteLen     = 280
	MaxSubmissions = 50
	MaxBackers     = 50
)

type Status int

const (
	StatusOpen      Status = iota // accepting submissions
	StatusReview                  // deadline passed, poster can still award
	StatusAwarded                 // paid out to a hunter
	StatusExpired                 // nobody awarded in time, refunded
	StatusCancelled               // withdrawn by poster before any submission, refunded
)

func (s Status) String() string {
	return [...]string{"open", "in review", "awarded", "expired", "cancelled"}[s]
}

type Submission struct {
	Hunter address
	Link   string
	Note   string
	Height int64
}

type Quest struct {
	ID          uint64
	Title       string
	Details     string
	Poster      address
	PostedAt    int64
	Deadline    int64 // last block for submissions
	Reward      int64 // ugnot currently escrowed for this quest
	backers     *avl.Tree // address -> int64 contributed
	backerOrder []address
	Subs        []*Submission
	Winner      address
	Settled     bool
	Closed      Status // final status once Settled
	SettledAt   int64
}

type Record struct {
	Addr          address
	Posted        int
	PaidOut       int
	PaidUgnot     int64
	Expired       int
	ExpiredUnpaid int // expired while hunters had submitted work
	Submitted     int
	Wins          int
	EarnedUgnot   int64
	BackedUgnot   int64
}

var (
	quests   = avl.NewTree() // padded id -> *Quest
	records  = avl.NewTree() // address -> *Record
	nextID   = uint64(1)
	escrowed int64 // total ugnot owed to open quests
	paidOut  int64 // total ugnot ever awarded
	feed     []string
)

// ---------------------------------------------------------------------------
// crossing API

// Post pins a new quest. Send the reward with the call
// (gnokey ... -send 5000000ugnot); at least 1 GNOT.
func Post(cur realm, title, details string, openBlocks int64) uint64 {
	caller := mustUser(cur)
	amt := mustPayment(MinReward)
	title = strings.TrimSpace(title)
	details = strings.TrimSpace(details)
	if title == "" || len(title) > MaxTitleLen {
		panic("title must be 1 to " + strconv.Itoa(MaxTitleLen) + " bytes")
	}
	if len(details) > MaxDetailsLen {
		panic("details longer than " + strconv.Itoa(MaxDetailsLen) + " bytes")
	}
	if openBlocks < MinOpenBlocks || openBlocks > MaxOpenBlocks {
		panic("openBlocks out of range")
	}
	h := runtime.ChainHeight()
	q := &Quest{
		ID:       nextID,
		Title:    title,
		Details:  details,
		Poster:   caller,
		PostedAt: h,
		Deadline: h + openBlocks,
		backers:  avl.NewTree(),
	}
	nextID++
	quests.Set(idKey(q.ID), q)
	addBacking(q, caller, amt)
	rec(caller).Posted++
	logf("📜 quest #" + u64(q.ID) + " posted for " + gnot(amt))
	chain.Emit("Post", "id", u64(q.ID), "poster", caller.String(), "reward", i64(amt))
	return q.ID
}

// Boost adds the attached ugnot to an open quest's reward.
func Boost(cur realm, id uint64) {
	caller := mustUser(cur)
	amt := mustPayment(MinBoost)
	q := mustQuest(id)
	if q.status(runtime.ChainHeight()) != StatusOpen {
		panic("quest is not open")
	}
	if !q.backers.Has(caller.String()) && len(q.backerOrder) >= MaxBackers {
		panic("too many backers on this quest")
	}
	addBacking(q, caller, amt)
	logf("⚡ quest #" + u64(id) + " boosted by " + gnot(amt))
	chain.Emit("Boost", "id", u64(id), "backer", caller.String(), "amount", i64(amt))
}

// Submit records (or updates) the caller's entry for an open quest.
func Submit(cur realm, id uint64, link, note string) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if q.status(runtime.ChainHeight()) != StatusOpen {
		panic("quest is not accepting submissions")
	}
	if caller == q.Poster {
		panic("posters cannot submit to their own quest")
	}
	link = strings.TrimSpace(link)
	note = strings.TrimSpace(note)
	if link == "" || len(link) > MaxLinkLen {
		panic("link must be 1 to " + strconv.Itoa(MaxLinkLen) + " bytes")
	}
	if len(note) > MaxNoteLen {
		panic("note longer than " + strconv.Itoa(MaxNoteLen) + " bytes")
	}
	for _, s := range q.Subs {
		if s.Hunter == caller {
			s.Link, s.Note, s.Height = link, note, runtime.ChainHeight()
			logf("✏️ entry updated on quest #" + u64(id))
			return
		}
	}
	if len(q.Subs) >= MaxSubmissions {
		panic("quest is full")
	}
	q.Subs = append(q.Subs, &Submission{Hunter: caller, Link: link, Note: note, Height: runtime.ChainHeight()})
	rec(caller).Submitted++
	logf("🗡️ new entry on quest #" + u64(id))
	chain.Emit("Submit", "id", u64(id), "hunter", caller.String())
}

// Award pays the whole escrow to one hunter who submitted. Poster only,
// before the review window ends.
func Award(cur realm, id uint64, hunter address) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if caller != q.Poster {
		panic("only the poster can award")
	}
	st := q.status(runtime.ChainHeight())
	if st != StatusOpen && st != StatusReview {
		panic("quest already settled")
	}
	found := false
	for _, s := range q.Subs {
		if s.Hunter == hunter {
			found = true
			break
		}
	}
	if !found {
		panic("that address has no submission on this quest")
	}
	amt := q.Reward
	settle(q, StatusAwarded)
	q.Winner = hunter
	r := rec(hunter)
	r.Wins++
	r.EarnedUgnot += amt
	p := rec(q.Poster)
	p.PaidOut++
	p.PaidUgnot += amt
	paidOut += amt
	send(cur, hunter, amt)
	logf("🏆 quest #" + u64(id) + " paid " + gnot(amt) + " to " + short(hunter))
	chain.Emit("Award", "id", u64(id), "hunter", hunter.String(), "amount", i64(amt))
}

// Cancel withdraws a quest that has no submissions yet and refunds every
// backer. Poster only.
func Cancel(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	if caller != q.Poster {
		panic("only the poster can cancel")
	}
	if q.Settled {
		panic("quest already settled")
	}
	if len(q.Subs) > 0 {
		panic("hunters already submitted; award one or let it expire")
	}
	refundAll(cur, q, StatusCancelled)
	logf("🚫 quest #" + u64(id) + " cancelled and refunded")
	chain.Emit("Cancel", "id", u64(id))
}

// Expire can be called by anyone after the review window. Every backer
// gets their contribution back.
func Expire(cur realm, id uint64) {
	q := mustQuest(id)
	if q.Settled {
		panic("quest already settled")
	}
	if runtime.ChainHeight() <= q.Deadline+ReviewBlocks {
		panic("review window open until block " + i64(q.Deadline+ReviewBlocks))
	}
	p := rec(q.Poster)
	p.Expired++
	if len(q.Subs) > 0 {
		p.ExpiredUnpaid++
	}
	refundAll(cur, q, StatusExpired)
	logf("⌛ quest #" + u64(id) + " expired and refunded")
	chain.Emit("Expire", "id", u64(id))
}

// ---------------------------------------------------------------------------
// read helpers

// Escrowed returns the ugnot the board currently owes to unsettled quests.
func Escrowed() int64 { return escrowed }

// Balance returns the realm's actual ugnot balance.
func Balance() int64 {
	return banker.NewReadonlyBanker().GetCoin(realmAddr(), Denom)
}

// GetRecord returns a copy of an address's public record.
func GetRecord(a address) Record {
	if v := records.Get(a.String()); v != nil {
		return *(v.(*Record))
	}
	return Record{Addr: a}
}

// QuestReward returns the escrowed reward and status of a quest.
func QuestReward(id uint64) (int64, string) {
	q := mustQuest(id)
	return q.Reward, q.status(runtime.ChainHeight()).String()
}

// ---------------------------------------------------------------------------
// internals

func mustUser(cur realm) address {
	// Coins are read from the transaction envelope, so only accept direct
	// user calls: an intermediate realm or a MsgRun script could otherwise
	// reuse an envelope that was not meant for us.
	if !cur.Previous().IsUserCall() {
		panic("call this function directly with gnokey maketx call")
	}
	return cur.Previous().Address()
}

func mustPayment(min int64) int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("attach ugnot only, e.g. -send 1000000ugnot")
	}
	if sent[0].Amount < min {
		panic("attach at least " + gnot(min))
	}
	return sent[0].Amount
}

func addBacking(q *Quest, a address, amt int64) {
	k := a.String()
	prev := int64(0)
	if v := q.backers.Get(k); v != nil {
		prev = v.(int64)
	} else {
		q.backerOrder = append(q.backerOrder, a)
	}
	q.backers.Set(k, prev+amt)
	q.Reward += amt
	escrowed += amt
	rec(a).BackedUgnot += amt
}

func settle(q *Quest, st Status) {
	q.Settled = true
	q.Closed = st
	q.SettledAt = runtime.ChainHeight()
	escrowed -= q.Reward
}

func refundAll(cur realm, q *Quest, st Status) {
	settle(q, st)
	for _, a := range q.backerOrder {
		amt := q.backers.Get(a.String()).(int64)
		if amt > 0 {
			send(cur, a, amt)
		}
	}
}

func send(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amt)))
}

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/nym-brieffactory001/questboard")
}

func (q *Quest) status(h int64) Status {
	if q.Settled {
		return q.Closed
	}
	if h <= q.Deadline {
		return StatusOpen
	}
	return StatusReview
}

func mustQuest(id uint64) *Quest {
	v := quests.Get(idKey(id))
	if v == nil {
		panic("quest #" + u64(id) + " not found")
	}
	return v.(*Quest)
}

func rec(a address) *Record {
	if v := records.Get(a.String()); v != nil {
		return v.(*Record)
	}
	r := &Record{Addr: a}
	records.Set(a.String(), r)
	return r
}

func logf(s string) {
	feed = append(feed, "block "+i64(runtime.ChainHeight())+" · "+s)
	if len(feed) > 12 {
		feed = feed[len(feed)-12:]
	}
}

func idKey(id uint64) string {
	s := u64(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func u64(v uint64) string { return strconv.FormatUint(v, 10) }
func i64(v int64) string  { return strconv.FormatInt(v, 10) }

// gnot formats ugnot as GNOT with up to 6 decimals, trimmed.
func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := i64(whole)
	if frac > 0 {
		f := i64(frac)
		for len(f) < 6 {
			f = "0" + f
		}
		f = strings.TrimRight(f, "0")
		s += "." + f
	}
	return s + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func newTree() *avl.Tree { return avl.NewTree() }

func bankerBalance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}
