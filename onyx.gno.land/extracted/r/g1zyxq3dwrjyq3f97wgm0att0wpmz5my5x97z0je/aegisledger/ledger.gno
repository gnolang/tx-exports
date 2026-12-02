package aegisledger

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
)

func callerOf(cur realm) address {
	caller := cur.Previous().Address()
	if caller == "" {
		panic("invalid empty caller address")
	}
	return caller
}

// assertNoDirectCoins rejects any direct user MsgCall carrying attached coins so user GNOT
// can never be stranded inside this non-payable realm (L6). Cross-realm calls from external
// payable realms are unaffected because cur.Previous().IsUserCall() is false for code callers.
func assertNoDirectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("aegisledger does not accept attached coins")
	}
}

func validateCleanText(s string, maxLen int, allowEmpty bool, label string) string {
	s = strings.TrimSpace(s)
	if !evidence.IsValidUTF8(s) {
		panic(label + ": invalid UTF-8")
	}
	if !allowEmpty && s == "" {
		panic(label + " cannot be empty")
	}
	if len(s) > maxLen {
		panic(label + " exceeds " + strconv.Itoa(maxLen) + " bytes")
	}
	return s
}

func requireAdmin(cur realm) address {
	caller := callerOf(cur)
	if caller != adminAddr {
		panic("admin authorization required")
	}
	return caller
}

func requireAccreditedReviewer(addr address) *VerifierProfile {
	vp, ok := verifiers.Get(addr.String()).(*VerifierProfile)
	if !ok || !vp.IsReviewer {
		panic("accredited reviewer role required for binding consensus actions")
	}
	return vp
}

// --- Transparent Committee Governance (H1 + Two-Step Admin Handover) ---

// AddReviewer accredits an address to participate in binding peer attestations and disputes,
// or updates its handle/bio if already accredited. Uses strict bech32 address validation and
// emits distinct ReviewerAdded vs ReviewerUpdated events for clean external indexing.
func AddReviewer(cur realm, reviewerAddr address, handle, bio string) string {
	assertNoDirectCoins(cur)
	admin := requireAdmin(cur)
	if !reviewerAddr.IsValid() {
		panic("invalid reviewer bech32 address")
	}
	handle = validateCleanText(handle, MaxHandleLen, false, "handle")
	bio = validateCleanText(bio, MaxBioLen, true, "bio")

	height := runtime.ChainHeight()
	wasReviewer := false
	if existing, ok := verifiers.Get(reviewerAddr.String()).(*VerifierProfile); ok {
		wasReviewer = existing.IsReviewer
	}

	vp := ensureVerifierInternal(reviewerAddr, handle, bio, height, false, true)
	vp.Handle = handle
	vp.Bio = bio

	if wasReviewer {
		chain.Emit("ReviewerUpdated",
			"admin", admin.String(),
			"reviewer", reviewerAddr.String(),
			"handle", handle,
		)
		return "Updated accredited reviewer " + handle + " (" + reviewerAddr.String() + ")"
	}
	chain.Emit("ReviewerAdded",
		"admin", admin.String(),
		"reviewer", reviewerAddr.String(),
		"handle", handle,
	)
	return "Accredited reviewer " + handle + " (" + reviewerAddr.String() + ")"
}

// RemoveReviewer revokes binding review authority from an address (history & profile remain intact).
func RemoveReviewer(cur realm, reviewerAddr address) string {
	assertNoDirectCoins(cur)
	admin := requireAdmin(cur)
	vp, ok := verifiers.Get(reviewerAddr.String()).(*VerifierProfile)
	if !ok || !vp.IsReviewer {
		panic("address is not an active reviewer: " + reviewerAddr.String())
	}
	vp.IsReviewer = false
	reviewerCount--
	chain.Emit("ReviewerRemoved",
		"admin", admin.String(),
		"reviewer", reviewerAddr.String(),
	)
	return "Revoked reviewer role from " + reviewerAddr.String()
}

