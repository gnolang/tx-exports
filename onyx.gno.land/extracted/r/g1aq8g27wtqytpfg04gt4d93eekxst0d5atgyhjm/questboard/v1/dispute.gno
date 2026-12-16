package questboard

import (
	"chain"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// OpenDispute asks three reviewers to decide. The adventurer can open one:
//   - when their proof is still unreviewed after the deadline (patron went quiet), or
//   - within 72 hours of a rejection, while nobody else has claimed the quest.
func OpenDispute(cur realm, id uint64) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now()

	switch {
	case q.Status == StatusSubmitted && q.Adventurer == caller:
		if !now.After(q.Deadline) {
			panic("the patron can review until the deadline; dispute after it passes")
		}
	case q.Status == StatusOpen && q.LastRejected == caller:
		if now.After(q.LastRejectAt.Add(disputeWindow)) {
			panic("the 72 hour dispute window has closed")
		}
		// Put the rejected submission back under review.
		q.Adventurer = caller
		q.Proof = q.RejectedProof
		q.Bids = nil
		statsOf(caller).Rejected-- // the verdict now comes from the reviewers
	default:
		panic("only the adventurer can dispute: after the deadline with unreviewed proof, or within 72h of a rejection")
	}

	panel := drawReviewers(q)
	q.Status = StatusDisputed
	q.LastRejected = ""
	q.Dispute = &Dispute{OpenedAt: now, Reviewers: panel, Votes: map[string]bool{}}
	q.log(ufmt.Sprintf("Dispute opened by %s; reviewers %s, %s, %s", short(caller), short(panel[0]), short(panel[1]), short(panel[2])))
	chain.Emit("DisputeOpened", "id", idKey(q.ID))
}

// Vote is cast by one of the three drawn reviewers.
// payOut=true releases the reward to the adventurer, false refunds the patron.
// The first side to reach two votes wins and the money moves at once.
func Vote(cur realm, id uint64, payOut bool) {
	q := mustGet(id)
	caller := cur.Previous().Address()
	if q.Status != StatusDisputed || q.Dispute == nil || q.Dispute.Decided {
		panic("quest has no open dispute")
	}
	d := q.Dispute
	if !inPanel(d, caller) {
		panic("you are not a reviewer on this dispute")
	}
	if _, voted := d.Votes[caller.String()]; voted {
		panic("you already voted")
	}
	d.Votes[caller.String()] = payOut
	reviewerOf(caller).Votes++
	side := "refund the patron"
	if payOut {
		side = "pay the adventurer"
	}
	q.log(ufmt.Sprintf("%s voted to %s", short(caller), side))

	yes, no := 0, 0
	for _, v := range d.Votes {
		if v {
			yes++
		} else {
			no++
		}
	}
	if yes < 2 && no < 2 {
		return
	}
	d.Decided = true
	d.PayOut = yes >= 2
	for addr, v := range d.Votes {
		if v == d.PayOut {
			reviewerOf(address(addr)).Agreed++
		}
	}
	if d.PayOut {
		statsOf(q.Adventurer).DisputesWon++
		payAdventurer(cur, q)
		q.log("Reviewers decided: pay the adventurer")
	} else {
		statsOf(q.Adventurer).DisputesLost++
		q.Status = StatusRefunded
		escrowed -= q.Reward
		send(cur, q.Patron, q.Reward)
		q.log(ufmt.Sprintf("Reviewers decided: refund %s to the patron", fmtGNOT(q.Reward)))
		chain.Emit("QuestRefunded", "id", idKey(q.ID))
	}
}

// drawReviewers picks 3 active reviewers who are not party to the quest,
// rotating through the list by quest ID so the same people aren't always drawn.
func drawReviewers(q *Quest) []address {
	n := len(revOrder)
	var panel []address
	for i := 0; i < n && len(panel) < reviewersPer; i++ {
		a := revOrder[(int(q.ID)+i)%n]
		r := reviewerOf(a)
		if !r.Active || a == q.Patron || a == q.Adventurer {
			continue
		}
		panel = append(panel, a)
	}
	if len(panel) < reviewersPer {
		panic("not enough eligible reviewers to open a dispute")
	}
	return panel
}

func inPanel(d *Dispute, a address) bool {
	for _, r := range d.Reviewers {
		if r == a {
			return true
		}
	}
	return false
}

func reviewerOf(a address) *Reviewer {
	v := reviewers.Get(a.String())
	if v == nil {
		r := &Reviewer{Addr: a}
		reviewers.Set(a.String(), r)
		revOrder = append(revOrder, a)
		return r
	}
	return v.(*Reviewer)
}

// ApplyAsReviewer lets anyone with enough quest reputation join the panel pool.
func ApplyAsReviewer(cur realm) {
	caller := cur.Previous().Address()
	if Score(caller) < ReviewerMinScore {
		panic(ufmt.Sprintf("you need a quest score of %d to review", ReviewerMinScore))
	}
	reviewerOf(caller).Active = true
}

// AddReviewer is used by the tavern keeper to seed the reviewer pool.
func AddReviewer(cur realm, a address) {
	requireAdmin(cur)
	if !a.IsValid() {
		panic("invalid address")
	}
	reviewerOf(a).Active = true
}

// RemoveReviewer takes a reviewer out of future draws.
func RemoveReviewer(cur realm, a address) {
	requireAdmin(cur)
	reviewerOf(a).Active = false
}

// IsReviewer reports whether an address can be drawn for disputes.
func IsReviewer(a address) bool {
	v := reviewers.Get(a.String())
	return v != nil && v.(*Reviewer).Active
}
