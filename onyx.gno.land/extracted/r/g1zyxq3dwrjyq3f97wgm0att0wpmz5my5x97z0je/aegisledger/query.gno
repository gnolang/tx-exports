package aegisledger

import (
	"strconv"
	"strings"

	"gno.land/p/g1zyxq3dwrjyq3f97wgm0att0wpmz5my5x97z0je/evidence"
)

// --- Read-only metrics & composable queries (callable via vm/qeval at zero gas) ---

func ProtocolCount() int { return protocols.Size() }

func LiveProtocolCount() int { return liveProtocolCount }

func EvidenceCount() int { return evidencesBySeq.Size() }

func LiveEvidenceCount() int { return liveEvidenceCount }

func VerifierCount() int { return verifiers.Size() }

func ReviewerCount() int { return reviewerCount }

func AdminAddress() string { return adminAddr.String() }

func PendingAdminAddress() string { return pendingAdminAddr.String() }

func IsCommitteeReady() bool { return reviewerCount >= MinOperationalReviewers }

func CommitteeStatus() string {
	if reviewerCount >= MinOperationalReviewers {
		return "ACTIVE:" + strconv.Itoa(reviewerCount)
	}
	return "BOOTSTRAPPING:" + strconv.Itoa(reviewerCount) + "/" + strconv.Itoa(MinOperationalReviewers)
}

func IsAccreditedReviewer(addr string) bool {
	vp, ok := verifiers.Get(strings.TrimSpace(addr)).(*VerifierProfile)
	return ok && vp.IsReviewer
}

func ValuationEventCount() int { return valuationHistory.Size() }

func LiveValuationEventCount() int { return liveValuationEventCount }

func GenesisValuationEventCount() int { return genesisValuationEventCount }

// GetMerkleRoot returns the raw 64-hex RFC 6962 §2.1 Merkle root over all anchored evidence seals.
func GetMerkleRoot() string { return merkleFrontier.Root() }

// GetMerkleCommitment returns "rfc6962-v1:<leaf_count>:<root_hex>" (H3 + M5).
func GetMerkleCommitment() string { return merkleFrontier.VersionedCommitment() }

// GetMerkleLeafCount returns the exact number of leaves committed in the RFC 6962 tree.
func GetMerkleLeafCount() uint64 { return merkleFrontier.Count() }

// VerifyEvidenceSeal recomputes the canonical SHA-256 seal of a stored record live on-chain.
func VerifyEvidenceSeal(evidenceID string) string {
	rec, ok := evidenceByID.Get(strings.TrimSpace(evidenceID)).(*EvidenceRecord)
	if !ok {
		return "NOT_FOUND"
	}
	matched, actual, err := evidence.VerifySeal(rec.Envelope, rec.Seal)
	if err != nil {
		return "ERROR:" + err.Error()
	}
	if !matched {
		return "MISMATCH:" + actual
	}
	return "OK:" + actual
}

// LookupSealStatus checks whether a 64-hex seal is anchored in this ledger and reports its consensus state (N1).
func LookupSealStatus(sealHex string) string {
	sealHex = strings.TrimSpace(sealHex)
	if !evidence.IsValidHex64(sealHex) {
		return "ERROR:invalid seal format"
	}
	eid, ok := sealToEvidenceID.Get(sealHex).(string)
	if !ok {
		return "UNANCHORED"
	}
	rec, ok := evidenceByID.Get(eid).(*EvidenceRecord)
	if !ok {
		return "UNANCHORED"
	}
	return "ANCHORED:" + rec.ID + ":" + rec.Status + ":" +
		strconv.Itoa(rec.SupportCount) + "/" + strconv.Itoa(rec.RejectCount)
}

