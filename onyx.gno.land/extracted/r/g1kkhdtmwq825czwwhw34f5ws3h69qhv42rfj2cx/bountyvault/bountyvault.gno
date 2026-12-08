// Package bountyvault is a bounty board with escrow.
//
// A creator sends the reward with CreateBounty and the realm holds it. A
// candidate applies, the creator assigns one, the worker submits a link or a
// hash, and the creator accepts it. Every other way a bounty can end is fixed
// when it is created:
//
//   - no submission by the work deadline: the creator is refunded;
//   - no acceptance and no dispute for 48 hours after a submission: the
//     worker is paid in full;
//   - a dispute: the arbiter named at creation splits the reward within 48
//     hours, otherwise the worker gets half (rounded down) and the creator
//     the rest.
//
// There is no administrator. No call changes the terms of a bounty, and no
// call can send escrowed coins anywhere but to its creator or its worker.
// A realm does not run on a clock: after a deadline, someone has to call the
// matching Finalize function, and anyone may.
package bountyvault

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Statuses of a bounty.
const (
	StatusOpen      = "Open"
	StatusAssigned  = "Assigned"
	StatusSubmitted = "Submitted"
	StatusDisputed  = "Disputed"
	StatusPaid      = "Paid"
	StatusSettled   = "Settled"
	StatusRefunded  = "Refunded"
	StatusCancelled = "Cancelled"
)

// Fixed terms and limits. Periods and times are in seconds of block time.
const (
	Denom = "ugnot"

	ReviewPeriod  int64 = 48 * 60 * 60
	DisputePeriod int64 = 48 * 60 * 60

	MinWorkWindow int64 = 10 * 60
	MaxWorkWindow int64 = 180 * 24 * 60 * 60

	MaxTitle         = 96
	MaxDescription   = 1000
	MaxMessage       = 400
	MaxReason        = 500
	MaxSubmissionRef = 300
	MaxApplications  = 100

	MaxReward int64 = 1000000000000000 // 1e15 ugnot
)

var categories = []string{"dev", "design", "docs", "community", "other"}

type bounty struct {
	id          uint64
	creator     address
	worker      address // empty until assigned
	arbiter     address
	title       string
	category    string
	description string

	reward int64 // ugnot sent with CreateBounty
	escrow int64 // what the realm still holds for this bounty

	status          string
	createdAt       int64
	workDeadline    int64
	submittedAt     int64
	reviewDeadline  int64
	disputeDeadline int64
	closedAt        int64

	submissionRef    string
	disputeReason    string
	disputedBy       address
	resolutionReason string

	workerPayout  int64
	creatorRefund int64

	applications []*application
	activity     []*event
}

type application struct {
	applicant address
	message   string
	createdAt int64
}

type event struct {
	action string
	actor  address
	at     int64
	height int64
	status string
}

var (
	bounties avl.Tree // padded id -> *bounty
	accounts avl.Tree // role + "|" + address + "|" + padded id -> uint64 id

	lastID   uint64
	escrowed int64 // sum of escrow over all bounties
	paidOut  int64 // total sent to workers
	refunded int64 // total sent back to creators

	counts avl.Tree // status -> int

	self address // this realm: the account that holds the escrow
)

func init(cur realm) {
	self = cur.Address()
}

// CreateBounty opens a bounty and holds its reward. The call must carry
// exactly reward ugnot and be signed by the creator's own account.
// workDeadline is a unix time between 10 minutes and 180 days from now.
func CreateBounty(cur realm, title, category, description string, reward int64, arbiter string, workDeadline int64) uint64 {
	creator := userCaller(cur)

	title = cleanLine(title, "title", MaxTitle)
	category = strings.TrimSpace(category)
	if !isCategory(category) {
		panic("category must be dev, design, docs, community or other")
	}
	description = cleanText(description, "description", MaxDescription)
	if reward <= 0 {
		panic("reward must be positive")
	}
	if reward > MaxReward {
		panic("reward is too large")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send the reward in ugnot, and nothing else, with this call")
	}
	if sent[0].Amount != reward {
		panic("attached ugnot does not match the reward")
	}
	arb := mustAddress(arbiter, "arbiter")
	if arb == creator {
		panic("the arbiter must not be the creator")
	}
	now := time.Now().Unix()
	if workDeadline < now+MinWorkWindow {
		panic("work deadline must be at least 10 minutes from now")
	}
	if workDeadline > now+MaxWorkWindow {
		panic("work deadline must be within 180 days")
	}
	if escrowed > math.MaxInt64-reward {
		panic("escrow total would overflow")
	}

	lastID++
	b := &bounty{
		id:           lastID,
		creator:      creator,
		arbiter:      arb,
		title:        title,
		category:     category,
		description:  description,
		reward:       reward,
		escrow:       reward,
		createdAt:    now,
		workDeadline: workDeadline,
	}
	escrowed += reward
	bounties.Set(key(b.id), b)
	addAccount("creator", creator, b.id)
	addAccount("arbiter", arb, b.id)
	b.move(StatusOpen, "created", creator)

	chain.Emit("BountyCreated",
		"id", idString(b.id),
		"creator", creator.String(),
		"arbiter", arb.String(),
		"reward", strconv.FormatInt(reward, 10),
	)
	return b.id
}