// ProposeAdmin initiates a safe two-step admin handover (pull-over-push). The current admin
// retains full authority until newAdmin explicitly calls AcceptAdmin.
func ProposeAdmin(cur realm, newAdmin address) string {
	assertNoDirectCoins(cur)
	prev := requireAdmin(cur)
	if !newAdmin.IsValid() {
		panic("invalid new admin bech32 address")
	}
	if newAdmin == adminAddr {
		panic("proposed admin is already current admin")
	}
	pendingAdminAddr = newAdmin
	chain.Emit("AdminProposed",
		"current_admin", prev.String(),
		"pending_admin", newAdmin.String(),
	)
	return "Proposed new admin " + newAdmin.String() + " (awaiting AcceptAdmin)"
}

// AcceptAdmin completes a pending two-step admin handover. Only callable by pendingAdminAddr.
func AcceptAdmin(cur realm) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)
	if pendingAdminAddr == "" || caller != pendingAdminAddr {
		panic("only the proposed pending admin can accept handover")
	}
	prev := adminAddr
	adminAddr = pendingAdminAddr
	pendingAdminAddr = ""
	chain.Emit("AdminTransferred",
		"previous_admin", prev.String(),
		"new_admin", adminAddr.String(),
	)
	return "Admin transferred from " + prev.String() + " to " + adminAddr.String()
}

// CancelAdminProposal aborts an unaccepted admin handover proposal.
func CancelAdminProposal(cur realm) string {
	assertNoDirectCoins(cur)
	admin := requireAdmin(cur)
	if pendingAdminAddr == "" {
		panic("no pending admin proposal to cancel")
	}
	cancelled := pendingAdminAddr
	pendingAdminAddr = ""
	chain.Emit("AdminProposalCancelled",
		"admin", admin.String(),
		"cancelled_pending_admin", cancelled.String(),
	)
	return "Cancelled pending admin proposal for " + cancelled.String()
}

// --- Permissionless Participant & Protocol Onboarding ---

// RegisterVerifier registers or updates the caller's public submitter/agent profile (non-payable).
func RegisterVerifier(cur realm, handle string, bio string) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)
	handle = validateCleanText(handle, MaxHandleLen, false, "handle")
	bio = validateCleanText(bio, MaxBioLen, true, "bio")

	height := runtime.ChainHeight()
	if existing, ok := verifiers.Get(caller.String()).(*VerifierProfile); ok {
		existing.Handle = handle
		existing.Bio = bio
		chain.Emit("VerifierUpdated",
			"addr", caller.String(),
			"handle", handle,
		)
		return "Updated profile " + handle + " (" + caller.String() + ")"
	}

	ensureVerifierInternal(caller, handle, bio, height, false, false)
	chain.Emit("VerifierRegistered",
		"addr", caller.String(),
		"handle", handle,
		"reputation", strconv.FormatInt(InitialReputation, 10),
	)
	return "Registered profile " + handle + " (" + caller.String() + ") with reputation 100"
}

// RegisterProtocol permissionlessly onboards a Community-Declared DeFi protocol with 8 integer factors (non-payable).
func RegisterProtocol(
	cur realm,
	slug, name, category string,
	baseFDVUSD int64,
	tvlBps, revBps, growthBps, usersBps, retBps, secBps, tokBps, ecoBps int64,
	initTGEBps int64,
) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)
	slug = strings.TrimSpace(slug)
	name = validateCleanText(name, MaxNameLen, false, "name")
	category = validateCleanText(category, MaxCategoryLen, false, "category")

	if !evidence.IsValidSlug(slug) {
		panic(evidence.ErrInvalidSlug.Error())
	}
	if protocols.Has(slug) {
		panic("protocol slug already exists: " + slug)
	}

	factors := evidence.ValuationFactors{
		TVLBps:           tvlBps,
		RevenueBps:       revBps,
		GrowthBps:        growthBps,
		UsersBps:         usersBps,
		RetentionBps:     retBps,
		AuditSecurityBps: secBps,
		TokenomicsBps:    tokBps,
		EcosystemBps:     ecoBps,
	}
	height := runtime.ChainHeight()
	ensureVerifierInternal(caller, "", "", height, false, false)

	pr := registerProtocolInternal(caller, slug, name, category, baseFDVUSD, factors, initTGEBps, height, false)
	chain.Emit("ProtocolRegistered",
		"slug", pr.Slug,
		"creator", caller.String(),
		"composite_bps", strconv.FormatInt(pr.Current.CompositeBps, 10),
		"implied_fdv_usd", strconv.FormatInt(pr.Current.ImpliedFDVUSD, 10),
	)
	return "Registered community-declared protocol " + pr.Name + " (" + pr.Slug + "): composite " +
		evidence.FormatBpsPct(pr.Current.CompositeBps) + ", implied FDV " +
		evidence.FormatUSD(pr.Current.ImpliedFDVUSD)
}