// VerifyExternalPackage checks whether a candidate 1–2 source evidence payload matches claimedSeal.
// Returns "SEAL_MATCH:<hex>" (not "VERIFIED:", per N1) to distinguish digest matching from peer consensus.
func VerifyExternalPackage(
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sourceTitle1, sourceURL1, sourceTitle2, sourceURL2 string,
	issuedAt, claimedSeal string,
) string {
	sources := []evidence.Source{
		{Title: sourceTitle1, URL: sourceURL1},
	}
	if strings.TrimSpace(sourceTitle2) != "" || strings.TrimSpace(sourceURL2) != "" {
		sources = append(sources, evidence.Source{
			Title: sourceTitle2,
			URL:   sourceURL2,
		})
	}
	return verifyExternalCore(caseSlug, protocolSlug, claim, verdict, confidenceBps, sources, issuedAt, claimedSeal)
}

// VerifyExternalPackageWithSources supports 1..8 newline-delimited "Title\tURL" sources (M7).
func VerifyExternalPackageWithSources(
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sourcesSpec string,
	issuedAt, claimedSeal string,
) string {
	sources, err := evidence.ParseSourcesSpec(sourcesSpec)
	if err != nil {
		return "ERROR:" + err.Error()
	}
	return verifyExternalCore(caseSlug, protocolSlug, claim, verdict, confidenceBps, sources, issuedAt, claimedSeal)
}

func verifyExternalCore(
	caseSlug, protocolSlug, claim, verdict string,
	confidenceBps int64,
	sources []evidence.Source,
	issuedAt, claimedSeal string,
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
	matched, actual, err := evidence.VerifySeal(env, strings.TrimSpace(claimedSeal))
	if err != nil {
		return "ERROR:" + err.Error()
	}
	if !matched {
		return "REJECTED:SEAL_MISMATCH:actual=" + actual
	}
	return "SEAL_MATCH:" + actual
}

// --- Paginated O(pageSize) JSON APIs (M3, M4) ---

func clampPagination(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = DefaultPageSize
	}
	if limit > MaxPageSize {
		limit = MaxPageSize
	}
	return offset, limit
}

// GetProtocolJSON returns a strict RFC-8259 JSON object for a single protocol.
func GetProtocolJSON(slug string) string {
	pr, ok := protocols.Get(strings.TrimSpace(slug)).(*ProtocolRecord)
	if !ok {
		return `{"error":"protocol not found"}`
	}
	return marshalProtocolJSON(pr)
}

// GetEvidenceJSON returns a strict RFC-8259 JSON object for a single evidence record.
func GetEvidenceJSON(evidenceID string) string {
	rec, ok := evidenceByID.Get(strings.TrimSpace(evidenceID)).(*EvidenceRecord)
	if !ok {
		return `{"error":"evidence not found"}`
	}
	return marshalEvidenceJSON(rec)
}

// GetProtocolsPageJSON returns a bounded FDV-descending page of protocols in O(limit) time (M4).
func GetProtocolsPageJSON(offset, limit int) string {
	offset, limit = clampPagination(offset, limit)
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(protocolsByFDV.Size()))
	b.WriteString(`,"offset":`)
	b.WriteString(strconv.Itoa(offset))
	b.WriteString(`,"limit":`)
	b.WriteString(strconv.Itoa(limit))
	b.WriteString(`,"items":[`)
	first := true
	protocolsByFDV.IterateByOffset(offset, limit, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalProtocolJSON(value.(*ProtocolRecord)))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// GetEvidencesPageJSON returns a bounded newest-first page of evidences in O(limit) time (M4).
func GetEvidencesPageJSON(offset, limit int) string {
	offset, limit = clampPagination(offset, limit)
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(evidencesBySeq.Size()))
	b.WriteString(`,"offset":`)
	b.WriteString(strconv.Itoa(offset))
	b.WriteString(`,"limit":`)
	b.WriteString(strconv.Itoa(limit))
	b.WriteString(`,"items":[`)
	first := true
	evidencesBySeq.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalEvidenceJSON(value.(*EvidenceRecord)))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// GetProtocolHistoryPageJSON reads per-protocol valuation events in O(limit) without global scan (M4).
