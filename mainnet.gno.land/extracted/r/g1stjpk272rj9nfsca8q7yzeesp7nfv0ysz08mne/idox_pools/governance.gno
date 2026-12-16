package idox_pools

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

type PoolType uint8

const (
	PoolTypeConstructionRehab PoolType = iota
	PoolTypeSelfFunded
	PoolTypeDAOGrant
	PoolTypeCommercialCredit
)

type DraftStatus uint8

const (
	DraftStatusOpen DraftStatus = iota
	DraftStatusActive
)

type VaultGovernance struct {
	PoolType      PoolType
	ParamAdmin    address // Pool DAO, GovDAO, Funder, or Creator
	ParamsMutable bool    // One-way lock: once false on Active, frozen forever
}

type TriPartySignOff struct {
	Funder           address
	Client           address
	Contractor       address
	RFPHash          string
	FunderSigned     bool
	ClientSigned     bool
	ContractorSigned bool
}

type VaultDraft struct {
	ID              uint64
	Status          DraftStatus
	Title           string
	AssetID         string
	BaseBudget      int64
	RetainageBps    int64
	ContingencyBps  int64
	MaxSinglePayout int64
	CooldownBlocks  int64
	Gov             VaultGovernance
	SignOff         TriPartySignOff
	CreatedBlock    int64
}

var (
	draftSeq seqid.ID
	drafts   *avl.Tree // seqid string -> *VaultDraft
)

func init() {
	drafts = avl.NewTree()
}

func getDraft(draftID uint64) *VaultDraft {
	raw := drafts.Get(seqid.ID(draftID).String())
	if raw == nil {
		panic("vault draft not found")
	}
	return raw.(*VaultDraft)
}

func presetForPoolType(pt PoolType, funder, client, creator address) (VaultGovernance, int64, int64, int64) {
	switch pt {
	case PoolTypeSelfFunded:
		return VaultGovernance{PoolType: pt, ParamAdmin: client, ParamsMutable: true}, 1000, 1000, 21600
	case PoolTypeDAOGrant:
		return VaultGovernance{PoolType: pt, ParamAdmin: creator, ParamsMutable: true}, 0, 0, 43200
	case PoolTypeCommercialCredit:
		return VaultGovernance{PoolType: pt, ParamAdmin: funder, ParamsMutable: false}, 500, 500, 43200
	default: // PoolTypeConstructionRehab
		return VaultGovernance{PoolType: PoolTypeConstructionRehab, ParamAdmin: funder, ParamsMutable: false}, 1000, 1000, 43200
	}
}

// CreateVaultDraft preloads parameters from poolType and opens a 3-of-3 sign-off draft.
func CreateVaultDraft(
	cur realm,
	poolType PoolType,
	title string,
	assetID string,
	funder address,
	client address,
	contractor address,
	paramAdmin address,
	rfpHash string,
	baseBudget int64,
) uint64 {
	if title == "" || baseBudget <= 0 || rfpHash == "" {
		panic("invalid draft title, budget, or rfpHash")
	}
	if funder == "" || client == "" || contractor == "" {
		panic("funder, client, and contractor addresses are required")
	}

	creator := cur.Previous().Address()
	gov, retainageBps, contingencyBps, cooldown := presetForPoolType(poolType, funder, client, creator)
	if paramAdmin != "" {
		gov.ParamAdmin = paramAdmin
	}

	id := draftSeq.Next()
	d := &VaultDraft{
		ID:              uint64(id),
		Status:          DraftStatusOpen,
		Title:           title,
		AssetID:         assetID,
		BaseBudget:      baseBudget,
		RetainageBps:    retainageBps,
		ContingencyBps:  contingencyBps,
		MaxSinglePayout: baseBudget / 2,
		CooldownBlocks:  cooldown,
		Gov:             gov,
		SignOff: TriPartySignOff{
			Funder:     funder,
			Client:     client,
			Contractor: contractor,
			RFPHash:    rfpHash,
		},
		CreatedBlock: runtime.ChainHeight(),
	}
	drafts.Set(id.String(), d)
	return uint64(id)
}

