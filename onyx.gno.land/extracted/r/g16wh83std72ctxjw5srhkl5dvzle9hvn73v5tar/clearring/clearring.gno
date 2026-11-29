package clearring

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/ringnet"
	"gno.land/p/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/ringsvg"
)

// CreateRing creates a new multilateral obligation clearing ring.
func CreateRing(cur realm, name string) uint64 {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("clearring: invalid caller address")
	}
	cleanName := validateText(name, maxRingNameLen, false, "ring name")

	nextRingID++
	id := nextRingID
	r := &ClearingRing{
		id:            id,
		name:          cleanName,
		creator:       caller,
		createdHeight: runtime.ChainHeight(),
		createdAt:     time.Now().Unix(),
	}
	rings.Set(keyU64(id), r)
	indexRingMember(r, caller)

	chain.Emit(
		"RingCreated",
		"ringID", strconv.FormatUint(id, 10),
		"creator", caller.String(),
		"name", cleanName,
	)
	return id
}

// RegisterMemberLabel lets a participant assign a human-readable label for
// themselves inside ringID (used in the directed SVG topology graph and tables).
// Strictly authenticates caller via cur.Previous().Address() (no spoofing).
func RegisterMemberLabel(cur realm, ringID uint64, label string) {
	r := mustRing(ringID)
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("clearring: invalid caller address")
	}
	cleanLabel := validateText(label, maxLabelLen, false, "member label")

	ringLabels.Set(ringAddrKey(r.id, caller), cleanLabel)
	indexRingMember(r, caller)

	chain.Emit(
		"MemberLabelRegistered",
		"ringID", strconv.FormatUint(r.id, 10),
		"member", caller.String(),
		"label", cleanLabel,
	)
}

// AcknowledgeDebt binds the caller (cur.Previous().Address()) directly as the
// debtor owing creditor amount ugnot inside ringID. Immediately enters "active"
// status because the debtor signed the commitment directly — zero forgery possible.
func AcknowledgeDebt(cur realm, ringID uint64, creditor address, amount int64, memo string) uint64 {
	debtor := cur.Previous().Address()
	return createActiveObligation(ringID, debtor, creditor, debtor, amount, memo, "")
}

// RegisterCrossRealmDebt is the composable cross-realm entrypoint allowing an
// external Gno realm (e.g. a DAO treasury or guild cooperative) to bind its own
// realm address (cur.Previous().Address()) as debtor owing creditor amount ugnot.
func RegisterCrossRealmDebt(cur realm, ringID uint64, creditor address, amount int64, memo string) uint64 {
	if !cur.Previous().IsCode() {
		panic("clearring: RegisterCrossRealmDebt must be called by a code realm via cross(cur)")
	}
	debtor := cur.Previous().Address()
	pkgPath := cur.Previous().PkgPath()

	// Auto-label the calling realm from its final package segment if unlabeled.
	r := mustRing(ringID)
	if getLabel(r.id, debtor) == "" && pkgPath != "" {
		shortPkg := pkgPath
		if idx := strings.LastIndex(pkgPath, "/"); idx >= 0 && idx+1 < len(pkgPath) {
			shortPkg = pkgPath[idx+1:]
		}
		if len(shortPkg) > maxLabelLen {
			shortPkg = shortPkg[:maxLabelLen]
		}
		ringLabels.Set(ringAddrKey(r.id, debtor), shortPkg)
	}

	return createActiveObligation(ringID, debtor, creditor, debtor, amount, memo, pkgPath)
}

