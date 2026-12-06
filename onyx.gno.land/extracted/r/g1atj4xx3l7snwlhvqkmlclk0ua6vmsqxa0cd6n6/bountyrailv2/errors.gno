// Realm error values. Crossing functions panic with these; tests assert on
// the internal helpers that return them.
package bountyrailv2

import "errors"

var (
	errBountyNotFound    = errors.New("bounty not found")
	errSubmissionNotFound = errors.New("submission not found")
	errNotOwner          = errors.New("caller is not the bounty owner")
	errNotReviewer       = errors.New("caller is not the authorized reviewer")
	errEmptyTitle        = errors.New("title must not be empty")
	errInputTooLong      = errors.New("input exceeds maximum length")
	errBadBudget         = errors.New("budget must be positive")
	errBadDeadline       = errors.New("deadline must be a future block height")
	errNoReviewer        = errors.New("a reviewer address is required")
	errSelfReview        = errors.New("bounty owner cannot be the reviewer")
	errBadStatus         = errors.New("bounty is not in a state that allows this action")
	errWorkBegun         = errors.New("work has begun; bounty can no longer be updated")
	errPendingSubmission = errors.New("a submission is still pending")
	errNotOpen           = errors.New("bounty is not open for submissions")
	errNoEvidence        = errors.New("an evidence hash or reference is required")
	errDuplicateSubmission = errors.New("developer already has a live submission for this bounty")
	errDisputed          = errors.New("bounty is disputed; settlement is locked")
	// Phase 8 hardening errors.
	errDeadlinePassed = errors.New("deadline has passed; submissions are closed")
	// Phase 3 funding / escrow errors.
	errNotEOA       = errors.New("funding must be sent directly by an EOA (maketx call)")
	errBadFunding   = errors.New("funding must send exactly the bounty budget in ugnot")
	errNotApproved  = errors.New("submission is not approved")
	errAlreadyPaid  = errors.New("reward has already been released for this submission")
	errEscrowHeld   = errors.New("bounty holds escrow; refund it before closing")
	errSettlementNotFound = errors.New("settlement not found")
	// Phase 6 dispute errors.
	errDisputeNotFound = errors.New("dispute not found")
	errNotDisputer     = errors.New("only the submission's developer may open a dispute")
	errNotResolver     = errors.New("only the bounty owner may resolve a dispute")
	errAlreadyDisputed = errors.New("a dispute is already open for this bounty")
	errAlreadyApproved = errors.New("another submission is already approved for this bounty")
	errEmptyReason      = errors.New("a reason is required")
)
