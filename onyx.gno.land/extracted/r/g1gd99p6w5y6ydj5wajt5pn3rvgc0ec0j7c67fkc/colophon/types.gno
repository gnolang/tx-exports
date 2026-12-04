// Package colophon implements the Colophon Executable Living-Specification &
// Conviction-Governance Protocol on Gno.land.
//
// Core architectural guarantees:
//   - Living Markdown specifications are versioned via pure-Gno Myers O(ND)
//     shortest-edit-script patches (p/diff) with machine-verified ParamBinding.
//   - Continuous O(log dh) conviction accumulation and 2D risk-tiered +
//     spend-proportional quadratic thresholds (p/conviction) govern every PR.
//   - Segregated accounting enforces:
//       RealmBankBalanceUgnot == sum(Charter.GovernanceTreasuryUgnot) + totalClaimablePatronage
//   - Full-treasury Minority Ragequit during the serial Timelock window locks
//     YES-backers' staked shares and re-verifies post-exit solvency at ExecutePR.
//   - ExecutePR atomically applies the Myers diff (with 2-line context-anchored
//     disjoint fast-forward), invokes external governed target realms via
//     Interrealm v2 cross(cur), and credits zero-dust co-author & 1-hop citation
//     royalties into the ClaimablePatronage pull-ledger.
package colophon

import (
	"strconv"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
	"gno.land/p/nt/avl/v0"
)

const (
	colophonPkgPath = "gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon"

	MaxCitationsPerSpec           = 5
	MaxTotalCitationBps           = 2000 // 20% max combined 1-hop upstream citation split
	MaxCoAuthorsPerSpec           = 8
	MaxActiveAllocationsPerMember = 12
	MaxProposerWeightUnits        = 100
	InitialAuthorUnits            = 100
	DefaultProposerUnits          = 20

	MaxTitleLen     = 120
	MaxRationaleLen = 600
	MaxSlugLen      = 40
	MaxDescLen      = 320
	MinJoinUgnot    = 1000
	MinTipUgnot     = 100

	// Patronage split on ExecutePR grants:
	//   50% (5000 bps) direct to PR proposer,
	//   up to 20% (sum of spec.Citations[i].Bps <= 2000 bps) to 1-hop cited specs,
	//   remainder (>= 3000 bps) to spec co-author provenance pool,
	//   all integer division dust credited to the primary recipient (zero dust lost).
	ProposerGrantBps = 5000
)

// PRStatus identifies the lifecycle stage of a Patch PR.
type PRStatus string

const (
	StatusAccumulating PRStatus = "ACCUMULATING"
	StatusTimelocked   PRStatus = "TIMELOCKED"
	StatusNeedsRebase  PRStatus = "NEEDS_REBASE"
	StatusExecuted     PRStatus = "EXECUTED"
	StatusCancelled    PRStatus = "CANCELLED"
)

// StakeAllocation tracks one member's active share allocation on one Patch PR.
type StakeAllocation struct {
	PRID   int64
	Amount int64
}

// MemberPosition holds one member's Charter governance shares and active PR
// stake allocations (capped at MaxActiveAllocationsPerMember = 12 for O(1) unwind).
type MemberPosition struct {
	Address     address
	Shares      int64
	Allocations []StakeAllocation
}

func (m *MemberPosition) allocationFor(prID int64) int64 {
	for _, a := range m.Allocations {
		if a.PRID == prID {
			return a.Amount
		}
	}
	return 0
}

func (m *MemberPosition) totalAllocated() int64 {
	var sum int64
	for _, a := range m.Allocations {
		sum += a.Amount
	}
	return sum
}

func (m *MemberPosition) setAllocation(prID, amount int64) {
	for i := range m.Allocations {
		if m.Allocations[i].PRID == prID {
			if amount <= 0 {
				m.Allocations = append(m.Allocations[:i], m.Allocations[i+1:]...)
			} else {
				m.Allocations[i].Amount = amount
			}
			return
		}
	}
	if amount > 0 {
		if len(m.Allocations) >= MaxActiveAllocationsPerMember {
			panic("colophon: member exceeds MaxActiveAllocationsPerMember (12)")
		}
		m.Allocations = append(m.Allocations, StakeAllocation{PRID: prID, Amount: amount})
	}
}

func (m *MemberPosition) removeAllocation(prID int64) int64 {
	for i := range m.Allocations {
		if m.Allocations[i].PRID == prID {
			amt := m.Allocations[i].Amount
			m.Allocations = append(m.Allocations[:i], m.Allocations[i+1:]...)
			return amt
		}
	}
	return 0
}

// Charter is an isolated governance & specification domain with its own
// conviction cadence, Ragequit treasury, share ledger, and serial timelock.
type Charter struct {
	ID                      int64
	Slug                    string
	Name                    string
	Description             string
	Creator                 address
	Params                  conviction.Params
	GovernanceTreasuryUgnot int64
	TotalShares             int64
	ActiveTimelockPRID      int64     // 0 when no PR is in Timelock
	Members                 *avl.Tree // address.String() -> *MemberPosition
	SpecIDs                 []int64
	PRIDs                   []int64
	TotalRagequits          int64
	CreatedHeight           int64
}

// Citation is a strictly acyclic 1-hop upstream normative reference (CitedSpecID < Spec.ID).
type Citation struct {
	CitedSpecID int64
	Bps         int64
}

// CoAuthorShare records voter-ratified provenance weight units for a contributor.
type CoAuthorShare struct {
	Author address
	Units  int64
}