func createActiveObligation(ringID uint64, debtor, creditor, proposedBy address, amount int64, memo, sourceRealm string) uint64 {
	r := mustRing(ringID)
	if !debtor.IsValid() || !creditor.IsValid() {
		panic("clearring: invalid debtor or creditor address")
	}
	if debtor == creditor {
		panic("clearring: debtor and creditor cannot be identical")
	}
	if amount <= 0 {
		panic("clearring: obligation amount must be positive")
	}
	cleanMemo := validateText(memo, maxMemoLen, true, "memo")

	// Check overflow before mutating state.
	nextRingGross := addChecked(r.totalGrossIssued, amount, "ring totalGrossIssued")
	nextProtoGross := addChecked(protocolGrossIssued, amount, "protocolGrossIssued")

	nextObligationID++
	id := nextObligationID
	ob := &Obligation{
		id:              id,
		ringID:          r.id,
		debtor:          debtor,
		creditor:        creditor,
		originalAmount:  amount,
		remainingAmount: amount,
		memo:            cleanMemo,
		status:          StatusActive,
		proposedBy:      proposedBy,
		createdHeight:   runtime.ChainHeight(),
	}

	obligations.Set(keyU64(id), ob)
	ringObligations.Set(pairKey(r.id, id), id)
	memberObligations.Set(addrPairKey(debtor, id), id)
	memberObligations.Set(addrPairKey(creditor, id), id)
	indexRingMember(r, debtor)
	indexRingMember(r, creditor)

	r.obligationCount++
	r.totalGrossIssued = nextRingGross
	protocolGrossIssued = nextProtoGross

	eventName := "DebtAcknowledged"
	if sourceRealm != "" {
		eventName = "CrossRealmDebtRegistered"
	}
	chain.Emit(
		eventName,
		"obligationID", strconv.FormatUint(id, 10),
		"ringID", strconv.FormatUint(r.id, 10),
		"debtor", debtor.String(),
		"creditor", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
		"sourceRealm", sourceRealm,
	)
	return id
}