func GetProtocolHistoryPageJSON(slug string, offset, limit int) string {
	pr, ok := protocols.Get(strings.TrimSpace(slug)).(*ProtocolRecord)
	if !ok {
		return `{"error":"protocol not found"}`
	}
	offset, limit = clampPagination(offset, limit)
	var b strings.Builder
	b.WriteString(`{"protocol":`)
	b.WriteString(evidence.EscapeJSON(pr.Slug))
	b.WriteString(`,"total":`)
	b.WriteString(strconv.Itoa(pr.ValuationHistory.Size()))
	b.WriteString(`,"offset":`)
	b.WriteString(strconv.Itoa(offset))
	b.WriteString(`,"limit":`)
	b.WriteString(strconv.Itoa(limit))
	b.WriteString(`,"items":[`)
	first := true
	pr.ValuationHistory.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalValuationEventJSON(value.(*ValuationEvent)))
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

// GetLedgerSummaryJSON returns a strictly bounded JSON snapshot separating live vs. genesis metrics (M3, M4).
func GetLedgerSummaryJSON() string {
	var b strings.Builder
	b.WriteString(`{"merkle_commitment":`)
	b.WriteString(evidence.EscapeJSON(merkleFrontier.VersionedCommitment()))
	b.WriteString(`,"merkle_root":`)
	b.WriteString(evidence.EscapeJSON(merkleFrontier.Root()))
	b.WriteString(`,"merkle_leaf_count":`)
	b.WriteString(strconv.FormatUint(merkleFrontier.Count(), 10))
	b.WriteString(`,"review_policy":{"reviewer_quorum":`)
	b.WriteString(strconv.Itoa(ReviewerQuorum))
	b.WriteString(`,"reject_threshold":`)
	b.WriteString(strconv.Itoa(RejectThreshold))
	b.WriteString(`,"dispute_threshold":`)
	b.WriteString(strconv.Itoa(DisputeThreshold))
	b.WriteString(`,"min_operational_reviewers":`)
	b.WriteString(strconv.Itoa(MinOperationalReviewers))
	b.WriteString(`,"dispute_window_blocks":`)
	b.WriteString(strconv.FormatInt(DisputeWindowBlocks, 10))
	b.WriteString(`,"active_reviewers":`)
	b.WriteString(strconv.Itoa(reviewerCount))
	b.WriteString(`,"committee_ready":`)
	b.WriteString(strconv.FormatBool(IsCommitteeReady()))
	b.WriteString(`,"admin":`)
	b.WriteString(evidence.EscapeJSON(adminAddr.String()))
	b.WriteString(`,"pending_admin":`)
	b.WriteString(evidence.EscapeJSON(pendingAdminAddr.String()))
	b.WriteString(`},"live_counts":{"protocols":`)
	b.WriteString(strconv.Itoa(liveProtocolCount))
	b.WriteString(`,"evidences":`)
	b.WriteString(strconv.Itoa(liveEvidenceCount))
	b.WriteString(`,"verified":`)
	b.WriteString(strconv.Itoa(liveVerifiedCount))
	b.WriteString(`,"pending":`)
	b.WriteString(strconv.Itoa(liveEvidenceCount - liveVerifiedCount - liveRejectedCount - liveDisputedCount - liveExpiredCount))
	b.WriteString(`,"rejected":`)
	b.WriteString(strconv.Itoa(liveRejectedCount))
	b.WriteString(`,"disputed":`)
	b.WriteString(strconv.Itoa(liveDisputedCount))
	b.WriteString(`,"expired":`)
	b.WriteString(strconv.Itoa(liveExpiredCount))
	b.WriteString(`,"valuation_events":`)
	b.WriteString(strconv.Itoa(liveValuationEventCount))
	b.WriteString(`,"verifiers":`)
	b.WriteString(strconv.Itoa(liveVerifierCount))
	b.WriteString(`},"genesis_counts":{"protocols":`)
	b.WriteString(strconv.Itoa(genesisProtocolCount))
	b.WriteString(`,"evidences":`)
	b.WriteString(strconv.Itoa(genesisEvidenceCount))
	b.WriteString(`,"verified":`)
	b.WriteString(strconv.Itoa(genesisVerifiedCount))
	b.WriteString(`,"valuation_events":`)
	b.WriteString(strconv.Itoa(genesisValuationEventCount))
	b.WriteString(`,"verifiers":`)
	b.WriteString(strconv.Itoa(genesisVerifierCount))
	b.WriteString(`},"protocols":[`)

	first := true
	protocolsByFDV.IterateByOffset(0, 25, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalProtocolJSON(value.(*ProtocolRecord)))
		return false
	})

	b.WriteString(`],"evidences":[`)
	first = true
	evidencesBySeq.ReverseIterateByOffset(0, 25, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalEvidenceJSON(value.(*EvidenceRecord)))
		return false
	})

	b.WriteString(`],"valuation_events":[`)
	first = true
	valuationHistory.ReverseIterateByOffset(0, 20, func(key string, value any) bool {
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(marshalValuationEventJSON(value.(*ValuationEvent)))
		return false
	})

	b.WriteString(`]}`)
	return b.String()
}

