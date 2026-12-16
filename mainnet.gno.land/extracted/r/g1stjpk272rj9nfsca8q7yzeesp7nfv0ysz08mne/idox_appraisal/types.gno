package idox_appraisal

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	KindMilestone   = "milestone"
	KindChangeOrder = "change_order"
	KindInspection  = "inspection"
	KindCompletion  = "completion"
)

type AppraisalRecord struct {
	RecordID      uint64
	LocationID    string
	PoolID        uint64
	Kind          string
	Title         string
	Contractor    address
	RequiredBadge string
	AmountUgnot   int64
	ProofHash     string
	InspectorID   string
	RecordedBy    address
	BlockHeight   int64
}

type PropertyAppraisal struct {
	LocationID         string
	Jurisdiction       string
	ParcelHash         string // Off-chain deed/APN digest (no raw PII on-chain)
	Owner              address
	X402Slug           string // Optional PayGate x402 slug for gated full dossier
	Records            []*AppraisalRecord
	TotalVerifiedSpend int64
	CreatedBlock       int64
}

var (
	adminAddr  address
	recSeq     seqid.ID
	appraisals *avl.Tree // locationID -> *PropertyAppraisal
	recorders  *avl.Tree // addr string -> bool
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
	if adminAddr == "" {
		adminAddr = cur.Address()
	}
	appraisals = avl.NewTree()
	recorders = avl.NewTree()
}

func getAppraisal(locationID string) *PropertyAppraisal {
	raw := appraisals.Get(locationID)
	if raw == nil {
		panic("property appraisal not found: " + locationID)
	}
	return raw.(*PropertyAppraisal)
}

func isAuthorizedRecorder(addr address) bool {
	if addr == adminAddr {
		return true
	}
	raw := recorders.Get(addr.String())
	return raw != nil && raw.(bool)
}