// ProposeInvoice lets a creditor propose an obligation owed by debtor.
// Starts in "pending_debtor" status and NEVER enters the clearing graph until
// the exact debtor signs AcceptInvoice.
func ProposeInvoice(cur realm, ringID uint64, debtor address, amount int64, memo string) uint64 {
	r := mustRing(ringID)
	creditor := cur.Previous().Address()
	if !creditor.IsValid() || !debtor.IsValid() {
		panic("clearring: invalid debtor or creditor address")
	}
	if debtor == creditor {
		panic("clearring: debtor and creditor cannot be identical")
	}
	if amount <= 0 {
		panic("clearring: invoice amount must be positive")
	}
	cleanMemo := validateText(memo, maxMemoLen, true, "memo")

	nextObligationID++
	id := nextObligationID
	ob := &Obligation{
		id:              id,
		ringID:          r.id,
		debtor:          debtor,
		creditor:        creditor,
		originalAmount:  amount,
		remainingAmount: amount,
		memo:            cleanMemo,
		status:          StatusPendingDebtor,
		proposedBy:      creditor,
		createdHeight:   runtime.ChainHeight(),
	}

	obligations.Set(keyU64(id), ob)
	ringObligations.Set(pairKey(r.id, id), id)
	memberObligations.Set(addrPairKey(debtor, id), id)
	memberObligations.Set(addrPairKey(creditor, id), id)
	indexRingMember(r, debtor)
	indexRingMember(r, creditor)
	r.obligationCount++

	chain.Emit(
		"InvoiceProposed",
		"obligationID", strconv.FormatUint(id, 10),
		"ringID", strconv.FormatUint(r.id, 10),
		"debtor", debtor.String(),
		"creditor", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// AcceptInvoice promotes a "pending_debtor" invoice to "active".
// Strictly requires cur.Previous().Address() == obligation.debtor.
func AcceptInvoice(cur realm, obligationID uint64) {
	ob := mustObligation(obligationID)
	caller := cur.Previous().Address()
	if ob.status != StatusPendingDebtor {
		panic("clearring: obligation is not pending debtor acceptance")
	}
	if caller != ob.debtor {
		panic("clearring: only the named debtor can accept this invoice")
	}
	r := mustRing(ob.ringID)
	nextRingGross := addChecked(r.totalGrossIssued, ob.originalAmount, "ring totalGrossIssued")
	nextProtoGross := addChecked(protocolGrossIssued, ob.originalAmount, "protocolGrossIssued")

	ob.status = StatusActive
	r.totalGrossIssued = nextRingGross
	protocolGrossIssued = nextProtoGross

	chain.Emit(
		"InvoiceAccepted",
		"obligationID", strconv.FormatUint(ob.id, 10),
		"ringID", strconv.FormatUint(ob.ringID, 10),
		"debtor", ob.debtor.String(),
		"creditor", ob.creditor.String(),
		"amount", strconv.FormatInt(ob.originalAmount, 10),
	)
}

// CancelPendingInvoice allows either the creditor or debtor to cancel/reject
// a "pending_debtor" invoice before it becomes active.
func CancelPendingInvoice(cur realm, obligationID uint64) {
	ob := mustObligation(obligationID)
	caller := cur.Previous().Address()
	if ob.status != StatusPendingDebtor {
		panic("clearring: only pending_debtor invoices can be cancelled")
	}
	if caller != ob.debtor && caller != ob.creditor {
		panic("clearring: only debtor or creditor can cancel pending invoice")
	}

	ob.status = StatusCancelled
	ob.remainingAmount = 0
	ob.settledHeight = runtime.ChainHeight()

	chain.Emit(
		"InvoiceCancelled",
		"obligationID", strconv.FormatUint(ob.id, 10),
		"ringID", strconv.FormatUint(ob.ringID, 10),
		"by", caller.String(),
	)
}

// ClearCycles permissionlessly extracts all active obligations in ringID,
// cancels every elementary directed debt cycle atomically via p/ringnet with
// 0 ugnot cash liquidity, enforces exact per-participant net-position
// conservation (net_after[v] == net_before[v]), records a forensic proof event,
// and returns (cyclesCleared, grossAmountCleared).
func ClearCycles(cur realm, ringID uint64) (int, int64) {
	r := mustRing(ringID)
	caller := cur.Previous().Address()

	// Gather active obligations in deterministic AVL order.
	edges := make([]ringnet.Edge, 0, r.obligationCount)
	obList := make([]*Obligation, 0, r.obligationCount)
	ringObligations.Iterate(pairStart(r.id), pairEnd(r.id), func(_ string, val any) bool {
		oid, ok := val.(uint64)
		if !ok {
			return false
		}
		ob := getObligation(oid)
		if ob == nil || ob.status != StatusActive || ob.remainingAmount <= 0 {
			return false
		}
		obList = append(obList, ob)
		edges = append(edges, ringnet.Edge{
			ID:     ob.id,
			From:   ob.debtor.String(),
			To:     ob.creditor.String(),
			Amount: ob.remainingAmount,
			Memo:   ob.memo,
			Status: StatusActive,
		})
		return false
	})

	if len(edges) == 0 {
		return 0, 0
	}

	updated, res := ringnet.ClearAllCycles(edges, ringnet.DefaultMaxRounds, ringnet.DefaultMaxDepth)
	if !res.Conserved || res.MaxNetDrift != 0 {
		panic("clearring: net-position conservation proof failed")
	}
	if len(res.Cycles) == 0 || res.TotalGrossCleared <= 0 {
		return 0, 0
	}

	// Pre-check aggregate counters for overflow before committing mutations.
	nextRingCleared := addChecked(r.totalCycleCleared, res.TotalGrossCleared, "ring totalCycleCleared")
	nextProtoCleared := addChecked(protocolCycleCleared, res.TotalGrossCleared, "protocolCycleCleared")

	height := runtime.ChainHeight()
	for i, ob := range obList {
		newAmt := updated[i].Amount
		if newAmt < ob.remainingAmount {
			delta := ob.remainingAmount - newAmt
			ob.remainingAmount = newAmt
			ob.cycleReducedAmount += delta
			if ob.remainingAmount == 0 {
				ob.status = StatusCleared
				ob.settledHeight = height
			}
		}
	}

	// Build concise human-readable cycle summary & highlighted edge ID CSV.
	summary, edgeCSV := formatCyclesProof(r.id, res.Cycles)

	nextRoundID++
	roundID := nextRoundID
	ev := &ClearingEvent{
		roundID:      roundID,
		ringID:       r.id,
		triggeredBy:  caller,
		blockHeight:  height,
		cyclesCount:  len(res.Cycles),
		grossCleared: res.TotalGrossCleared,
		edgesCleared: res.EdgesFullyCleared,
		edgesReduced: res.EdgesPartiallyReduced,
		conserved:    res.Conserved,
		netDrift:     res.MaxNetDrift,
		cycleSummary: summary,
		edgeIDsCSV:   edgeCSV,
	}
	clearingHistory.Set(keyU64(roundID), ev)
	ringEvents.Set(pairKey(r.id, roundID), roundID)

	r.totalCycleCleared = nextRingCleared
	r.roundsRun++
	r.totalCyclesCleared += len(res.Cycles)
	r.lastRoundID = roundID

	protocolCycleCleared = nextProtoCleared
	protocolCyclesCount += len(res.Cycles)
	protocolRoundsRun++

	chain.Emit(
		"CyclesCleared",
		"roundID", strconv.FormatUint(roundID, 10),
		"ringID", strconv.FormatUint(r.id, 10),
		"triggeredBy", caller.String(),
		"cycles", strconv.Itoa(len(res.Cycles)),
		"grossCleared", strconv.FormatInt(res.TotalGrossCleared, 10),
		"edgesFullyCleared", strconv.Itoa(res.EdgesFullyCleared),
		"conserved", "true",
	)
	return len(res.Cycles), res.TotalGrossCleared
}

func formatCyclesProof(ringID uint64, cycles []ringnet.CycleMatch) (string, string) {
	var sb strings.Builder
	seenEdge := make(map[uint64]bool)
	edgeIDs := make([]string, 0)

	for ci, cm := range cycles {
		if ci > 0 {
			sb.WriteString(" ; ")
		}
		sb.WriteString("C" + strconv.Itoa(ci+1) + ": ")
		for ni, nodeAddr := range cm.Nodes {
			if ni > 0 {
				sb.WriteString("->")
			}
			lbl := getLabel(ringID, address(nodeAddr))
			if lbl == "" {
				lbl = ringsvg.ShortAddr(nodeAddr)
			}
			sb.WriteString(lbl)
		}
		sb.WriteString(" (" + ringsvg.FormatUGNOT(cm.Bottleneck) + " x " + strconv.Itoa(len(cm.EdgeIDs)) + " = " + ringsvg.FormatUGNOT(cm.GrossCleared) + ")")
		for _, eid := range cm.EdgeIDs {
			if !seenEdge[eid] {
				seenEdge[eid] = true
				edgeIDs = append(edgeIDs, strconv.FormatUint(eid, 10))
			}
		}
	}

	summary := sb.String()
	if len(summary) > maxSummaryLen {
		summary = summary[:maxSummaryLen-3] + "..."
	}
	return summary, strings.Join(edgeIDs, ",")
}

// SettleObligation lets the debtor settle an active residual obligation in ugnot
// via direct EOA MsgCall. Supports both full settlement (with exact overpayment
// refund back to debtor) and partial cash settlement. Enforces IsUserCall() per
// Gno interrealm v2 payment-guard rules and Checks-Effects-Interactions before
// forwarding coins; zero ugnot ever remains trapped in the realm.
func SettleObligation(cur realm, obligationID uint64) (int64, int64) {
	if !cur.Previous().IsUserCall() {
		panic("clearring: SettleObligation requires direct EOA MsgCall")
	}
	ob := mustObligation(obligationID)
	caller := cur.Previous().Address()
	if caller != ob.debtor {
		panic("clearring: only debtor can settle this obligation")
	}
	if ob.status != StatusActive || ob.remainingAmount <= 0 {
		panic("clearring: obligation is not active")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("clearring: send strictly positive ugnot to settle obligation")
	}
	sentAmt := sent[0].Amount

	r := mustRing(ob.ringID)
	var pay int64
	var refund int64
	full := false
	if sentAmt >= ob.remainingAmount {
		pay = ob.remainingAmount
		refund = sentAmt - pay
		full = true
	} else {
		pay = sentAmt
		refund = 0
	}

	// Overflow checks before state mutations.
	nextRingCash := addChecked(r.totalCashSettled, pay, "ring totalCashSettled")
	nextProtoCash := addChecked(protocolCashSettled, pay, "protocolCashSettled")

	// Effects before external coin transfers (CEI).
	ob.remainingAmount -= pay
	ob.cashSettledAmount += pay
	r.totalCashSettled = nextRingCash
	protocolCashSettled = nextProtoCash

	eventName := "ObligationPartiallySettled"
	if full {
		ob.status = StatusSettled
		ob.settledHeight = runtime.ChainHeight()
		eventName = "ObligationSettled"
	}

	chain.Emit(
		eventName,
		"obligationID", strconv.FormatUint(ob.id, 10),
		"ringID", strconv.FormatUint(ob.ringID, 10),
		"debtor", ob.debtor.String(),
		"creditor", ob.creditor.String(),
		"paid", strconv.FormatInt(pay, 10),
		"refunded", strconv.FormatInt(refund, 10),
		"remaining", strconv.FormatInt(ob.remainingAmount, 10),
	)

	// Interactions: immediately forward payment to creditor and refund excess to debtor.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), ob.creditor, chain.Coins{chain.NewCoin("ugnot", pay)})
	if refund > 0 {
		b.SendCoins(cur.Address(), ob.debtor, chain.Coins{chain.NewCoin("ugnot", refund)})
	}

	return pay, refund
}

// GetRing returns an immutable value snapshot of a ClearingRing.
func GetRing(ringID uint64) RingSnapshot {
	return mustRing(ringID).snapshot()
}

// GetObligation returns an immutable value snapshot of an Obligation.
func GetObligation(obligationID uint64) ObligationSnapshot {
	return mustObligation(obligationID).snapshot()
}

// GetClearingEvent returns an immutable value snapshot of a ClearingEvent.
func GetClearingEvent(roundID uint64) ClearingEventSnapshot {
	ev := getClearingEvent(roundID)
	if ev == nil {
		panic("clearring: clearing event not found")
	}
	return ev.snapshot()
}

// GetMemberLabel returns the display label registered by member in ringID (or "").
func GetMemberLabel(ringID uint64, member address) string {
	return getLabel(ringID, member)
}

// GetRingMemberBalances computes deterministic per-member active payables,
// active receivables, net positions, and cycle-cleared savings for ringID.
func GetRingMemberBalances(ringID uint64) []MemberBalanceSnapshot {
	r := mustRing(ringID)
	balances := make(map[string]*MemberBalanceSnapshot)
	orderedAddrs := make([]address, 0, r.memberCount)

	ringMembers.Iterate(ringAddrStart(r.id), ringAddrEnd(r.id), func(key string, _ any) bool {
		prefix := ringAddrStart(r.id)
		if !strings.HasPrefix(key, prefix) {
			return false
		}
		addr := address(key[len(prefix):])
		orderedAddrs = append(orderedAddrs, addr)
		balances[addr.String()] = &MemberBalanceSnapshot{
			Address: addr,
			Label:   getLabel(r.id, addr),
		}
		return false
	})

	ringObligations.Iterate(pairStart(r.id), pairEnd(r.id), func(_ string, val any) bool {
		oid, ok := val.(uint64)
		if !ok {
			return false
		}
		ob := getObligation(oid)
		if ob == nil {
			return false
		}
		dBal := balances[ob.debtor.String()]
		cBal := balances[ob.creditor.String()]
		if ob.cycleReducedAmount > 0 {
			if dBal != nil {
				dBal.CycleClearedVol += ob.cycleReducedAmount
			}
			if cBal != nil {
				cBal.CycleClearedVol += ob.cycleReducedAmount
			}
		}
		if ob.status == StatusActive && ob.remainingAmount > 0 {
			if dBal != nil {
				dBal.GrossPayable += ob.remainingAmount
				dBal.NetPosition -= ob.remainingAmount
				dBal.ActiveCount++
			}
			if cBal != nil {
				cBal.GrossReceivable += ob.remainingAmount
				cBal.NetPosition += ob.remainingAmount
				cBal.ActiveCount++
			}
		}
		return false
	})

	out := make([]MemberBalanceSnapshot, 0, len(orderedAddrs))
	for _, addr := range orderedAddrs {
		if b := balances[addr.String()]; b != nil {
			out = append(out, *b)
		}
	}
	return out
}

// GetProtocolStats returns aggregate clearinghouse statistics as a pure value copy.
func GetProtocolStats() ProtocolStatsSnapshot {
	st := ringnet.ComputeStats(protocolGrossIssued, protocolCycleCleared, protocolCashSettled)
	return ProtocolStatsSnapshot{
		RingCount:          rings.Size(),
		ObligationCount:    obligations.Size(),
		ClearingEventCount: clearingHistory.Size(),
		TotalGrossIssued:   protocolGrossIssued,
		TotalCycleCleared:  protocolCycleCleared,
		TotalCashSettled:   protocolCashSettled,
		OpenResidual:       st.OpenResidual,
		LiquiditySavedBps:  st.ClearRatioOfGrossBps,
		TotalCyclesCleared: protocolCyclesCount,
		TotalRoundsRun:     protocolRoundsRun,
	}
}

// RingCount returns total clearing rings created.
func RingCount() int {
	return rings.Size()
}

// ObligationCount returns total obligations created.
func ObligationCount() int {
	return obligations.Size()
}

// ClearingEventCount returns total clearing rounds executed.
func ClearingEventCount() int {
	return clearingHistory.Size()
}