// CustomizeDraft lets any of the 3 parties or ParamAdmin adjust preloaded terms before activation.
// Any edit automatically resets all existing signatures to false.
func CustomizeDraft(
	cur realm,
	draftID uint64,
	paramAdmin address,
	paramsMutable bool,
	retainageBps int64,
	contingencyBps int64,
	maxSinglePayout int64,
	cooldownBlocks int64,
	rfpHash string,
) {
	d := getDraft(draftID)
	if d.Status != DraftStatusOpen {
		panic("cannot customize: draft is already active")
	}
	caller := cur.Previous().Address()
	if caller != d.SignOff.Funder && caller != d.SignOff.Client && caller != d.SignOff.Contractor && caller != d.Gov.ParamAdmin {
		panic("unauthorized: only draft parties or paramAdmin can customize")
	}
	if retainageBps < 0 || retainageBps > 2500 || contingencyBps < 0 || contingencyBps > 2500 || maxSinglePayout <= 0 {
		panic("invalid draft parameter bounds")
	}

	if paramAdmin != "" {
		d.Gov.ParamAdmin = paramAdmin
	}
	d.Gov.ParamsMutable = paramsMutable
	d.RetainageBps = retainageBps
	d.ContingencyBps = contingencyBps
	d.MaxSinglePayout = maxSinglePayout
	d.CooldownBlocks = cooldownBlocks
	if rfpHash != "" {
		d.SignOff.RFPHash = rfpHash
	}

	// Reset all signatures so no party is bound to modified terms.
	d.SignOff.FunderSigned = false
	d.SignOff.ClientSigned = false
	d.SignOff.ContractorSigned = false
}

// SignVaultTerms records a signature from Funder, Client, or Contractor.
// Once all 3 have signed, the draft automatically flips to DraftStatusActive.
func SignVaultTerms(cur realm, draftID uint64) bool {
	d := getDraft(draftID)
	if d.Status != DraftStatusOpen {
		panic("draft is already active")
	}
	caller := cur.Previous().Address()
	matched := false
	if caller == d.SignOff.Funder {
		d.SignOff.FunderSigned = true
		matched = true
	}
	if caller == d.SignOff.Client {
		d.SignOff.ClientSigned = true
		matched = true
	}
	if caller == d.SignOff.Contractor {
		d.SignOff.ContractorSigned = true
		matched = true
	}
	if !matched {
		panic("unauthorized: caller is not funder, client, or contractor")
	}

	if d.SignOff.FunderSigned && d.SignOff.ClientSigned && d.SignOff.ContractorSigned {
		d.Status = DraftStatusActive
		chain.Emit("vault_draft_activated", "draft_id", strconv.FormatUint(draftID, 10), "rfp_hash", d.SignOff.RFPHash)
		return true
	}
	return false
}

// ToggleParamsMutable lets ParamAdmin permanently lock parameters on an Active vault.
func ToggleParamsMutable(cur realm, draftID uint64, mutable bool) {
	d := getDraft(draftID)
	if cur.Previous().Address() != d.Gov.ParamAdmin {
		panic("unauthorized: paramAdmin only")
	}
	if d.Status == DraftStatusActive && !d.Gov.ParamsMutable && mutable {
		panic("guardrail blocked: parameters are permanently locked")
	}
	d.Gov.ParamsMutable = mutable
}

// UpdateActiveParams lets ParamAdmin adjust guardrails on an Active vault while ParamsMutable is true.
func UpdateActiveParams(cur realm, draftID uint64, maxSinglePayout int64, cooldownBlocks int64) {
	d := getDraft(draftID)
	if d.Status != DraftStatusActive {
		panic("vault is not active")
	}
	if cur.Previous().Address() != d.Gov.ParamAdmin {
		panic("unauthorized: paramAdmin only")
	}
	if !d.Gov.ParamsMutable {
		panic("guardrail blocked: vault parameters are immutable")
	}
	if maxSinglePayout <= 0 || cooldownBlocks < 0 {
		panic("invalid guardrail values")
	}
	d.MaxSinglePayout = maxSinglePayout
	d.CooldownBlocks = cooldownBlocks
}
