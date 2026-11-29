// Package clearring implements an On-Chain Multilateral Obligation & Invoice
// Clearinghouse on Gno.land. Participants bind bilateral payables into shared
// clearing rings; anyone can permissionlessly trigger atomic elementary cycle
// cancellation via p/ringnet (eliminating circular debt with 0 ugnot cash while
// proving exact per-member net-position conservation to the single ugnot), and
// residual obligations settle cleanly via native ugnot transfers.
package clearring

import (
	"strconv"
	"strings"

	"gno.land/p/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/ringnet"
	"gno.land/p/nt/avl/v0"
)

const (
	StatusPendingDebtor = ringnet.StatusPendingDebtor
	StatusActive        = ringnet.StatusActive
	StatusCleared       = ringnet.StatusCleared
	StatusSettled       = ringnet.StatusSettled
	StatusCancelled     = ringnet.StatusCancelled

	maxRingNameLen  = 64
	maxLabelLen     = 28
	maxMemoLen      = 120
	maxSummaryLen   = 420
	maxPageSize     = 25
	maxInt64        = int64(9223372036854775807)
	defaultRelPath  = "/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring"
)

// ClearingRing is a realm-declared multilateral clearing group.
// All fields are unexported; callers receive immutable RingSnapshot value copies.
type ClearingRing struct {
	id                 uint64
	name               string
	creator            address
	createdHeight      int64
	createdAt          int64
	totalGrossIssued   int64
	totalCycleCleared  int64
	totalCashSettled   int64
	roundsRun          int
	totalCyclesCleared int
	lastRoundID        uint64
	obligationCount    int
	memberCount        int
}

// Obligation is a realm-declared directed payable (debtor owes creditor).
type Obligation struct {
	id                 uint64
	ringID             uint64
	debtor             address
	creditor           address
	originalAmount     int64
	remainingAmount    int64
	cycleReducedAmount int64
	cashSettledAmount  int64
	memo               string
	status             string
	proposedBy         address
	createdHeight      int64
	settledHeight      int64
}

// ClearingEvent records one immutable atomic cycle-clearing round and its conservation proof.
type ClearingEvent struct {
	roundID      uint64
	ringID       uint64
	triggeredBy  address
	blockHeight  int64
	cyclesCount  int
	grossCleared int64
	edgesCleared int
	edgesReduced int
	conserved    bool
	netDrift     int64
	cycleSummary string
	edgeIDsCSV   string
}

// RingSnapshot is a read-only value copy of a ClearingRing (zero leaked pointers).
type RingSnapshot struct {
	ID                 uint64
	Name               string
	Creator            address
	CreatedHeight      int64
	CreatedAt          int64
	TotalGrossIssued   int64
	TotalCycleCleared  int64
	TotalCashSettled   int64
	OpenResidual       int64
	LiquiditySavedBps  int64
	RoundsRun          int
	TotalCyclesCleared int
	LastRoundID        uint64
	ObligationCount    int
	MemberCount        int
}

// ObligationSnapshot is a read-only value copy of an Obligation.
type ObligationSnapshot struct {
	ID                 uint64
	RingID             uint64
	Debtor             address
	Creditor           address
	OriginalAmount     int64
	RemainingAmount    int64
	CycleReducedAmount int64
	CashSettledAmount  int64
	Memo               string
	Status             string
	ProposedBy         address
	CreatedHeight      int64
	SettledHeight      int64
}

// ClearingEventSnapshot is a read-only value copy of a ClearingEvent.
type ClearingEventSnapshot struct {
	RoundID      uint64
	RingID       uint64
	TriggeredBy  address
	BlockHeight  int64
	CyclesCount  int
	GrossCleared int64
	EdgesCleared int
	EdgesReduced int
	Conserved    bool
	NetDrift     int64
	CycleSummary string
	EdgeIDsCSV   string
}

// MemberBalanceSnapshot summarizes one participant's net clearing balance in a ring.
type MemberBalanceSnapshot struct {
	Address         address
	Label           string
	GrossPayable    int64 // sum of active remaining amounts where member is debtor
	GrossReceivable int64 // sum of active remaining amounts where member is creditor
	NetPosition     int64 // GrossReceivable - GrossPayable
	CycleClearedVol int64 // sum of cycle-cleared reductions touching this member (as debtor or creditor)
	ActiveCount     int
}

// ProtocolStatsSnapshot aggregates global clearinghouse metrics as pure values.
type ProtocolStatsSnapshot struct {
	RingCount          int
	ObligationCount    int
	ClearingEventCount int
	TotalGrossIssued   int64
	TotalCycleCleared  int64
	TotalCashSettled   int64
	OpenResidual       int64
	LiquiditySavedBps  int64
	TotalCyclesCleared int
	TotalRoundsRun     int
}

// Persistent state — strictly unexported AVL trees (zero Go maps, zero leaked pointers).
var (
	rings             *avl.Tree // keyU64(ringID) -> *ClearingRing
	obligations       *avl.Tree // keyU64(obID) -> *Obligation
	clearingHistory   *avl.Tree // keyU64(roundID) -> *ClearingEvent
	ringObligations   *avl.Tree // pairKey(ringID, obID) -> uint64(obID)
	ringEvents        *avl.Tree // pairKey(ringID, roundID) -> uint64(roundID)
	ringLabels        *avl.Tree // ringAddrKey(ringID, addr) -> string(label)
	ringMembers       *avl.Tree // ringAddrKey(ringID, addr) -> bool(true)
	memberObligations *avl.Tree // addrPairKey(addr, obID) -> uint64(obID)
	memberRings       *avl.Tree // addrPairKey(addr, ringID) -> uint64(ringID)

	nextRingID           uint64
	nextObligationID     uint64
	nextRoundID          uint64
	protocolGrossIssued  int64
	protocolCycleCleared int64
	protocolCashSettled  int64
	protocolCyclesCount  int
	protocolRoundsRun    int
)