func marshalProtocolJSON(pr *ProtocolRecord) string {
	origin := "community_declared"
	if pr.IsGenesis {
		origin = "genesis_benchmark"
	}
	var b strings.Builder
	b.WriteString(`{"slug":`)
	b.WriteString(evidence.EscapeJSON(pr.Slug))
	b.WriteString(`,"name":`)
	b.WriteString(evidence.EscapeJSON(pr.Name))
	b.WriteString(`,"category":`)
	b.WriteString(evidence.EscapeJSON(pr.Category))
	b.WriteString(`,"origin":`)
	b.WriteString(evidence.EscapeJSON(origin))
	b.WriteString(`,"is_genesis":`)
	b.WriteString(strconv.FormatBool(pr.IsGenesis))
	b.WriteString(`,"creator":`)
	b.WriteString(evidence.EscapeJSON(pr.Creator.String()))
	b.WriteString(`,"base_fdv_usd":`)
	b.WriteString(strconv.FormatInt(pr.BaseFDVUSD, 10))
	b.WriteString(`,"composite_bps":`)
	b.WriteString(strconv.FormatInt(pr.Current.CompositeBps, 10))
	b.WriteString(`,"multiplier_bps":`)
	b.WriteString(strconv.FormatInt(pr.Current.MultiplierBps, 10))
	b.WriteString(`,"initial_tge_bps":`)
	b.WriteString(strconv.FormatInt(pr.InitialTGEBps, 10))
	b.WriteString(`,"finalized_tge_bps":`)
	b.WriteString(strconv.FormatInt(pr.FinalizedTGEBps, 10))
	b.WriteString(`,"current_tge_bps":`)
	b.WriteString(strconv.FormatInt(pr.Current.TGEProbBps, 10))
	b.WriteString(`,"initial_fdv_usd":`)
	b.WriteString(strconv.FormatInt(pr.InitialFDVUSD, 10))
	b.WriteString(`,"implied_fdv_usd":`)
	b.WriteString(strconv.FormatInt(pr.Current.ImpliedFDVUSD, 10))
	b.WriteString(`,"delta_fdv_usd":`)
	b.WriteString(strconv.FormatInt(pr.Current.ImpliedFDVUSD-pr.InitialFDVUSD, 10))
	b.WriteString(`,"history_count":`)
	b.WriteString(strconv.Itoa(pr.AllHistory.Size()))
	b.WriteString(`,"pending_count":`)
	b.WriteString(strconv.Itoa(pr.PendingQueue.Size()))
	b.WriteString(`,"active_signal_count":`)
	b.WriteString(strconv.Itoa(pr.ActiveSignals.Size()))
	b.WriteString(`,"archived_signal_count":`)
	b.WriteString(strconv.Itoa(pr.ArchivedSignalCount))
	b.WriteByte('}')
	return b.String()
}