// --- Permissionless Evidence Sealing (1..8 Sources, M7 Unified Contract) ---

// SubmitEvidenceWithSources anchors a canonical evidence envelope supporting 1..8 sources
// encoded as newline-delimited "Title\tURL" lines (non-payable).
func SubmitEvidenceWithSources(
	cur realm,
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sourcesSpec string,
	issuedAt, expectedSeal string,
) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)

	sources, err := evidence.ParseSourcesSpec(sourcesSpec)
	if err != nil {
		panic(err.Error())
	}
	return submitEvidenceCore(caller, caseSlug, protocolSlug, claim, verdict, confidenceBps, sources, issuedAt, expectedSeal)
}

// SubmitEvidence is a convenience entrypoint for 1–2 sources (gnoweb Actions friendly, non-payable).
// Both SubmitEvidence and SubmitEvidenceWithSources share identical canonical normalization & sealing (M7).
func SubmitEvidence(
	cur realm,
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sourceTitle1, sourceURL1, sourceTitle2, sourceURL2 string,
	issuedAt, expectedSeal string,
) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)

	sources := []evidence.Source{
		{Title: sourceTitle1, URL: sourceURL1},
	}
	if strings.TrimSpace(sourceTitle2) != "" || strings.TrimSpace(sourceURL2) != "" {
		sources = append(sources, evidence.Source{
			Title: sourceTitle2,
			URL:   sourceURL2,
		})
	}
	return submitEvidenceCore(caller, caseSlug, protocolSlug, claim, verdict, confidenceBps, sources, issuedAt, expectedSeal)
}

func submitEvidenceCore(
	caller address,
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sources []evidence.Source,
	issuedAt, expectedSeal string,
) string {
	env := evidence.NormalizeEnvelope(evidence.Envelope{
		Version:       evidence.EnvelopeVersion,
		CaseSlug:      caseSlug,
		ProtocolSlug:  protocolSlug,
		Claim:         claim,
		Verdict:       verdict,
		ConfidenceBps: confidenceBps,
		Sources:       sources,
		IssuedAt:      issuedAt,
	})

	expectedSeal = strings.TrimSpace(expectedSeal)
	if expectedSeal != "" {
		ok, actual, err := evidence.VerifySeal(env, expectedSeal)
		if err != nil {
			panic(err.Error())
		}
		if !ok {
			panic("seal mismatch: expected " + expectedSeal + " but canonical SHA-256 is " + actual)
		}
	}

	height := runtime.ChainHeight()
	rec := storeEvidenceInternal(caller, env, height, false)
	chain.Emit("EvidenceSubmitted",
		"id", rec.ID,
		"protocol", rec.Envelope.ProtocolSlug,
		"verdict", rec.Envelope.Verdict,
		"seal", rec.Seal,
		"commitment", merkleFrontier.VersionedCommitment(),
	)
	return "Anchored " + rec.ID + " (" + rec.Status + ") seal=" + rec.Seal
}

// --- Accredited Independent Review & Dispute Resolution (H1, H2, M1, M2, L4) ---

