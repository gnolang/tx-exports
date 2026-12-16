// Package questboard is the tavern's job board on gno.land.
// Patrons post quests with a GNOT reward held in escrow by this realm.
// Adventurers (people or AI agents) claim them, submit proof, and get paid
// the moment the patron accepts. Money only moves when the work is accepted.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1"
)

var (
	admin     address
	feeBps    int64 = 100 // 1% tavern fee, taken only from paid rewards
	feesOwed  int64       // collected fees not yet withdrawn
	escrowed  int64       // rewards currently held for live quests
	paidOut   int64       // total ugnot paid to adventurers
	nextID    uint64
	quests    = avl.NewTree() // idKey -> *Quest
	stats     = avl.NewTree() // addr -> *questrep.Stats
	reviewers = avl.NewTree() // addr -> *Reviewer
	revOrder  []address       // stable order for drawing reviewers

	// ReviewerMinScore is the reputation needed to self-register as a reviewer.
	ReviewerMinScore = 20
)

func init() {
	admin = unsafe.OriginCaller()
}

// ---------------------------------------------------------------- patrons

// PostQuest funds a new quest with the ugnot sent along with the call.
// deadlineHours: hours from now until proof is due (1..2160).
// proofKind: any | link | commit | package.
// bidding: if true, adventurers bid and the patron picks one with Assign.
func PostQuest(cur realm, title, description string, deadlineHours int64, proofKind string, bidding bool) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("quests must be posted by a user call (gnokey maketx call or a wallet)")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitle {
		panic("title must be 1-100 characters")
	}
	if len(description) > maxDescription {
		panic("description is too long")
	}
	if deadlineHours < 1 || deadlineHours > maxDeadlineHrs {
		panic("deadline must be between 1 hour and 90 days")
	}
	if proofKind == "" {
		proofKind = ProofAny
	}
	if !validKind(proofKind) {
		panic("proof kind must be any, link, commit or package")
	}
	reward := ugnotSent(unsafe.OriginSend())
	if reward < minReward {
		panic("send at least 0.1 GNOT (100000ugnot) as the reward")
	}

	patron := cur.Previous().Address()
	nextID++
	q := &Quest{
		ID:          nextID,
		Title:       title,
		Description: description,
		Reward:      reward,
		Patron:      patron,
		ProofKind:   proofKind,
		Bidding:     bidding,
		Deadline:    time.Now().Add(time.Duration(deadlineHours) * time.Hour),
		CreatedAt:   time.Now(),
		Status:      StatusOpen,
	}
	q.log(ufmt.Sprintf("Posted by %s with %s in escrow", short(patron), fmtGNOT(reward)))
	quests.Set(idKey(q.ID), q)
	escrowed += reward
	st := statsOf(patron)
	st.Posted++
	chain.Emit("QuestPosted", "id", idKey(q.ID), "patron", patron.String(), "reward", ufmt.Sprintf("%d", reward))
	return q.ID
}

// Cancel refunds the patron. Only possible while nobody holds the quest.
func Cancel(cur realm, id uint64) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	requirePatron(q, caller)
	if q.Status != StatusOpen {
		panic("only open quests can be cancelled")
	}
	if q.LastRejected != "" && time.Now().Before(q.LastRejectAt.Add(disputeWindow)) {
		panic("the rejected adventurer can still dispute; wait for the dispute window to close")
	}
	q.Status = StatusCancelled
	escrowed -= q.Reward
	send(cur, q.Patron, q.Reward)
	q.log("Cancelled; reward refunded to the patron")
	chain.Emit("QuestCancelled", "id", idKey(q.ID))
}

// Assign picks an adventurer from the bids on a bidding quest.
func Assign(cur realm, id uint64, adventurer address) {
	q := mustGet(id)
	requirePatron(q, cur.Previous().Address())
	if q.Status != StatusOpen || !q.Bidding {
		panic("quest is not taking bids")
	}
	if !q.hasBid(adventurer) {
		panic("that address did not bid on this quest")
	}
	q.Adventurer = adventurer
	q.Status = StatusClaimed
	q.Bids = nil
	q.LastRejected = ""
	q.log(ufmt.Sprintf("Patron assigned the quest to %s", short(adventurer)))
	chain.Emit("QuestClaimed", "id", idKey(q.ID), "adventurer", adventurer.String())
}