// Apply records a candidate for an open bounty. Applying accepts the
// bounty's published terms. One application per account and bounty.
func Apply(cur realm, bountyID uint64, message string) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	b.assertStatus(StatusOpen)
	assertBefore(b.workDeadline, "the work deadline has passed")
	if who == b.creator {
		panic("the creator cannot apply to their own bounty")
	}
	if who == b.arbiter {
		panic("the arbiter cannot apply to this bounty")
	}
	if b.applicationOf(who) != nil {
		panic("you have already applied")
	}
	if len(b.applications) >= MaxApplications {
		panic("this bounty has reached its application limit")
	}
	message = cleanText(message, "message", MaxMessage)

	b.applications = append(b.applications, &application{applicant: who, message: message, createdAt: time.Now().Unix()})
	addAccount("applicant", who, b.id)

	chain.Emit("Applied", "id", idString(b.id), "applicant", who.String())
}

// AssignWorker picks one applicant. The reward and terms stay as published.
func AssignWorker(cur realm, bountyID uint64, worker string) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.creator {
		panic("only the creator can assign a worker")
	}
	b.assertStatus(StatusOpen)
	assertBefore(b.workDeadline, "the work deadline has passed")
	w := mustAddress(worker, "worker")
	if w == b.creator || w == b.arbiter {
		panic("the worker must differ from the creator and the arbiter")
	}
	if b.applicationOf(w) == nil {
		panic("that address has not applied")
	}

	b.worker = w
	addAccount("worker", w, b.id)
	b.move(StatusAssigned, "assigned", who)

	chain.Emit("Assigned", "id", idString(b.id), "worker", w.String())
}

// SubmitWork records the deliverable: an https or ipfs link, a hash or
// another public identifier. It starts the 48 hour review period.
func SubmitWork(cur realm, bountyID uint64, submissionRef string) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.worker {
		panic("only the assigned worker can submit")
	}
	b.assertStatus(StatusAssigned)
	assertBefore(b.workDeadline, "the work deadline has passed")
	ref := cleanRef(submissionRef)

	now := time.Now().Unix()
	b.submissionRef = ref
	b.submittedAt = now
	b.reviewDeadline = now + ReviewPeriod
	b.move(StatusSubmitted, "submitted", who)

	chain.Emit("Submitted", "id", idString(b.id), "worker", who.String())
}

// ApproveWork pays the whole reward to the worker.
func ApproveWork(cur realm, bountyID uint64) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.creator {
		panic("only the creator can approve the work")
	}
	b.assertStatus(StatusSubmitted)
	assertBefore(b.reviewDeadline, "the review period has ended: use FinalizeReview")

	b.settle(cur, b.reward, StatusPaid, "approved", who)
}

// CancelOpenBounty refunds the creator before a worker is assigned.
func CancelOpenBounty(cur realm, bountyID uint64) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.creator {
		panic("only the creator can cancel")
	}
	b.assertStatus(StatusOpen)

	b.settle(cur, 0, StatusCancelled, "cancelled", who)
}

// OpenDispute sends a submitted bounty to its arbiter.
func OpenDispute(cur realm, bountyID uint64, reason string) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.creator && who != b.worker {
		panic("only the creator or the worker can open a dispute")
	}
	b.assertStatus(StatusSubmitted)
	assertBefore(b.reviewDeadline, "the review period has ended")
	reason = cleanText(reason, "reason", MaxReason)

	b.disputeReason = reason
	b.disputedBy = who
	b.disputeDeadline = time.Now().Unix() + DisputePeriod
	b.move(StatusDisputed, "disputed", who)

	chain.Emit("Disputed", "id", idString(b.id), "by", who.String())
}

// ResolveDispute splits the reward: workerAmount ugnot to the worker, the
// rest back to the creator. Only the arbiter, before the dispute deadline.
func ResolveDispute(cur realm, bountyID uint64, workerAmount int64, reason string) {
	who := userCaller(cur)
	refuseCoins(cur)
	b := mustBounty(bountyID)
	if who != b.arbiter {
		panic("only the arbiter can resolve this dispute")
	}
	b.assertStatus(StatusDisputed)
	assertBefore(b.disputeDeadline, "the dispute period has ended: use FinalizeDispute")
	if workerAmount < 0 || workerAmount > b.reward {
		panic("worker amount must be between zero and the reward")
	}
	reason = cleanText(reason, "reason", MaxReason)

	b.resolutionReason = reason
	b.settle(cur, workerAmount, StatusSettled, "resolved", who)
}

// FinalizeExpired refunds the creator when no work arrived in time. Anyone
// may call it; the coins can only go to the creator.
func FinalizeExpired(cur realm, bountyID uint64) {
	who := anyCaller(cur)
	b := mustBounty(bountyID)
	if b.status != StatusOpen && b.status != StatusAssigned {
		panic("this bounty is " + b.status + " and cannot expire")
	}
	assertAfter(b.workDeadline, "the work deadline has not passed")

	b.settle(cur, 0, StatusRefunded, "expired", who)
}

// FinalizeReview pays the worker in full when the review period ended with
// no acceptance and no dispute. Anyone may call it.
func FinalizeReview(cur realm, bountyID uint64) {
	who := anyCaller(cur)
	b := mustBounty(bountyID)
	b.assertStatus(StatusSubmitted)
	assertAfter(b.reviewDeadline, "the review period has not ended")

	b.settle(cur, b.reward, StatusPaid, "review-expired", who)
}

// FinalizeDispute applies the published fallback when the arbiter did not
// decide in time: half to the worker, rounded down, the rest to the creator.
func FinalizeDispute(cur realm, bountyID uint64) {
	who := anyCaller(cur)
	b := mustBounty(bountyID)
	b.assertStatus(StatusDisputed)
	assertAfter(b.disputeDeadline, "the dispute period has not ended")

	b.settle(cur, b.reward/2, StatusSettled, "fallback", who)
}

// Height returns the current block height.
func Height() int64 {
	return runtime.ChainHeight()
}
