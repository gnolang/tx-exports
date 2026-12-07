package clearnet

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"

	"gno.land/p/g13kltjlpfaksr9d9z3ce87ls0as3exmltqm66u9/cleargraph"
	"gno.land/p/nt/ufmt/v0"
)

// CreateCircle registers a new isolated clearing circle.
func CreateCircle(cur realm, id string, name string, description string) {
	id = strings.TrimSpace(strings.ToLower(id))
	requireValidSlug(id)
	if circles.Has(id) {
		panic("clearnet: circle already exists: " + id)
	}

	name = sanitizeText(name, 64)
	if name == "" {
		panic("clearnet: circle name is required")
	}
	description = sanitizeText(description, 240)
	caller := cur.Previous().Address()

	circles.Set(id, &Circle{
		ID:            id,
		Name:          name,
		Description:   description,
		Creator:       caller,
		CreatedHeight: runtime.ChainHeight(),
	})

	chain.Emit(
		"CircleCreated",
		"circle", id,
		"creator", caller.String(),
		"name", name,
	)
}

// ProposeIOU creates an obligation where the caller is the Debtor owing `creditor`
// `amount` ugnot. It enters PENDING_CREDITOR until the creditor confirms.
func ProposeIOU(cur realm, circleID string, creditor address, amount int64, memo string) uint64 {
	caller := cur.Previous().Address()
	return createObligation(circleID, caller, creditor, amount, memo, StatusPendingCreditor, caller)
}

// RequestIOU creates an obligation where the caller is the Creditor requesting
// `debtor` to acknowledge owing `amount` ugnot. It enters PENDING_DEBTOR until
// the debtor confirms.
func RequestIOU(cur realm, circleID string, debtor address, amount int64, memo string) uint64 {
	caller := cur.Previous().Address()
	return createObligation(circleID, debtor, caller, amount, memo, StatusPendingDebtor, caller)
}

func createObligation(
	circleID string,
	debtor address,
	creditor address,
	amount int64,
	memo string,
	initialStatus string,
	proposer address,
) uint64 {
	circle := mustGetCircle(circleID)
	if !debtor.IsValid() || !creditor.IsValid() {
		panic("clearnet: invalid debtor or creditor address")
	}
	if debtor == creditor {
		panic("clearnet: debtor and creditor must differ")
	}
	if amount <= 0 {
		panic("clearnet: amount must be positive")
	}

	cleanMemo := sanitizeText(memo, 120)
	height := runtime.ChainHeight()

	nextIOUID++
	id := nextIOUID

	action := "Proposed by debtor"
	if initialStatus == StatusPendingDebtor {
		action = "Requested by creditor"
	}

	iou := &Obligation{
		ID:              id,
		CircleID:        circle.ID,
		Debtor:          debtor,
		Creditor:        creditor,
		OriginalAmount:  amount,
		RemainingAmount: amount,
		Memo:            cleanMemo,
		Status:          initialStatus,
		ProposedBy:      proposer,
		CreatedHeight:   height,
		UpdatedHeight:   height,
		History: []string{
			ufmt.Sprintf("h=%d: %s (%s) for %s", height, action, shortAddr(proposer), formatUgnot(amount)),
		},
	}

	obligations.Set(padUint64(id), iou)
	circle.IOUIDs = append(circle.IOUIDs, id)
	indexAccountIOU(debtor, id)
	indexAccountIOU(creditor, id)

	chain.Emit(
		"IOUCreated",
		"id", strconv.FormatUint(id, 10),
		"circle", circle.ID,
		"debtor", debtor.String(),
		"creditor", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
		"status", initialStatus,
	)
	return id
}

