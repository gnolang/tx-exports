package bench

import (
	"strconv"

	"chain"
)

// PostJob creates a funded open job. The attached coins must equal budget
// exactly. The client is derived from the realm context, never from an
// argument. Returns the new job ID.
func PostJob(cur realm, title, descriptionHash, category, skills string, budget, bidWindowBlocks, deliveryWindowBlocks, reviewWindowBlocks int64, arbiter address) int {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}

	client := cur.Previous().Address()

	if len(title) == 0 || len(title) > MaxTitleLen {
		panic(ErrInvalidTitle)
	}
	if !isValidUTF8(title) {
		panic(ErrInvalidTitle)
	}
	if !isLowerHex64(descriptionHash) {
		panic(ErrInvalidHash)
	}
	if len(category) > MaxCategoryLen || !isValidUTF8(category) {
		panic(ErrInvalidCategory)
	}
	if len(skills) > MaxSkillsLen || !isValidUTF8(skills) {
		panic(ErrInvalidSkills)
	}
	if budget <= 0 || budget > MaxBudget {
		panic(ErrInvalidBudget)
	}
	if !isValidWindow(bidWindowBlocks) || !isValidWindow(deliveryWindowBlocks) || !isValidWindow(reviewWindowBlocks) {
		panic(ErrInvalidWindow)
	}
	if !arbiter.IsValid() || arbiter == client {
		panic(ErrInvalidArbiter)
	}

	// Verify the attached coins before any state change.
	requireExactUgnot(budget)

	ensureInit()
	height := chainHeight()
	nextJobID++
	id := nextJobID

	job := &Job{
		ID:                   id,
		Client:               client,
		Title:                title,
		DescriptionHash:      descriptionHash,
		Category:             category,
		Skills:               skills,
		Budget:               budget,
		Escrow:               budget,
		BidDeadlineHeight:    addHeight(height, bidWindowBlocks),
		DeliveryDeadline:     0,
		DeliveryWindowBlocks: deliveryWindowBlocks,
		ReviewWindowBlocks:   reviewWindowBlocks,
		Arbiter:              arbiter,
		State:                JobOpen,
		AcceptedBidID:        0,
		CreatedHeight:        height,
		DisputeDeadline:      0,
	}
	jobs[id] = job
	jobIDs = append(jobIDs, id)
	stats.JobsPosted++
	stats.OpenJobs++
	profileFor(client).ClientJobs++

	chain.Emit(
		"JobPosted",
		"jobID", strconv.Itoa(id),
		"client", client.String(),
		"budget", strconv.FormatInt(budget, 10),
		"bidDeadlineHeight", strconv.FormatInt(job.BidDeadlineHeight, 10),
	)
	return id
}

// CancelJob cancels an open job. The client gets the escrow back, every still
// active bid is marked rejected and its bond is refunded. Withdrawn and
// terminal bids are left untouched.
func CancelJob(cur realm, jobID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	caller := cur.Previous().Address()
	if caller != job.Client {
		panic(ErrUnauthorized)
	}
	if job.State != JobOpen {
		panic(ErrJobNotOpen)
	}

	// Effects first.
	escrow := job.Escrow
	job.Escrow = 0
	job.State = JobCancelled
	stats.JobsCancelled++
	stats.OpenJobs--

	var recipients []address
	var amounts []int64
	for _, bidID := range bidsByJob[jobID] {
		bid := bids[bidID]
		if bid == nil || bid.State != BidActive {
			continue
		}
		bid.State = BidRejected
		recipients = append(recipients, bid.Freelancer)
		amounts = append(amounts, bid.Bond)
		chain.Emit(
			"BidRejected",
			"jobID", strconv.Itoa(jobID),
			"bidID", strconv.Itoa(bidID),
			"freelancer", bid.Freelancer.String(),
		)
	}

	// Interactions last.
	sendUgnot(0, cur, job.Client, escrow)
	for i := 0; i < len(recipients); i++ {
		sendUgnot(0, cur, recipients[i], amounts[i])
	}

	chain.Emit("JobCancelled", "jobID", strconv.Itoa(jobID), "client", job.Client.String())
}