// Accept pays the adventurer immediately, minus the tavern fee.
func Accept(cur realm, id uint64) {
	q := mustGet(id)
	requirePatron(q, cur.Previous().Address())
	if q.Status != StatusSubmitted {
		panic("there is no submitted proof to accept")
	}
	payAdventurer(cur, q)
	q.log("Accepted by the patron")
}

// Reject sends the work back with a reason. The quest reopens for anyone,
// and the rejected adventurer may open a dispute while it stays unclaimed.
func Reject(cur realm, id uint64, reason string) {
	q := mustGet(id)
	requirePatron(q, cur.Previous().Address())
	if q.Status != StatusSubmitted {
		panic("there is no submitted proof to reject")
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > maxReason {
		panic("give a reason (1-500 characters)")
	}
	statsOf(q.Adventurer).Rejected++
	q.LastRejected = q.Adventurer
	q.LastRejectAt = time.Now()
	q.RejectReason = reason
	q.RejectedProof = q.Proof
	q.log(ufmt.Sprintf("Rejected: %s", reason))
	q.Adventurer = ""
	q.Proof = ""
	q.Status = StatusOpen
	chain.Emit("QuestRejected", "id", idKey(q.ID))
}

// ExtendDeadline gives more time, e.g. after a quest reopens.
func ExtendDeadline(cur realm, id uint64, extraHours int64) {
	q := mustGet(id)
	requirePatron(q, cur.Previous().Address())
	if q.Final() || q.Status == StatusDisputed {
		panic("quest is closed")
	}
	if extraHours < 1 || extraHours > maxDeadlineHrs {
		panic("extension must be between 1 hour and 90 days")
	}
	base := q.Deadline
	if time.Now().After(base) {
		base = time.Now()
	}
	q.Deadline = base.Add(time.Duration(extraHours) * time.Hour)
	q.log(ufmt.Sprintf("Deadline extended by %d hours", extraHours))
}

// Release frees a quest whose adventurer missed the deadline without proof.
func Release(cur realm, id uint64) {
	q := mustGet(id)
	requirePatron(q, cur.Previous().Address())
	if q.Status != StatusClaimed {
		panic("quest is not claimed")
	}
	if !time.Now().After(q.Deadline) {
		panic("the adventurer still has time until the deadline")
	}
	q.log(ufmt.Sprintf("Released: %s missed the deadline", short(q.Adventurer)))
	q.Adventurer = ""
	q.Status = StatusOpen
}

// ------------------------------------------------------------ adventurers

// Claim takes an open quest. On a bidding quest it places a bid instead.
func Claim(cur realm, id uint64) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.Status != StatusOpen {
		panic("quest is not open")
	}
	if caller == q.Patron {
		panic("patrons cannot claim their own quest")
	}
	if !time.Now().Before(q.Deadline) {
		panic("quest deadline has passed")
	}
	if q.Bidding {
		if q.hasBid(caller) {
			panic("you already bid on this quest")
		}
		if len(q.Bids) >= maxBids {
			panic("this quest has the maximum number of bids")
		}
		q.Bids = append(q.Bids, caller)
		q.log(ufmt.Sprintf("Bid from %s", short(caller)))
		chain.Emit("QuestBid", "id", idKey(q.ID), "adventurer", caller.String())
		return
	}
	q.Adventurer = caller
	q.Status = StatusClaimed
	q.LastRejected = ""
	q.log(ufmt.Sprintf("Claimed by %s", short(caller)))
	chain.Emit("QuestClaimed", "id", idKey(q.ID), "adventurer", caller.String())
}

// Abandon gives a claimed quest back to the board.
func Abandon(cur realm, id uint64) {
	q := mustGet(id)
	if q.Status != StatusClaimed || q.Adventurer != cur.Previous().Address() {
		panic("you are not working on this quest")
	}
	q.log(ufmt.Sprintf("Abandoned by %s", short(q.Adventurer)))
	q.Adventurer = ""
	q.Status = StatusOpen
}