// ConfirmIOU activates a pending obligation. Only the designated counterparty
// (creditor for PENDING_CREDITOR, debtor for PENDING_DEBTOR) may confirm.
func ConfirmIOU(cur realm, iouID uint64) {
	caller := cur.Previous().Address()
	iou := mustGetObligation(iouID)

	switch iou.Status {
	case StatusPendingCreditor:
		if caller != iou.Creditor {
			panic("clearnet: only creditor can confirm this proposed IOU")
		}
	case StatusPendingDebtor:
		if caller != iou.Debtor {
			panic("clearnet: only debtor can confirm this requested IOU")
		}
	default:
		panic("clearnet: obligation is not pending confirmation")
	}

	height := runtime.ChainHeight()
	iou.Status = StatusActive
	iou.UpdatedHeight = height
	iou.History = append(iou.History, ufmt.Sprintf("h=%d: Confirmed by %s (ACTIVE)", height, shortAddr(caller)))

	circle := mustGetCircle(iou.CircleID)
	circle.ActiveIOUCount++

	chain.Emit(
		"IOUConfirmed",
		"id", strconv.FormatUint(iou.ID, 10),
		"circle", iou.CircleID,
		"confirmed_by", caller.String(),
	)
}

// CancelIOU cancels a pending (not yet active) obligation. Either party may cancel.
func CancelIOU(cur realm, iouID uint64) {
	caller := cur.Previous().Address()
	iou := mustGetObligation(iouID)

	if iou.Status != StatusPendingCreditor && iou.Status != StatusPendingDebtor {
		panic("clearnet: only pending obligations can be cancelled")
	}
	if caller != iou.Debtor && caller != iou.Creditor {
		panic("clearnet: only debtor or creditor can cancel")
	}

	height := runtime.ChainHeight()
	iou.Status = StatusCancelled
	iou.RemainingAmount = 0
	iou.UpdatedHeight = height
	iou.History = append(iou.History, ufmt.Sprintf("h=%d: Cancelled by %s", height, shortAddr(caller)))

	chain.Emit(
		"IOUCancelled",
		"id", strconv.FormatUint(iou.ID, 10),
		"circle", iou.CircleID,
		"cancelled_by", caller.String(),
	)
}

// ForgiveIOU allows the creditor to forgive part or all (amount == 0) of an active IOU.
func ForgiveIOU(cur realm, iouID uint64, amount int64) {
	caller := cur.Previous().Address()
	iou := mustGetObligation(iouID)

	if iou.Status != StatusActive {
		panic("clearnet: only active obligations can be forgiven")
	}
	if caller != iou.Creditor {
		panic("clearnet: only creditor can forgive an obligation")
	}

	forgiveAmt := amount
	if forgiveAmt == 0 {
		forgiveAmt = iou.RemainingAmount
	}
	if forgiveAmt <= 0 || forgiveAmt > iou.RemainingAmount {
		panic("clearnet: invalid forgiveness amount")
	}

	height := runtime.ChainHeight()
	iou.RemainingAmount -= forgiveAmt
	iou.UpdatedHeight = height

	circle := mustGetCircle(iou.CircleID)
	circle.TotalForgiven = mustAddInt64(circle.TotalForgiven, forgiveAmt)
	totalForgiven = mustAddInt64(totalForgiven, forgiveAmt)

	if iou.RemainingAmount == 0 {
		iou.Status = StatusForgiven
		circle.ActiveIOUCount--
		iou.History = append(iou.History, ufmt.Sprintf("h=%d: Forgiven %s by creditor (closed)", height, formatUgnot(forgiveAmt)))
	} else {
		iou.History = append(iou.History, ufmt.Sprintf("h=%d: Partially forgiven %s by creditor (%s left)", height, formatUgnot(forgiveAmt), formatUgnot(iou.RemainingAmount)))
	}

	chain.Emit(
		"IOUForgiven",
		"id", strconv.FormatUint(iou.ID, 10),
		"circle", iou.CircleID,
		"amount", strconv.FormatInt(forgiveAmt, 10),
		"remaining", strconv.FormatInt(iou.RemainingAmount, 10),
	)
}

