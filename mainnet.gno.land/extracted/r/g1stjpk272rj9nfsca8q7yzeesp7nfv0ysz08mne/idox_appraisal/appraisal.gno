package idox_appraisal

import (
	"chain"
	"chain/runtime"
	"strconv"

)

func AuthorizeRecorder(cur realm, recorder address, allowed bool) {
	if cur.Previous().Address() != adminAddr {
		panic("unauthorized: only admin can manage recorders")
	}
	recorders.Set(recorder.String(), allowed)
}

func RegisterProperty(
	cur realm,
	locationID string,
	jurisdiction string,
	parcelHash string,
	owner address,
	x402Slug string,
) {
	if !isAuthorizedRecorder(cur.Previous().Address()) {
		panic("unauthorized: recorder not approved")
	}
	if locationID == "" || jurisdiction == "" || parcelHash == "" || owner == "" {
		panic("invalid property appraisal fields")
	}
	if appraisals.Has(locationID) {
		panic("property appraisal already registered")
	}

	p := &PropertyAppraisal{
		LocationID:   locationID,
		Jurisdiction: jurisdiction,
		ParcelHash:   parcelHash,
		Owner:        owner,
		X402Slug:     x402Slug,
		CreatedBlock: runtime.ChainHeight(),
	}
	appraisals.Set(locationID, p)

	chain.Emit(
		"property_registered",
		"location_id", locationID,
		"jurisdiction", jurisdiction,
		"owner", owner.String(),
	)
}

func TransferAppraisal(cur realm, locationID string, newOwner address) {
	p := getAppraisal(locationID)
	if cur.Previous().Address() != p.Owner {
		panic("unauthorized: only appraisal owner can transfer")
	}
	if newOwner == "" {
		panic("newOwner cannot be empty")
	}
	prev := p.Owner
	p.Owner = newOwner

	chain.Emit(
		"property_appraisal_transferred",
		"location_id", locationID,
		"from", prev.String(),
		"to", newOwner.String(),
	)
}

func AppendRecord(
	cur realm,
	locationID string,
	poolID uint64,
	kind string,
	title string,
	contractor address,
	requiredBadge string,
	amountUgnot int64,
	proofHash string,
	inspectorID string,
) uint64 {
	caller := cur.Previous().Address()
	if !isAuthorizedRecorder(caller) {
		panic("unauthorized: caller cannot append appraisal records")
	}
	switch kind {
	case KindMilestone, KindChangeOrder, KindInspection, KindCompletion:
	default:
		panic("invalid record kind")
	}
	if title == "" || proofHash == "" {
		panic("title and proofHash are required")
	}

	p := getAppraisal(locationID)
	id := recSeq.Next()
	rec := &AppraisalRecord{
		RecordID:      uint64(id),
		LocationID:    locationID,
		PoolID:        poolID,
		Kind:          kind,
		Title:         title,
		Contractor:    contractor,
		RequiredBadge: requiredBadge,
		AmountUgnot:   amountUgnot,
		ProofHash:     proofHash,
		InspectorID:   inspectorID,
		RecordedBy:    caller,
		BlockHeight:   runtime.ChainHeight(),
	}
	p.Records = append(p.Records, rec)
	if amountUgnot > 0 {
		p.TotalVerifiedSpend += amountUgnot
	}

	chain.Emit(
		"appraisal_record_appended",
		"record_id", strconv.FormatUint(rec.RecordID, 10),
		"location_id", locationID,
		"pool_id", strconv.FormatUint(poolID, 10),
		"kind", kind,
		"proof_hash", proofHash,
	)
	return rec.RecordID
}

func GetRecordCount(locationID string) int {
	return len(getAppraisal(locationID).Records)
}

func GetTotalVerifiedSpend(locationID string) int64 {
	return getAppraisal(locationID).TotalVerifiedSpend
}