// AttestEvidence lets an accredited reviewer (caller != submitter, 1 vote per address) support or
// reject a PENDING evidence record (non-payable). Requires ReviewerQuorum (2) independent reviewers.
func AttestEvidence(cur realm, evidenceID string, support bool, rationale string) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)
	reviewer := requireAccreditedReviewer(caller)

	evidenceID = strings.TrimSpace(evidenceID)
	rationale = validateCleanText(rationale, MaxRationaleLen, true, "rationale")

	rec, ok := evidenceByID.Get(evidenceID).(*EvidenceRecord)
	if !ok {
		panic("evidence not found: " + evidenceID)
	}
	if rec.IsGenesis {
		panic("genesis demo fixture is immutable")
	}
	if rec.Status != StatusPending {
		panic("evidence is not pending: current status is " + rec.Status)
	}
	if caller == rec.Submitter {
		panic("self-attestation forbidden: independent accredited reviewer required")
	}
	if rec.Votes.Has(caller.String()) {
		panic("caller already voted on " + evidenceID)
	}

	height := runtime.ChainHeight()
	pr, pok := protocols.Get(rec.Envelope.ProtocolSlug).(*ProtocolRecord)
	if !pok {
		panic("linked protocol missing: " + rec.Envelope.ProtocolSlug)
	}

	// Checks-Effects-Interactions (H2): verify active signal capacity BEFORE mutating vote state
	// so an aborted quorum transition leaves zero partial state on-chain or in tests.
	if support && rec.SupportCount+1 >= ReviewerQuorum && pr.ActiveSignals.Size() >= MaxActiveSignalsPerProtocol {
		archiveFinalizedSignalsInternal(pr, height, 10)
		if pr.ActiveSignals.Size() >= MaxActiveSignalsPerProtocol {
			panic("protocol active unfinalized signal window full: wait for dispute windows to close")
		}
	}

	reviewer.AttestationCount++
	rec.Votes.Set(caller.String(), &VoteRecord{
		Voter:     caller,
		Support:   support,
		Rationale: rationale,
		Height:    height,
	})

	if support {
		rec.SupportCount++
	} else {
		rec.RejectCount++
	}

	chain.Emit("EvidenceAttested",
		"id", rec.ID,
		"reviewer", caller.String(),
		"support", strconv.FormatBool(support),
		"support_count", strconv.Itoa(rec.SupportCount),
		"reject_count", strconv.Itoa(rec.RejectCount),
	)

	// Quorum reached -> VERIFIED: freeze submitter signal weight (M1), clear pending slot (H2), replay valuation.
	if rec.SupportCount >= ReviewerQuorum {

		// M1: Capture and freeze submitter signal weight BEFORE mutating reputation!
		frozenWeight := evidence.BpsScale
		if sub, sok := verifiers.Get(rec.Submitter.String()).(*VerifierProfile); sok {
			frozenWeight = sub.SignalWeightBps()
		}
		frozenShift, err := evidence.EvidenceShiftBps(rec.Envelope.Verdict, rec.Envelope.ConfidenceBps, frozenWeight)
		if err != nil {
			panic(err.Error())
		}

		rec.Status = StatusVerified
		rec.ResolvedHeight = height
		rec.ResolvedSeq = resolvedSeq.Next()
		rec.FrozenWeightBps = frozenWeight
		rec.FrozenShiftBps = frozenShift
		liveVerifiedCount++

		pr.PendingQueue.Remove(rec.Seq.Binary())
		deltaAuthorPending(rec.Submitter, -1)
		pr.ActiveSignals.Set(rec.ResolvedSeq.Binary(), rec.ID)

		adjustReputation(rec.Submitter, 15)
		if sub, sok := verifiers.Get(rec.Submitter.String()).(*VerifierProfile); sok {
			sub.VerifiedCount++
		}
		rec.Votes.Iterate("", "", func(key string, value any) bool {
			vr := value.(*VoteRecord)
			if vr.Support {
				adjustReputation(vr.Voter, 5)
			}
			return false
		})

		ve := recomputeProtocolValuation(pr, rec, "VERIFIED", height, false)
		chain.Emit("ValuationUpdated",
			"protocol", pr.Slug,
			"evidence_id", rec.ID,
			"frozen_weight_bps", strconv.FormatInt(rec.FrozenWeightBps, 10),
			"frozen_shift_bps", strconv.FormatInt(rec.FrozenShiftBps, 10),
			"before_tge_bps", strconv.FormatInt(ve.BeforeTGEBps, 10),
			"after_tge_bps", strconv.FormatInt(ve.AfterTGEBps, 10),
			"before_fdv_usd", strconv.FormatInt(ve.BeforeFDVUSD, 10),
			"after_fdv_usd", strconv.FormatInt(ve.AfterFDVUSD, 10),
		)
		return "Evidence " + rec.ID + " VERIFIED -> " + pr.Name + " TGE " +
			evidence.FormatBpsPct(ve.BeforeTGEBps) + " -> " + evidence.FormatBpsPct(ve.AfterTGEBps) +
			" | FDV " + evidence.FormatUSD(ve.BeforeFDVUSD) + " -> " + evidence.FormatUSD(ve.AfterFDVUSD)
	}

	// Rejection threshold reached -> REJECTED + free pending slot.
	if rec.RejectCount >= RejectThreshold {
		rec.Status = StatusRejected
		rec.ResolvedHeight = height
		liveRejectedCount++

		pr.PendingQueue.Remove(rec.Seq.Binary())
		deltaAuthorPending(rec.Submitter, -1)

		adjustReputation(rec.Submitter, -20)
		if sub, sok := verifiers.Get(rec.Submitter.String()).(*VerifierProfile); sok {
			sub.RejectedCount++
		}
		rec.Votes.Iterate("", "", func(key string, value any) bool {
			vr := value.(*VoteRecord)
			if !vr.Support {
				adjustReputation(vr.Voter, 5)
			}
			return false
		})
		chain.Emit("EvidenceRejected",
			"id", rec.ID,
			"submitter", rec.Submitter.String(),
		)
		return "Evidence " + rec.ID + " REJECTED by accredited reviewers (" + strconv.Itoa(rec.RejectCount) + " challenges)"
	}

	return "Recorded review on " + rec.ID + " (support=" + strconv.Itoa(rec.SupportCount) +
		"/" + strconv.Itoa(ReviewerQuorum) + ", reject=" + strconv.Itoa(rec.RejectCount) +
		"/" + strconv.Itoa(RejectThreshold) + ")"
}

