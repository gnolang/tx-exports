// Package guildhall is the Guildhall v2 bounty board realm. Two quest
// kinds share one board: a Slots quest escrows its attached GNOT across
// equal per-slot shares (one claim each, a 1-slot quest behaves like v1),
// and a Contest quest escrows one reward that the poster either awards to
// an entry or lets lapse into an equal split among valid entrants.
package guildhall

import (
	"strconv"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-ololade001/guild/v1"
)

var (
	// quests maps a zero-padded decimal quest id to a quest (interface).
	// The fixed-width padding keeps AVL iteration in numeric id order.
	quests = avl.NewTree()
	// active holds the same keys for quests that still escrow GNOT, so the
	// board never walks fully settled rows.
	active = avl.NewTree()
	// profiles maps an address string to *profile.
	profiles = avl.NewTree()

	questSeq seqid.ID

	escrowTotal int64 // ugnot currently locked in live quests
	paidTotal   int64 // ugnot paid out to workers, all time
)

// minShareUgnot is the smallest reward a post may lock: each slots share
// and each contest reward must reach it (0.1 GNOT), or the quest is dust
// that costs more in fees than it pays out.
const minShareUgnot int64 = 100000

// quest is the realm's read-only handle on either quest kind. Crossing
// functions and Render only ever call getters on it, never methods that
// mutate a stored quest outside the audited transitions.
type quest interface {
	ID() uint64
	Kind() guild.Kind
	Poster() address
	Title() string
	Spec() string
	Deadline() int64
	ReviewBlocks() int64
	History() []guild.Event
	Phase(h int64) string
	Live(h int64) bool
	Escrowed() int64
}

// profile aggregates an address's activity as poster and as worker.
type profile struct {
	Posted       int
	Paid         int
	Accepted     int
	AutoAccepted int
	Splits       int // contest split shares received
	Earned       int64
	Spent        int64
	PostedIDs    []uint64
	PaidIDs      []uint64
}

// ── Posting ─────────────────────────────────────────────────────────────

// PostSlots escrows the attached ugnot as a slots quest's total; each of
// `slots` slots earns an equal share. The send and the direct-user-call
// check are a pair: OriginSend describes coins that landed at this realm
// only when the caller is a pure EOA, so anything else (maketx run
// scripts, intermediary realms) is rejected first.
func PostSlots(cur realm, title, spec string, slots int, leaseBlocks, reviewBlocks, deadline int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("PostSlots must be called directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach a positive ugnot reward with -send")
	}
	if slots > 0 && sent[0].Amount/int64(slots) < minShareUgnot {
		panic("each slot must pay at least 0.1 GNOT")
	}
	poster := cur.Previous().Address()
	h := runtime.ChainHeight()
	id := uint64(questSeq.Next())
	q, err := guild.NewSlots(id, poster, title, spec, sent[0].Amount, slots, leaseBlocks, reviewBlocks, deadline, h)
	if err != nil {
		panic(err)
	}
	quests.Set(questKey(id), q)
	active.Set(questKey(id), q)
	escrowTotal += q.Total()
	p := getProfile(poster)
	p.Posted++
	p.PostedIDs = append(p.PostedIDs, id)
	chain.Emit("QuestPosted",
		"id", ufmt.Sprintf("%d", id),
		"kind", "slots",
		"poster", poster.String(),
		"total", ufmt.Sprintf("%d", q.Total()),
		"slots", ufmt.Sprintf("%d", slots))
	return id
}

// PostContest escrows the attached ugnot as a contest's single reward.
func PostContest(cur realm, title, spec string, maxEntries int, reviewBlocks, deadline int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("PostContest must be called directly by a user (maketx call)")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach a positive ugnot reward with -send")
	}
	if sent[0].Amount < minShareUgnot {
		panic("contest reward must be at least 0.1 GNOT")
	}
	poster := cur.Previous().Address()
	h := runtime.ChainHeight()
	id := uint64(questSeq.Next())
	q, err := guild.NewContest(id, poster, title, spec, sent[0].Amount, maxEntries, reviewBlocks, deadline, h)
	if err != nil {
		panic(err)
	}
	quests.Set(questKey(id), q)
	active.Set(questKey(id), q)
	escrowTotal += q.Reward()
	p := getProfile(poster)
	p.Posted++
	p.PostedIDs = append(p.PostedIDs, id)
	chain.Emit("QuestPosted",
		"id", ufmt.Sprintf("%d", id),
		"kind", "contest",
		"poster", poster.String(),
		"reward", ufmt.Sprintf("%d", q.Reward()),
		"max_entries", ufmt.Sprintf("%d", maxEntries))
	return id
}

// ── Slots quest calls ───────────────────────────────────────────────────

