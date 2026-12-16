package idox_pools

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

type PoolStatus uint8

const (
	StatusSeeding PoolStatus = iota
	StatusActive
	StatusClosed
	StatusCancelled
)

type Tranche uint8

const (
	TrancheSenior Tranche = iota
	TrancheJunior
)

type CoreTerms struct {
	Title             string
	AssetID           string // Universal collateral/asset anchor: parcel APN, VIN/serial, PO hash, or project ID
	LocationID        string // Backwards-compatible alias for AssetID
	DocRef            string
	LoanClass         string // e.g. "construction_rehab", "equipment_fleet", "solar_energy", "trade_po", "working_capital"
	Sponsor           address
	Contractor        address // Primary operator / contractor / borrower-executor
	BaseBudget        int64
	ContingencyCap    int64
	SeniorTarget      int64
	JuniorTarget      int64
	SeniorYieldBps    int64
	JuniorYieldBps    int64
	MinSeedTotal      int64
	SeedDeadlineBlock int64
	MaxSinglePayout   int64
	CooldownBlocks    int64
}

type Milestone struct {
	ID            int
	Title         string
	RequiredBadge string
	Allocation    int64
	FromChangeOrd bool
	Released      bool
}

type ChangeOrder struct {
	ID             int
	Title          string
	RequiredBadge  string
	Amount         int64
	ProofHash      string
	Approved       bool
	BorrowerFunded int64
	ProposedBlock  int64
}

type Pool struct {
	ID                 uint64
	Status             PoolStatus
	Terms              CoreTerms // Immutable after creation
	SeniorSeeded       int64
	JuniorSeeded       int64
	SeniorShares       *avl.Tree // lenderAddr -> int64
	JuniorShares       *avl.Tree // lenderAddr -> int64
	Claimed            *avl.Tree // lenderAddr -> bool
	Milestones         []*Milestone
	ChangeOrders       []*ChangeOrder
	ContingencyUsed    int64
	ReleasedTotal      int64
	RepaidTotal        int64
	CreatedBlock       int64
	RiskMemos          []*RiskMemo
	RetainageBps       int64 // Default 1000 (10%), reducible to 200 (2%) via $IDOX operator bond
	FeeRebateBps       int64 // Up to 50 bps fee discount via $IDOX fee burn
	IdoxBondedUidox    int64
	IdoxFeeBurnedUidox int64
}

type RiskMemo struct {
	Analyst        address
	AgentID        string
	Grade          string
	Score          int
	Summary        string
	ReportHash     string
	PublishedBlock int64
}

var (
	poolSeq seqid.ID
	pools   *avl.Tree // seqid string -> *Pool
)

func init(cur realm) {
	pools = avl.NewTree()
}

func getPool(poolID uint64) *Pool {
	raw := pools.Get(seqid.ID(poolID).String())
	if raw == nil {
		panic("pool not found")
	}
	return raw.(*Pool)
}

func getShare(tree *avl.Tree, addr string) int64 {
	raw := tree.Get(addr)
	if raw == nil {
		return 0
	}
	return raw.(int64)
}