// ClearCircle permissionlessly discovers and atomically clears up to `maxCycles`
// multilateral debt cycles in `circleID` using cleargraph, verifying exact
// net-position conservation before committing. Returns total ugnot liquidity saved.
func ClearCircle(cur realm, circleID string, maxCycles int) int64 {
	circle := mustGetCircle(circleID)
	keeper := cur.Previous().Address()

	g := buildCircleGraph(circle)
	beforeNet, err := g.AllNetPositions()
	if err != nil {
		panic("clearnet: failed to compute pre-clearing net positions: " + err.Error())
	}

	report, err := g.ClearGreedy(maxCycles, cleargraph.DefaultMaxDepth)
	if err != nil {
		panic("clearnet: clearing failed: " + err.Error())
	}
	if len(report.Steps) == 0 {
		return 0
	}

	height := runtime.ChainHeight()

	for _, step := range report.Steps {
		nextReceiptID++
		rid := nextReceiptID
		touched := make([]uint64, 0, len(step.Nodes))
		nodeAddrs := make([]address, len(step.Nodes))

		k := len(step.Nodes)
		for i := 0; i < k; i++ {
			u := address(step.Nodes[i])
			v := address(step.Nodes[(i+1)%k])
			nodeAddrs[i] = u

			hopTouched := debitHopFIFO(circle, u, v, step.Bottleneck, rid, k, height)
			touched = append(touched, hopTouched...)
			addAccountSaved(u, step.Bottleneck)
		}

		rcpt := &ClearingReceipt{
			ID:                 rid,
			CircleID:           circle.ID,
			Keeper:             keeper,
			BlockHeight:        height,
			Nodes:              nodeAddrs,
			Bottleneck:         step.Bottleneck,
			LiquiditySaved:     step.LiquiditySaved,
			ObligationsTouched: touched,
		}
		receipts.Set(padUint64(rid), rcpt)

		circle.ClearedCycles++
		circle.TotalLiquiditySaved = mustAddInt64(circle.TotalLiquiditySaved, step.LiquiditySaved)
		totalCyclesCleared++
		totalLiquiditySaved = mustAddInt64(totalLiquiditySaved, step.LiquiditySaved)

		chain.Emit(
			"CycleCleared",
			"receipt_id", strconv.FormatUint(rid, 10),
			"circle", circle.ID,
			"keeper", keeper.String(),
			"cycle_len", strconv.Itoa(k),
			"bottleneck", strconv.FormatInt(step.Bottleneck, 10),
			"liquidity_saved", strconv.FormatInt(step.LiquiditySaved, 10),
		)
	}

	// On-chain defense-in-depth invariant check: every participant's net
	// position across all active obligations MUST remain strictly identical.
	afterGraph := buildCircleGraph(circle)
	afterNet, err := afterGraph.AllNetPositions()
	if err != nil {
		panic("clearnet: failed to compute post-clearing net positions: " + err.Error())
	}
	if !cleargraph.VerifyConservation(beforeNet, afterNet) {
		panic("clearnet: critical invariant violation — net positions changed during clearing")
	}

	return report.TotalLiquiditySaved
}