// Claim lets the caller take the lowest free slot on a slots quest under a
// fresh lease.
func Claim(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustSlots(id)
	idx, err := q.Claim(caller, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	chain.Emit("QuestClaimed",
		"id", ufmt.Sprintf("%d", id),
		"slot", ufmt.Sprintf("%d", idx),
		"worker", caller.String(),
		"lease_end", ufmt.Sprintf("%d", q.Slot(idx).LeaseEnd))
}

// Submit turns in the caller's proof: on a slots quest it submits their
// claimed slot; on a contest it files an entry.
func Submit(cur realm, id uint64, proofURL, note string) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	h := runtime.ChainHeight()
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		idx, err := qq.Submit(caller, h, proofURL, note)
		if err != nil {
			panic(err)
		}
		chain.Emit("QuestSubmitted",
			"id", ufmt.Sprintf("%d", id),
			"slot", ufmt.Sprintf("%d", idx),
			"worker", caller.String(),
			"proof", proofURL)
	case *guild.ContestQuest:
		idx, err := qq.Enter(caller, h, proofURL, note)
		if err != nil {
			panic(err)
		}
		chain.Emit("QuestSubmitted",
			"id", ufmt.Sprintf("%d", id),
			"entry", ufmt.Sprintf("%d", idx),
			"worker", caller.String(),
			"proof", proofURL)
	default:
		panic(guild.ErrWrongKind)
	}
}

// Accept pays a slot's share to its worker; poster only, no time limit.
func Accept(cur realm, id uint64, slot int) {
	caller := cur.Previous().Address()
	q := mustSlots(id)
	if err := q.Accept(caller, runtime.ChainHeight(), slot); err != nil {
		panic(err)
	}
	paySlot(cur, q, slot, false)
}

// Reject sends a submitted slot back to Free inside its review window —
// or, when the quest can no longer be claimed, refunds the share to the
// poster in the same call.
func Reject(cur realm, id uint64, slot int, reason string) {
	caller := cur.Previous().Address()
	q := mustSlots(id)
	refund, err := q.Reject(caller, runtime.ChainHeight(), slot, reason)
	if err != nil {
		panic(err)
	}
	if refund > 0 {
		escrowTotal -= refund
		dropIfSettled(q)
		pay(cur, q.Poster(), refund)
		chain.Emit("QuestRefunded",
			"id", ufmt.Sprintf("%d", id),
			"amount", ufmt.Sprintf("%d", refund))
	}
	chain.Emit("QuestRejected",
		"id", ufmt.Sprintf("%d", id),
		"slot", ufmt.Sprintf("%d", slot),
		"poster", caller.String(),
		"reason", reason)
}

// ── Contest quest calls ─────────────────────────────────────────────────

// Award picks a contest entry and pays it the whole reward; poster only,
// inside the judging window after the deadline.
func Award(cur realm, id uint64, entry int) {
	caller := cur.Previous().Address()
	q := mustContest(id)
	if err := q.Award(caller, runtime.ChainHeight(), entry); err != nil {
		panic(err)
	}
	w := q.Entry(entry).Worker
	// State, index and totals move before coins do.
	escrowTotal -= q.Reward()
	recordPayout(q.Poster(), w, q.ID(), q.Reward(), false)
	dropIfSettled(q)
	pay(cur, w, q.Reward())
	chain.Emit("ContestAwarded",
		"id", ufmt.Sprintf("%d", id),
		"entry", ufmt.Sprintf("%d", entry),
		"worker", w.String(),
		"amount", ufmt.Sprintf("%d", q.Reward()))
}

// Disqualify marks a contest entry out of the running; poster only,
// inside the judging window (and while entries are open).
func Disqualify(cur realm, id uint64, entry int, reason string) {
	caller := cur.Previous().Address()
	q := mustContest(id)
	if err := q.Disqualify(caller, runtime.ChainHeight(), entry, reason); err != nil {
		panic(err)
	}
	chain.Emit("EntryDisqualified",
		"id", ufmt.Sprintf("%d", id),
		"entry", ufmt.Sprintf("%d", entry),
		"poster", caller.String(),
		"reason", reason)
}

// ── Shared settlement calls ─────────────────────────────────────────────

// ClaimPayout pays the worker when the poster went silent: on a slots
// quest it pays the caller's submitted slot once its review window lapses;
// on a contest, once the judging window lapses anyone may trigger the
// equal split among valid entries (the remainder returns to the poster).
func ClaimPayout(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	h := runtime.ChainHeight()
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		idx, err := qq.AutoAccept(caller, h)
		if err != nil {
			panic(err)
		}
		paySlot(cur, qq, idx, true)
	case *guild.ContestQuest:
		payees, share, remainder, err := qq.Split(h)
		if err != nil {
			panic(err)
		}
		// All state, index and totals settle before any coin moves.
		escrowTotal -= qq.Reward()
		paidTotal += qq.Reward() - remainder
		pp := getProfile(qq.Poster())
		pp.Spent += qq.Reward() - remainder
		for _, w := range payees {
			wp := getProfile(w)
			wp.Paid++
			wp.Splits++
			wp.Earned += share
			wp.PaidIDs = append(wp.PaidIDs, qq.ID())
		}
		dropIfSettled(qq)
		if share > 0 {
			for _, w := range payees {
				pay(cur, w, share)
			}
		}
		if remainder > 0 {
			pay(cur, qq.Poster(), remainder)
		}
		chain.Emit("ContestSplit",
			"id", ufmt.Sprintf("%d", id),
			"entrants", ufmt.Sprintf("%d", len(payees)),
			"share", ufmt.Sprintf("%d", share))
	}
}