func init() {
	rings = avl.NewTree()
	obligations = avl.NewTree()
	clearingHistory = avl.NewTree()
	ringObligations = avl.NewTree()
	ringEvents = avl.NewTree()
	ringLabels = avl.NewTree()
	ringMembers = avl.NewTree()
	memberObligations = avl.NewTree()
	memberRings = avl.NewTree()
}

func keyU64(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func pairKey(a, b uint64) string {
	return keyU64(a) + ":" + keyU64(b)
}

func pairStart(a uint64) string {
	return keyU64(a) + ":"
}

func pairEnd(a uint64) string {
	return keyU64(a) + ";"
}

func ringAddrKey(ringID uint64, addr address) string {
	return keyU64(ringID) + ":" + string(addr)
}

func ringAddrStart(ringID uint64) string {
	return keyU64(ringID) + ":"
}

func ringAddrEnd(ringID uint64) string {
	return keyU64(ringID) + ";"
}

func addrPairKey(addr address, id uint64) string {
	return string(addr) + ":" + keyU64(id)
}

func addrStart(addr address) string {
	return string(addr) + ":"
}

func addrEnd(addr address) string {
	return string(addr) + ";"
}

func getRing(id uint64) *ClearingRing {
	raw := rings.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	r, ok := raw.(*ClearingRing)
	if !ok {
		return nil
	}
	return r
}

func mustRing(id uint64) *ClearingRing {
	r := getRing(id)
	if r == nil {
		panic("clearring: ring not found")
	}
	return r
}

func getObligation(id uint64) *Obligation {
	raw := obligations.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	ob, ok := raw.(*Obligation)
	if !ok {
		return nil
	}
	return ob
}

func mustObligation(id uint64) *Obligation {
	ob := getObligation(id)
	if ob == nil {
		panic("clearring: obligation not found")
	}
	return ob
}

func getClearingEvent(id uint64) *ClearingEvent {
	raw := clearingHistory.Get(keyU64(id))
	if raw == nil {
		return nil
	}
	ev, ok := raw.(*ClearingEvent)
	if !ok {
		return nil
	}
	return ev
}

func getLabel(ringID uint64, addr address) string {
	raw := ringLabels.Get(ringAddrKey(ringID, addr))
	if raw == nil {
		return ""
	}
	s, ok := raw.(string)
	if !ok {
		return ""
	}
	return s
}

func indexRingMember(r *ClearingRing, addr address) {
	k := ringAddrKey(r.id, addr)
	if !ringMembers.Has(k) {
		ringMembers.Set(k, true)
		r.memberCount++
	}
	mk := addrPairKey(addr, r.id)
	if !memberRings.Has(mk) {
		memberRings.Set(mk, r.id)
	}
}

func validateText(s string, maxLen int, allowEmpty bool, field string) string {
	trimmed := strings.TrimSpace(s)
	if !allowEmpty && trimmed == "" {
		panic("clearring: " + field + " cannot be empty")
	}
	if len(trimmed) > maxLen {
		panic("clearring: " + field + " exceeds max length")
	}
	return trimmed
}

func addChecked(a, b int64, ctx string) int64 {
	if b > 0 && a > maxInt64-b {
		panic("clearring: int64 overflow in " + ctx)
	}
	return a + b
}

func (r *ClearingRing) snapshot() RingSnapshot {
	st := ringnet.ComputeStats(r.totalGrossIssued, r.totalCycleCleared, r.totalCashSettled)
	return RingSnapshot{
		ID:                 r.id,
		Name:               r.name,
		Creator:            r.creator,
		CreatedHeight:      r.createdHeight,
		CreatedAt:          r.createdAt,
		TotalGrossIssued:   r.totalGrossIssued,
		TotalCycleCleared:  r.totalCycleCleared,
		TotalCashSettled:   r.totalCashSettled,
		OpenResidual:       st.OpenResidual,
		LiquiditySavedBps:  st.ClearRatioOfGrossBps,
		RoundsRun:          r.roundsRun,
		TotalCyclesCleared: r.totalCyclesCleared,
		LastRoundID:        r.lastRoundID,
		ObligationCount:    r.obligationCount,
		MemberCount:        r.memberCount,
	}
}

func (ob *Obligation) snapshot() ObligationSnapshot {
	return ObligationSnapshot{
		ID:                 ob.id,
		RingID:             ob.ringID,
		Debtor:             ob.debtor,
		Creditor:           ob.creditor,
		OriginalAmount:     ob.originalAmount,
		RemainingAmount:    ob.remainingAmount,
		CycleReducedAmount: ob.cycleReducedAmount,
		CashSettledAmount:  ob.cashSettledAmount,
		Memo:               ob.memo,
		Status:             ob.status,
		ProposedBy:         ob.proposedBy,
		CreatedHeight:      ob.createdHeight,
		SettledHeight:      ob.settledHeight,
	}
}

func (ev *ClearingEvent) snapshot() ClearingEventSnapshot {
	return ClearingEventSnapshot{
		RoundID:      ev.roundID,
		RingID:       ev.ringID,
		TriggeredBy:  ev.triggeredBy,
		BlockHeight:  ev.blockHeight,
		CyclesCount:  ev.cyclesCount,
		GrossCleared: ev.grossCleared,
		EdgesCleared: ev.edgesCleared,
		EdgesReduced: ev.edgesReduced,
		Conserved:    ev.conserved,
		NetDrift:     ev.netDrift,
		CycleSummary: ev.cycleSummary,
		EdgeIDsCSV:   ev.edgeIDsCSV,
	}
}