// debitHopFIFO deterministically debits `amount` from active obligations
// (u -> v) in ascending IOU ID order.
func debitHopFIFO(
	circle *Circle,
	debtor address,
	creditor address,
	amount int64,
	receiptID uint64,
	cycleLen int,
	height int64,
) []uint64 {
	remToDebit := amount
	var touched []uint64

	for _, id := range circle.IOUIDs {
		if remToDebit == 0 {
			break
		}
		iou, ok := getObligationInternal(id)
		if !ok || iou.Status != StatusActive {
			continue
		}
		if iou.Debtor != debtor || iou.Creditor != creditor || iou.RemainingAmount <= 0 {
			continue
		}

		take := remToDebit
		if iou.RemainingAmount < take {
			take = iou.RemainingAmount
		}

		iou.RemainingAmount -= take
		iou.UpdatedHeight = height
		remToDebit -= take
		touched = append(touched, iou.ID)

		if iou.RemainingAmount == 0 {
			iou.Status = StatusCleared
			circle.ActiveIOUCount--
			iou.History = append(iou.History, ufmt.Sprintf(
				"h=%d: Cleared %s in Receipt #%d (%d-party cycle, fully cleared)",
				height, formatUgnot(take), receiptID, cycleLen,
			))
		} else {
			iou.History = append(iou.History, ufmt.Sprintf(
				"h=%d: Cleared %s in Receipt #%d (%d-party cycle, %s left)",
				height, formatUgnot(take), receiptID, cycleLen, formatUgnot(iou.RemainingAmount),
			))
		}
	}

	if remToDebit != 0 {
		panic("clearnet: internal mismatch debiting cycle hop")
	}
	return touched
}

// SettleIOU pays down an active obligation using native ugnot attached to a
// direct user transaction (`gnokey maketx call -send ...ugnot`).
// Any overpayment above RemainingAmount is immediately refunded to the caller,
// ensuring zero coins ever remain trapped in the realm.
func SettleIOU(cur realm, iouID uint64) {
	// Gno 1.0 security guard: unsafe.OriginSend() reflects actual funds received
	// by this realm only when invoked via direct EOA MsgCall (not maketx run or
	// intermediate code realms). Paired with BankerTypeOriginSend below.
	if !cur.Previous().IsUserCall() {
		panic("clearnet: SettleIOU requires direct user call (maketx call)")
	}

	caller := cur.Previous().Address()
	iou := mustGetObligation(iouID)
	if iou.Status != StatusActive || iou.RemainingAmount <= 0 {
		panic("clearnet: obligation is not active")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("clearnet: attach strictly positive ugnot to SettleIOU")
	}

	sentAmt := sent[0].Amount
	pay := sentAmt
	if pay > iou.RemainingAmount {
		pay = iou.RemainingAmount
	}
	change := sentAmt - pay

	b := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	realmAddr := cur.Address()
	b.SendCoins(realmAddr, iou.Creditor, chain.NewCoins(chain.NewCoin("ugnot", pay)))
	if change > 0 {
		b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin("ugnot", change)))
	}

	height := runtime.ChainHeight()
	iou.RemainingAmount -= pay
	iou.UpdatedHeight = height

	circle := mustGetCircle(iou.CircleID)
	circle.TotalSettledGNOT = mustAddInt64(circle.TotalSettledGNOT, pay)
	totalSettledGNOT = mustAddInt64(totalSettledGNOT, pay)

	if iou.RemainingAmount == 0 {
		iou.Status = StatusSettled
		circle.ActiveIOUCount--
		iou.History = append(iou.History, ufmt.Sprintf(
			"h=%d: Settled %s in native GNOT by %s (fully settled)",
			height, formatUgnot(pay), shortAddr(caller),
		))
	} else {
		iou.History = append(iou.History, ufmt.Sprintf(
			"h=%d: Partially settled %s in native GNOT by %s (%s left)",
			height, formatUgnot(pay), shortAddr(caller), formatUgnot(iou.RemainingAmount),
		))
	}

	chain.Emit(
		"IOUSettled",
		"id", strconv.FormatUint(iou.ID, 10),
		"circle", iou.CircleID,
		"payer", caller.String(),
		"creditor", iou.Creditor.String(),
		"paid", strconv.FormatInt(pay, 10),
		"refunded", strconv.FormatInt(change, 10),
		"remaining", strconv.FormatInt(iou.RemainingAmount, 10),
	)
}

// --- Read-only query helpers (for composability & testing) ---