// SpecRevision stores one immutable historical milestone of a Living Specification.
type SpecRevision struct {
	Version        int64
	PRID           int64 // 0 for v1 publication
	Author         address
	BlockHeight    int64
	Content        string
	UnifiedDiff    string
	FastForwarded  bool
	ExecutedAction string
}

// LivingSpec is a canonical, versioned on-chain Markdown specification with
// acyclic 1-hop citations and a bounded Co-Author Provenance Ledger.
type LivingSpec struct {
	ID               int64
	CharterID        int64
	Code             string
	Title            string
	Author           address
	Version          int64
	Content          string
	Citations        []Citation
	CoAuthors        []CoAuthorShare
	Revisions        []SpecRevision
	TotalTipsUgnot   int64
	TotalGrantsUgnot int64
	CreatedHeight    int64
	UpdatedHeight    int64
}

// ActionSpec is an inspectable, Adena-compatible value-type cross-realm action
// cryptographically bound to a `@param[ParamKey]` directive in the Myers diff.
type ActionSpec struct {
	HasAction      bool
	TargetPkgPath  string
	ParamKey       string
	ExpectedOldVal string
	ProposedNewVal string
}

// PatchPR is a conviction-governed Myers O(ND) diff proposal against a LivingSpec.
type PatchPR struct {
	ID                  int64
	CharterID           int64
	SpecID              int64
	BaseVersion         int64
	Title               string
	Rationale           string
	Author              address
	Patch               diff.Patch
	UnifiedDiff         string
	Tier                conviction.RiskTier
	Action              ActionSpec
	RequestedUgnot      int64
	ProposerWeightUnits int64
	Status              PRStatus
	TotalStaked         int64
	LastConviction      int64
	LastHeight          int64
	CreatedHeight       int64
	QueuedShareSupply   int64
	QueuedThreshold     int64
	TimelockStartHeight int64
	TimelockEndHeight   int64
	ExecutedHeight      int64
	ExecutedVersion     int64
	FastForwarded       bool
	LastNote            string
	Backers             []address
}

func (pr *PatchPR) addBacker(addr address) {
	for _, b := range pr.Backers {
		if b == addr {
			return
		}
	}
	pr.Backers = append(pr.Backers, addr)
}

func (pr *PatchPR) removeBacker(addr address) {
	for i, b := range pr.Backers {
		if b == addr {
			pr.Backers = append(pr.Backers[:i], pr.Backers[i+1:]...)
			return
		}
	}
}

// Realm-wide persistent AVL state.
var (
	charters                = avl.NewTree() // padded id -> *Charter
	charterBySlug           = avl.NewTree() // slug -> int64 id
	specs                   = avl.NewTree() // padded id -> *LivingSpec
	prs                     = avl.NewTree() // padded id -> *PatchPR
	targetBindings          = avl.NewTree() // target path and parameter -> authoritative spec ID
	targets                 = avl.NewTree() // targetPkgPath -> conviction.GovernedTarget
	claimablePatronage      = avl.NewTree() // address.String() -> int64 ugnot
	totalClaimablePatronage int64

	nextCharterID int64 = 1
	nextSpecID    int64 = 1
	nextPRID      int64 = 1
)

func padID(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getCharter(id int64) (*Charter, bool) {
	if id <= 0 {
		return nil, false
	}
	v := charters.Get(padID(id))
	if v == nil {
		return nil, false
	}
	return v.(*Charter), true
}

func mustGetCharter(id int64) *Charter {
	c, ok := getCharter(id)
	if !ok {
		panic("colophon: charter not found: " + strconv.FormatInt(id, 10))
	}
	return c
}

func getSpec(id int64) (*LivingSpec, bool) {
	if id <= 0 {
		return nil, false
	}
	v := specs.Get(padID(id))
	if v == nil {
		return nil, false
	}
	return v.(*LivingSpec), true
}

func mustGetSpec(id int64) *LivingSpec {
	s, ok := getSpec(id)
	if !ok {
		panic("colophon: spec not found: " + strconv.FormatInt(id, 10))
	}
	return s
}

func getPR(id int64) (*PatchPR, bool) {
	if id <= 0 {
		return nil, false
	}
	v := prs.Get(padID(id))
	if v == nil {
		return nil, false
	}
	return v.(*PatchPR), true
}

func mustGetPR(id int64) *PatchPR {
	pr, ok := getPR(id)
	if !ok {
		panic("colophon: patch PR not found: " + strconv.FormatInt(id, 10))
	}
	return pr
}

func getTarget(pkgPath string) (conviction.GovernedTarget, bool) {
	v := targets.Get(pkgPath)
	if v == nil {
		return nil, false
	}
	return v.(conviction.GovernedTarget), true
}

func getMember(c *Charter, addr address) *MemberPosition {
	v := c.Members.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*MemberPosition)
}

func getOrCreateMember(c *Charter, addr address) *MemberPosition {
	m := getMember(c, addr)
	if m != nil {
		return m
	}
	m = &MemberPosition{Address: addr}
	c.Members.Set(addr.String(), m)
	return m
}

func getClaimable(addr address) int64 {
	v := claimablePatronage.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func creditClaimable(addr address, amount int64) {
	if amount <= 0 || !addr.IsValid() {
		return
	}
	prev := getClaimable(addr)
	claimablePatronage.Set(addr.String(), prev+amount)
	totalClaimablePatronage += amount
}
