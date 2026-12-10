package bench

import (
	"strconv"

	"chain"
)

// SubmitBid places an active bond-backed bid on an open job. The attached
// coins must equal the computed bond exactly. Returns the new bid ID.
func SubmitBid(cur realm, jobID int, amount int64, planHash string) int {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobOpen {
		panic(ErrJobNotOpen)
	}
	if chainHeight() >= job.BidDeadlineHeight {
		panic(ErrBidDeadlinePast)
	}

	caller := cur.Previous().Address()
	if caller == job.Client {
		panic(ErrSelfBid)
	}
	if amount <= 0 || amount > MaxBudget {
		panic(ErrInvalidAmount)
	}
	if amount > job.Budget {
		panic(ErrBidAboveBudget)
	}
	if !isLowerHex64(planHash) {
		panic(ErrInvalidHash)
	}
	if len(bidsByJob[jobID]) >= MaxBidsPerJob {
		panic(ErrTooManyBids)
	}
	for _, bidID := range bidsByJob[jobID] {
		existing := bids[bidID]
		if existing != nil && existing.Freelancer == caller && existing.State == BidActive {
			panic(ErrDuplicateBid)
		}
	}

	bond := bondFor(amount)
	// Verify the attached coins before any state change.
	requireExactUgnot(bond)

	height := chainHeight()
	nextBidID++
	id := nextBidID
	bid := &Bid{
		ID:            id,
		JobID:         jobID,
		Freelancer:    caller,
		Amount:        amount,
		Bond:          bond,
		PlanHash:      planHash,
		State:         BidActive,
		CreatedHeight: height,
	}
	bids[id] = bid
	bidsByJob[jobID] = append(bidsByJob[jobID], id)
	bidIDsByAddress[caller] = append(bidIDsByAddress[caller], id)

	chain.Emit(
		"BidSubmitted",
		"jobID", strconv.Itoa(jobID),
		"bidID", strconv.Itoa(id),
		"freelancer", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"bond", strconv.FormatInt(bond, 10),
	)
	return id
}

// WithdrawBid withdraws an active bid and refunds its bond. The job must still
// be open.
func WithdrawBid(cur realm, bidID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	bid := bids[bidID]
	if bid == nil {
		panic(ErrBidNotFound)
	}
	if cur.Previous().Address() != bid.Freelancer {
		panic(ErrUnauthorized)
	}
	if bid.State != BidActive {
		panic(ErrBidNotActive)
	}
	job := jobs[bid.JobID]
	if job == nil || job.State != JobOpen {
		panic(ErrJobNotOpen)
	}

	// Effects first.
	bid.State = BidWithdrawn
	bond := bid.Bond
	// Drop the bid from the job's list so the per-job cap counts live bids
	// only and cannot be exhausted by bidding and withdrawing.
	ids := bidsByJob[bid.JobID]
	for i := 0; i < len(ids); i++ {
		if ids[i] == bidID {
			bidsByJob[bid.JobID] = append(ids[:i], ids[i+1:]...)
			break
		}
	}

	// Interactions last.
	sendUgnot(0, cur, bid.Freelancer, bond)

	chain.Emit(
		"BidWithdrawn",
		"jobID", strconv.Itoa(bid.JobID),
		"bidID", strconv.Itoa(bidID),
		"freelancer", bid.Freelancer.String(),
	)
}

// AcceptBid assigns an open job to one active bid. Every other active bid is
// rejected and its bond refunded immediately. The winner bond stays locked in
// the realm for the later delivery and dispute paths.
func AcceptBid(cur realm, jobID, bidID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if cur.Previous().Address() != job.Client {
		panic(ErrUnauthorized)
	}
	if job.State != JobOpen {
		panic(ErrJobNotOpen)
	}

	winner := bids[bidID]
	if winner == nil {
		panic(ErrBidNotFound)
	}
	if winner.JobID != jobID {
		panic(ErrForeignBid)
	}
	if winner.State != BidActive {
		panic(ErrBidNotActive)
	}
	if winner.Amount > job.Budget {
		panic(ErrBidAboveBudget)
	}
	if job.Arbiter == winner.Freelancer {
		panic(ErrArbiterConflict)
	}

	// Effects first: settle the winner, every loser, then the job.
	winner.State = BidAccepted

	var recipients []address
	var amounts []int64
	for _, otherID := range bidsByJob[jobID] {
		other := bids[otherID]
		if other == nil || other.ID == bidID || other.State != BidActive {
			continue
		}
		other.State = BidRejected
		recipients = append(recipients, other.Freelancer)
		amounts = append(amounts, other.Bond)
		chain.Emit(
			"BondRefunded",
			"jobID", strconv.Itoa(jobID),
			"bidID", strconv.Itoa(other.ID),
			"freelancer", other.Freelancer.String(),
			"amount", strconv.FormatInt(other.Bond, 10),
		)
	}

	job.State = JobAssigned
	job.AcceptedBidID = bidID
	job.DeliveryDeadline = addHeight(chainHeight(), job.DeliveryWindowBlocks)
	stats.OpenJobs--

	// Emit and interact only after every persisted field is settled.
	chain.Emit(
		"BidAccepted",
		"jobID", strconv.Itoa(jobID),
		"bidID", strconv.Itoa(bidID),
		"freelancer", winner.Freelancer.String(),
		"deliveryDeadline", strconv.FormatInt(job.DeliveryDeadline, 10),
	)
	for i := 0; i < len(recipients); i++ {
		sendUgnot(0, cur, recipients[i], amounts[i])
	}
}