func buildCircleGraph(circle *Circle) *cleargraph.Graph {
	g := cleargraph.New()
	for _, id := range circle.IOUIDs {
		iou, ok := getObligationInternal(id)
		if !ok || iou.Status != StatusActive || iou.RemainingAmount <= 0 {
			continue
		}
		if err := g.AddEdge(iou.Debtor.String(), iou.Creditor.String(), iou.RemainingAmount); err != nil {
			panic("clearnet: graph build error: " + err.Error())
		}
	}
	return g
}

// PreviewBestCycle returns the highest-impact cycle currently clearable in `circleID`.
func PreviewBestCycle(circleID string) (*cleargraph.Cycle, bool) {
	circle, ok := getCircle(circleID)
	if !ok {
		return nil, false
	}
	g := buildCircleGraph(circle)
	return g.FindBestCycle(cleargraph.DefaultMaxDepth)
}

// GetObligation returns a defensive copy of an obligation by ID, or nil if absent.
func GetObligation(iouID uint64) *Obligation {
	o, ok := getObligationInternal(iouID)
	if !ok {
		return nil
	}
	return o.clone()
}

// GetCircleStats returns live metrics for a clearing circle.
func GetCircleStats(circleID string) CircleStats {
	circle := mustGetCircle(circleID)
	var gross int64
	pending := 0
	active := 0
	for _, id := range circle.IOUIDs {
		iou, ok := getObligationInternal(id)
		if !ok {
			continue
		}
		switch iou.Status {
		case StatusActive:
			active++
			gross = mustAddInt64(gross, iou.RemainingAmount)
		case StatusPendingCreditor, StatusPendingDebtor:
			pending++
		}
	}
	return CircleStats{
		ID:                  circle.ID,
		Name:                circle.Name,
		Description:         circle.Description,
		ActiveIOUs:          active,
		PendingIOUs:         pending,
		ActiveGrossDebt:     gross,
		ClearedCycles:       circle.ClearedCycles,
		TotalLiquiditySaved: circle.TotalLiquiditySaved,
		TotalSettledGNOT:    circle.TotalSettledGNOT,
		TotalForgiven:       circle.TotalForgiven,
	}
}

// GetAccountSummary computes a participant's live balance sheet across all circles.
func GetAccountSummary(addr address) AccountSummary {
	sum := AccountSummary{
		Address:        addr,
		LiquiditySaved: getAccountSaved(addr),
	}
	v := accountIOUs.Get(addr.String())
	if v == nil {
		return sum
	}
	ids := v.([]uint64)
	for _, id := range ids {
		iou, ok := getObligationInternal(id)
		if !ok {
			continue
		}
		switch iou.Status {
		case StatusActive:
			sum.ActiveCount++
			if iou.Creditor == addr {
				sum.TotalOwedTo = mustAddInt64(sum.TotalOwedTo, iou.RemainingAmount)
			}
			if iou.Debtor == addr {
				sum.TotalOwes = mustAddInt64(sum.TotalOwes, iou.RemainingAmount)
			}
		case StatusPendingCreditor, StatusPendingDebtor:
			sum.PendingCount++
		}
	}
	sum.NetPosition = sum.TotalOwedTo - sum.TotalOwes
	return sum
}

func requireValidSlug(id string) {
	if len(id) < 2 || len(id) > 32 {
		panic("clearnet: circle id must be 2..32 chars")
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		isLower := c >= 'a' && c <= 'z'
		isDigit := c >= '0' && c <= '9'
		isDash := c == '-'
		if !isLower && !isDigit && !isDash {
			panic("clearnet: circle id may only contain [a-z0-9-]")
		}
		if (i == 0 || i == len(id)-1) && isDash {
			panic("clearnet: circle id cannot start or end with '-'")
		}
	}
}

func sanitizeText(s string, maxLen int) string {
	s = strings.TrimSpace(s)
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	if len(s) > maxLen {
		s = s[:maxLen]
	}
	return strings.TrimSpace(s)
}

func mustAddInt64(a, b int64) int64 {
	if b > 0 && math.MaxInt64-a < b {
		panic("clearnet: int64 overflow")
	}
	return a + b
}