// SubmitProof hands in the work. For package proofs, give the deployed
// package path (gno.land/p/... or gno.land/r/...): the quest page links
// straight to its source on gnoweb.
func SubmitProof(cur realm, id uint64, proof string) {
	q := mustGet(id)
	if q.Status != StatusClaimed || q.Adventurer != cur.Previous().Address() {
		panic("you are not working on this quest")
	}
	proof = strings.TrimSpace(proof)
	validateProof(q.ProofKind, proof)
	q.Proof = proof
	q.SubmittedAt = time.Now()
	q.Status = StatusSubmitted
	q.log(ufmt.Sprintf("Proof submitted: %s", proof))
	chain.Emit("ProofSubmitted", "id", idKey(q.ID), "proof", proof)
}

// ---------------------------------------------------------------- internals

func payAdventurer(cur realm, q *Quest) {
	if q.Status == StatusPaid {
		panic("quest already paid")
	}
	fee := q.Reward * feeBps / 10_000
	pay := q.Reward - fee
	q.Status = StatusPaid
	q.FeePaid = fee
	escrowed -= q.Reward
	feesOwed += fee
	paidOut += pay
	send(cur, q.Adventurer, pay)

	st := statsOf(q.Adventurer)
	st.Completed++
	st.Earned += pay
	statsOf(q.Patron).Paid += pay
	q.log(ufmt.Sprintf("Paid %s to %s (tavern fee %s)", fmtGNOT(pay), short(q.Adventurer), fmtGNOT(fee)))
	chain.Emit("QuestPaid", "id", idKey(q.ID), "adventurer", q.Adventurer.String(), "amount", ufmt.Sprintf("%d", pay))
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func ugnotSent(coins chain.Coins) int64 {
	var total int64
	for _, c := range coins {
		if c.Denom != "ugnot" {
			panic("rewards must be paid in ugnot")
		}
		total += c.Amount
	}
	return total
}

func mustGet(id uint64) *Quest {
	v := quests.Get(idKey(id))
	if v == nil {
		panic("quest not found")
	}
	return v.(*Quest)
}

func requirePatron(q *Quest, caller address) {
	if caller != q.Patron {
		panic("only the patron can do this")
	}
}

func statsOf(a address) *questrep.Stats {
	v := stats.Get(a.String())
	if v == nil {
		st := &questrep.Stats{}
		stats.Set(a.String(), st)
		return st
	}
	return v.(*questrep.Stats)
}

// ---------------------------------------------------------------- admin

// SetFee sets the tavern fee in basis points (max 500 = 5%).
func SetFee(cur realm, bps int64) {
	requireAdmin(cur)
	if bps < 0 || bps > 500 {
		panic("fee must be between 0 and 500 basis points")
	}
	feeBps = bps
}

// WithdrawFees sends collected fees (never escrow) to an address.
func WithdrawFees(cur realm, to address) {
	requireAdmin(cur)
	amt := feesOwed
	feesOwed = 0
	send(cur, to, amt)
}

// TransferAdmin hands the tavern keys to someone else.
func TransferAdmin(cur realm, to address) {
	requireAdmin(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the tavern keeper can do this")
	}
}

// ---------------------------------------------------------------- reads

// Stats returns the reputation record of an address. Other realms import
// this together with gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1 to gate on it.
func Stats(addr address) questrep.Stats {
	v := stats.Get(addr.String())
	if v == nil {
		return questrep.Stats{}
	}
	return *(v.(*questrep.Stats))
}

// Score is Stats(addr).Score().
func Score(addr address) int { return Stats(addr).Score() }

// Completed is the number of quests an address got paid for.
func Completed(addr address) int { return Stats(addr).Completed }

// Earned is the total ugnot an address earned from quests.
func Earned(addr address) int64 { return Stats(addr).Earned }

// AcceptanceRate is the share of reviewed submissions accepted, in percent.
func AcceptanceRate(addr address) int { return Stats(addr).AcceptanceRate() }

// Admin returns the tavern keeper's address.
func Admin() address { return admin }

// FeeBps returns the tavern fee in basis points.
func FeeBps() int64 { return feeBps }

// Totals returns escrow, paid out and fees owed, in ugnot.
func Totals() (int64, int64, int64) { return escrowed, paidOut, feesOwed }

// QuestCount is the number of quests ever posted.
func QuestCount() uint64 { return nextID }