// ChallengeVerified lets accredited reviewers dispute a live VERIFIED record within
// DisputeWindowBlocks (non-payable). Strictly isolates original supporters from disputing (M2),
// decrements submitter active VerifiedCount (L4), and cleanly replays remaining frozen signals.
func ChallengeVerified(cur realm, evidenceID string, reason string) string {
	assertNoDirectCoins(cur)
	caller := callerOf(cur)
	requireAccreditedReviewer(caller)

	evidenceID = strings.TrimSpace(evidenceID)
	reason = validateCleanText(reason, MaxRationaleLen, false, "dispute reason")

	rec, ok := evidenceByID.Get(evidenceID).(*EvidenceRecord)
	if !ok {
		panic("evidence not found: " + evidenceID)
	}
	if rec.IsGenesis {
		panic("genesis demo fixture is immutable")
	}
	if rec.Status != StatusVerified {
		panic("only VERIFIED evidence can be disputed: status=" + rec.Status)
	}
	if rec.Archived {
		panic("archived finalized evidence cannot be disputed")
	}
	height := runtime.ChainHeight()
	if height > rec.ResolvedHeight+DisputeWindowBlocks {
		panic("dispute window expired for " + evidenceID)
	}
	if caller == rec.Submitter {
		panic("submitter cannot dispute own evidence")
	}
	// M2: Isolate original supporters from post-verification dispute quorum.
	if prevVote, voted := rec.Votes.Get(caller.String()).(*VoteRecord); voted && prevVote.Support {
		panic("original supporter cannot dispute the same evidence")
	}
	if rec.Disputers.Has(caller.String()) {
		panic("caller already disputed " + evidenceID)
	}

	rec.Disputers.Set(caller.String(), &VoteRecord{
		Voter:     caller,
		Support:   false,
		Rationale: reason,
		Height:    height,
	})
	rec.DisputeCount++

	chain.Emit("EvidenceDisputeFiled",
		"id", rec.ID,
		"challenger", caller.String(),
		"dispute_count", strconv.Itoa(rec.DisputeCount),
	)

	if rec.DisputeCount >= DisputeThreshold {
		rec.Status = StatusDisputed
		liveVerifiedCount--
		liveDisputedCount++

		pr, pok := protocols.Get(rec.Envelope.ProtocolSlug).(*ProtocolRecord)
		if !pok {
			panic("linked protocol missing: " + rec.Envelope.ProtocolSlug)
		}
		pr.ActiveSignals.Remove(rec.ResolvedSeq.Binary())

		adjustReputation(rec.Submitter, -30)
		// L4: Keep personal active VerifiedCount synchronized with global liveVerifiedCount.
		if sub, sok := verifiers.Get(rec.Submitter.String()).(*VerifierProfile); sok {
			if sub.VerifiedCount > 0 {
				sub.VerifiedCount--
			}
			sub.DisputedCount++
		}
		rec.Disputers.Iterate("", "", func(key string, value any) bool {
			vr := value.(*VoteRecord)
			adjustReputation(vr.Voter, 10)
			return false
		})

		ve := recomputeProtocolValuation(pr, rec, "DISPUTED_ROLLBACK", height, false)
		chain.Emit("ValuationRolledBack",
			"protocol", pr.Slug,
			"evidence_id", rec.ID,
			"before_fdv_usd", strconv.FormatInt(ve.BeforeFDVUSD, 10),
			"after_fdv_usd", strconv.FormatInt(ve.AfterFDVUSD, 10),
		)
		return "Evidence " + rec.ID + " DISPUTED -> rolled back " + pr.Name + " FDV " +
			evidence.FormatUSD(ve.BeforeFDVUSD) + " -> " + evidence.FormatUSD(ve.AfterFDVUSD)
	}

	return "Dispute logged for " + rec.ID + " (" + strconv.Itoa(rec.DisputeCount) +
		"/" + strconv.Itoa(DisputeThreshold) + " accredited challengers)"
}