func marshalEvidenceJSON(rec *EvidenceRecord) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(evidence.EscapeJSON(rec.ID))
	b.WriteString(`,"is_genesis":`)
	b.WriteString(strconv.FormatBool(rec.IsGenesis))
	b.WriteString(`,"case_slug":`)
	b.WriteString(evidence.EscapeJSON(rec.Envelope.CaseSlug))
	b.WriteString(`,"protocol_slug":`)
	b.WriteString(evidence.EscapeJSON(rec.Envelope.ProtocolSlug))
	b.WriteString(`,"claim":`)
	b.WriteString(evidence.EscapeJSON(rec.Envelope.Claim))
	b.WriteString(`,"verdict":`)
	b.WriteString(evidence.EscapeJSON(rec.Envelope.Verdict))
	b.WriteString(`,"confidence_bps":`)
	b.WriteString(strconv.FormatInt(rec.Envelope.ConfidenceBps, 10))
	b.WriteString(`,"seal":`)
	b.WriteString(evidence.EscapeJSON(rec.Seal))
	b.WriteString(`,"status":`)
	b.WriteString(evidence.EscapeJSON(rec.Status))
	b.WriteString(`,"archived":`)
	b.WriteString(strconv.FormatBool(rec.Archived))
	b.WriteString(`,"submitter":`)
	b.WriteString(evidence.EscapeJSON(rec.Submitter.String()))
	b.WriteString(`,"support_count":`)
	b.WriteString(strconv.Itoa(rec.SupportCount))
	b.WriteString(`,"reject_count":`)
	b.WriteString(strconv.Itoa(rec.RejectCount))
	b.WriteString(`,"dispute_count":`)
	b.WriteString(strconv.Itoa(rec.DisputeCount))
	b.WriteString(`,"frozen_weight_bps":`)
	b.WriteString(strconv.FormatInt(rec.FrozenWeightBps, 10))
	b.WriteString(`,"frozen_shift_bps":`)
	b.WriteString(strconv.FormatInt(rec.FrozenShiftBps, 10))
	b.WriteString(`,"created_height":`)
	b.WriteString(strconv.FormatInt(rec.CreatedHeight, 10))
	b.WriteString(`,"resolved_height":`)
	b.WriteString(strconv.FormatInt(rec.ResolvedHeight, 10))
	b.WriteString(`,"issued_at":`)
	b.WriteString(evidence.EscapeJSON(rec.Envelope.IssuedAt))
	b.WriteString(`,"sources":[`)
	for i, s := range rec.Envelope.Sources {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"title":`)
		b.WriteString(evidence.EscapeJSON(s.Title))
		b.WriteString(`,"url":`)
		b.WriteString(evidence.EscapeJSON(s.URL))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

func marshalValuationEventJSON(ve *ValuationEvent) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(evidence.EscapeJSON(ve.ID))
	b.WriteString(`,"is_genesis":`)
	b.WriteString(strconv.FormatBool(ve.IsGenesis))
	b.WriteString(`,"protocol":`)
	b.WriteString(evidence.EscapeJSON(ve.ProtocolSlug))
	b.WriteString(`,"evidence_id":`)
	b.WriteString(evidence.EscapeJSON(ve.EvidenceID))
	b.WriteString(`,"reason":`)
	b.WriteString(evidence.EscapeJSON(ve.Reason))
	b.WriteString(`,"frozen_weight_bps":`)
	b.WriteString(strconv.FormatInt(ve.FrozenWeightBps, 10))
	b.WriteString(`,"frozen_shift_bps":`)
	b.WriteString(strconv.FormatInt(ve.FrozenShiftBps, 10))
	b.WriteString(`,"before_tge_bps":`)
	b.WriteString(strconv.FormatInt(ve.BeforeTGEBps, 10))
	b.WriteString(`,"after_tge_bps":`)
	b.WriteString(strconv.FormatInt(ve.AfterTGEBps, 10))
	b.WriteString(`,"before_fdv_usd":`)
	b.WriteString(strconv.FormatInt(ve.BeforeFDVUSD, 10))
	b.WriteString(`,"after_fdv_usd":`)
	b.WriteString(strconv.FormatInt(ve.AfterFDVUSD, 10))
	b.WriteString(`,"height":`)
	b.WriteString(strconv.FormatInt(ve.Height, 10))
	b.WriteByte('}')
	return b.String()
}