// Refund returns what is still claimable to the poster once the deadline
// passed: a slots quest refunds every Free slot's share (Submitted slots
// settle by Accept/Reject/ClaimPayout), a contest refunds the whole reward
// when no valid entries remain.
func Refund(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	h := runtime.ChainHeight()
	var refund int64
	var err error
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		refund, err = qq.Refund(caller, h)
	case *guild.ContestQuest:
		refund, err = qq.Refund(caller, h)
	default:
		panic(guild.ErrWrongKind)
	}
	if err != nil {
		panic(err)
	}
	escrowTotal -= refund
	dropIfSettled(q)
	if refund > 0 {
		pay(cur, q.Poster(), refund)
	}
	chain.Emit("QuestRefunded",
		"id", ufmt.Sprintf("%d", id),
		"amount", ufmt.Sprintf("%d", refund))
}

// Cancel withdraws a quest and returns what can no longer be claimed to
// the poster: a slots quest closes to new claims and refunds every Free
// slot's share (slots being worked or reviewed continue), a contest may
// only cancel while it has no entries.
func Cancel(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustQuest(id)
	h := runtime.ChainHeight()
	var refund int64
	var err error
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		refund, err = qq.Cancel(caller, h)
	case *guild.ContestQuest:
		refund, err = qq.Cancel(caller, h)
	default:
		panic(guild.ErrWrongKind)
	}
	if err != nil {
		panic(err)
	}
	escrowTotal -= refund
	dropIfSettled(q)
	if refund > 0 {
		pay(cur, q.Poster(), refund)
	}
	chain.Emit("QuestCancelled",
		"id", ufmt.Sprintf("%d", id),
		"amount", ufmt.Sprintf("%d", refund))
}

// ── Internals ───────────────────────────────────────────────────────────

// paySlot settles a Paid slot: state and totals move before coins do.
func paySlot(cur realm, q *guild.SlotsQuest, idx int, auto bool) {
	s := q.Slot(idx)
	escrowTotal -= q.Share()
	recordPayout(q.Poster(), s.Worker, q.ID(), q.Share(), auto)
	dropIfSettled(q)
	pay(cur, s.Worker, q.Share())
	autoStr := "false"
	if auto {
		autoStr = "true"
	}
	chain.Emit("QuestPaid",
		"id", ufmt.Sprintf("%d", q.ID()),
		"slot", ufmt.Sprintf("%d", idx),
		"worker", s.Worker.String(),
		"amount", ufmt.Sprintf("%d", q.Share()),
		"auto", autoStr)
}

// dropIfSettled removes a quest from the active index once nothing is
// escrowed for it anymore.
func dropIfSettled(q quest) {
	if q.Escrowed() == 0 {
		active.Remove(questKey(q.ID()))
	}
}

// pay sends ugnot out of the realm. The banker is made inside the call and
// never stored: a stored banker would be a permanent spending grant. cur is
// always the caller's live realm value, which is what authorizes the send.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// recordPayout credits a worker's payout and the poster's spend.
func recordPayout(poster, worker address, id uint64, amount int64, auto bool) {
	paidTotal += amount
	wp := getProfile(worker)
	wp.Paid++
	wp.Earned += amount
	wp.PaidIDs = append(wp.PaidIDs, id)
	if auto {
		wp.AutoAccepted++
	} else {
		wp.Accepted++
	}
	pp := getProfile(poster)
	pp.Spent += amount
}

func mustQuest(id uint64) quest {
	q, ok := quests.Get(questKey(id)).(quest)
	if !ok || q == nil {
		panic("quest not found: " + strconv.FormatUint(id, 10))
	}
	return q
}

func mustSlots(id uint64) *guild.SlotsQuest {
	q, ok := mustQuest(id).(*guild.SlotsQuest)
	if !ok {
		panic(guild.ErrWrongKind)
	}
	return q
}

func mustContest(id uint64) *guild.ContestQuest {
	q, ok := mustQuest(id).(*guild.ContestQuest)
	if !ok {
		panic(guild.ErrWrongKind)
	}
	return q
}

func getProfile(addr address) *profile {
	key := addr.String()
	if p, ok := profiles.Get(key).(*profile); ok && p != nil {
		return p
	}
	p := &profile{}
	profiles.Set(key, p)
	return p
}

// findProfile reads a profile without creating one, for Render.
func findProfile(addr address) *profile {
	p, _ := profiles.Get(addr.String()).(*profile)
	return p
}

// questKey zero-pads the id to a fixed 20 digits so AVL keys iterate in
// numeric order ("2" sorts before "10"). ufmt's width flag is a no-op for
// ints, so the padding is built by hand.
func questKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