// ExpireStalePending lets any caller expire a PENDING item past PendingExpiryBlocks (2000 blocks)
// to release both protocol and author pending queue slots (H2, non-payable).
func ExpireStalePending(cur realm, evidenceID string) string {
	assertNoDirectCoins(cur)
	callerOf(cur)

	evidenceID = strings.TrimSpace(evidenceID)
	rec, ok := evidenceByID.Get(evidenceID).(*EvidenceRecord)
	if !ok {
		panic("evidence not found: " + evidenceID)
	}
	if rec.IsGenesis {
		panic("genesis demo fixture is immutable")
	}
	if rec.Status != StatusPending {
		panic("only PENDING evidence can expire: status=" + rec.Status)
	}
	height := runtime.ChainHeight()
	if height <= rec.CreatedHeight+PendingExpiryBlocks {
		panic("pending evidence has not reached expiry height")
	}

	rec.Status = StatusExpired
	rec.ResolvedHeight = height
	liveExpiredCount++

	if pr, pok := protocols.Get(rec.Envelope.ProtocolSlug).(*ProtocolRecord); pok {
		pr.PendingQueue.Remove(rec.Seq.Binary())
	}
	deltaAuthorPending(rec.Submitter, -1)

	chain.Emit("EvidenceExpired",
		"id", rec.ID,
		"protocol", rec.Envelope.ProtocolSlug,
	)
	return "Expired stale pending evidence " + rec.ID
}

// ArchiveFinalizedSignals lets any caller fold finalized VERIFIED signals (past DisputeWindowBlocks)
// into a protocol's FinalizedTGEBps baseline to keep ActiveSignals compact (H2, non-payable).
func ArchiveFinalizedSignals(cur realm, protocolSlug string, maxSteps int) string {
	assertNoDirectCoins(cur)
	callerOf(cur)
	if maxSteps <= 0 || maxSteps > MaxActiveSignalsPerProtocol {
		maxSteps = 25
	}
	pr, ok := protocols.Get(strings.TrimSpace(protocolSlug)).(*ProtocolRecord)
	if !ok {
		panic("protocol not found: " + protocolSlug)
	}
	archived := archiveFinalizedSignalsInternal(pr, runtime.ChainHeight(), maxSteps)
	return "Archived " + strconv.Itoa(archived) + " finalized signals for " + pr.Slug +
		" (active=" + strconv.Itoa(pr.ActiveSignals.Size()) + ", archived_total=" + strconv.Itoa(pr.ArchivedSignalCount) + ")"
}
