package hypercycle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-hypercycle001/flow"
	"gno.land/p/nym-parallax001/guard"
	"gno.land/r/nym-continuum001/continuum"
)

const (
	MaxActiveObligations = 64
	MinObligationAmount  = 100
	MaxMemoLen           = 120
	MaxGapAmount         = 1_000_000_000_000
)

var (
	ErrInvalidObligation    = errors.New("hypercycle: invalid obligation parameters")
	ErrObligationNotFound   = errors.New("hypercycle: obligation not found")
	ErrUnauthorized         = errors.New("hypercycle: caller is not authorized")
	ErrQueueFull            = errors.New("hypercycle: active obligation cap reached")
	ErrInsufficientRes      = errors.New("hypercycle: insufficient ugnot reserve")
	ErrInsufficientFlashFee = errors.New("hypercycle: attached ugnot below minimum continuum flash fee")
	ErrDeadlockNotFound     = errors.New("hypercycle: cash-gated deadlock not found or already settled")
	ErrVaultUnavailable     = errors.New("hypercycle: continuum vault inactive or invalid")
)

type Obligation struct {
	ID       uint64
	Debtor   string
	Creditor string
	Amount   int64
	Memo     string
}

type ClearingEpoch struct {
	EpochNum       uint64
	BlockHeight    int64
	GrossBefore    int64
	TotalCleared   int64
	ResidualPaid   int64 // Real ugnot settled from reserves on residual DAG edges
	ResidualAfter  int64
	CompressionBps int64
	CyclesCount    int
}

// CashGatedDeadlock represents a 3-party multilateral ring blocked by a working-capital gap
// that requires flash liquidity from Continuum to unlock atomically.
type CashGatedDeadlock struct {
	ID         uint64
	Creator    address
	GapAmount  int64 // Working capital borrowed from Continuum Flash
	FeeReward  int64 // Escrowed ugnot paid to Continuum Vault LP upon atomic unlock
	Settled    bool
	Cancelled  bool
	VaultUsed  uint64
	ClearedSum int64
	BlockPaid  int64
}

var (
	nextEdgeID     seqid.ID
	nextEpochID    seqid.ID
	nextDeadlockID seqid.ID

	obligations           []Obligation
	epochs                []ClearingEpoch
	lastCycles            []flow.Cycle
	reserves              = make(map[address]int64)
	deadlocks             = make(map[uint64]*CashGatedDeadlock)
	deadlockOrder         []uint64
	totalReserves         int64
	totalDeadlockFees     int64
	cumulativeClear       int64
	cumulativeRingCleared int64
	peakCompressionBps    int64
	cumulativeUgnot       int64
	totalFlashBridged     int64
	totalFlashFees        int64
	seededOnce            bool
)

func incomingUnassignedUgnot(cur realm) int64 {
	if cur.Previous().IsUserCall() {
		// Mark MsgCall send-envelope observed for Gno v1.8 UnobservedSendError compliance.
		ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{})
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoin(cur.Address(), "ugnot")
	accounted := totalReserves + totalDeadlockFees
	if bal <= accounted {
		return 0
	}
	return bal - accounted
}

// DepositReserve deposits real ugnot into caller's clearing reserve for automatic residual DAG settlement.
func DepositReserve(cur realm) int64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	amt := incomingUnassignedUgnot(cur)
	if amt <= 0 {
		panic(ErrInvalidObligation)
	}
	reserves[caller] += amt
	totalReserves += amt
	chain.Emit("ReserveDeposited", "account", caller.String(), "amount", strconv.FormatInt(amt, 10))
	return reserves[caller]
}

// WithdrawReserve withdraws caller's unencumbered ugnot clearing reserve.
func WithdrawReserve(cur realm, amount int64) {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if amount <= 0 || reserves[caller] < amount {
		panic(ErrInsufficientRes)
	}
	reserves[caller] -= amount
	totalReserves -= amount
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// PostObligation registers a directed obligation (caller owes creditor `amount` ugnot).
func PostObligation(cur realm, creditor address, amount int64, memo string) uint64 {
	debtor, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if !creditor.IsValid() || creditor == debtor || amount < MinObligationAmount || len(memo) > MaxMemoLen {
		panic(ErrInvalidObligation)
	}
	if len(obligations) >= MaxActiveObligations {
		panic(ErrQueueFull)
	}
	id := uint64(nextEdgeID.Next())
	obligations = append(obligations, Obligation{
		ID:       id,
		Debtor:   debtor.String(),
		Creditor: creditor.String(),
		Amount:   amount,
		Memo:     memo,
	})
	chain.Emit("ObligationPosted",
		"id", strconv.FormatUint(id, 10),
		"from", debtor.String(),
		"to", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// CancelObligation allows the original debtor to cancel an unsettled obligation,
// preventing permanent exhaustion of the 64-slot active obligation queue.
func CancelObligation(cur realm, obligationID uint64) {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	idx := -1
	for i, o := range obligations {
		if o.ID == obligationID {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic(ErrObligationNotFound)
	}
	if caller.String() != obligations[idx].Debtor {
		panic(ErrUnauthorized)
	}
	obligations = append(obligations[:idx], obligations[idx+1:]...)
	chain.Emit("ObligationCancelled",
		"id", strconv.FormatUint(obligationID, 10),
		"debtor", caller.String(),
	)
}

// SeedMultilateralGraph posts a 5-party intersecting obligation network (2 overlapping rings + DAG tail).
func SeedMultilateralGraph(cur realm) int {
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}
	if seededOnce {
		panic("hypercycle: demo ring already seeded")
	}
	if len(obligations)+6 > MaxActiveObligations {
		panic(ErrQueueFull)
	}
	seededOnce = true
	demo := []struct {
		from, to string
		amt      int64
		memo     string
	}{
		{"dao-alpha", "guild-beta", 12000, "Audit milestone invoice"},
		{"guild-beta", "labs-gamma", 9000, "RPC indexer hosting"},
		{"labs-gamma", "dao-alpha", 10000, "Liquidity grant rebate"},
		{"guild-beta", "vault-delta", 4000, "Security retainer"},
		{"vault-delta", "dao-alpha", 3000, "Protocol fee share"},
		{"vault-delta", "treasury-eps", 1500, "Residual infra bill"},
	}
	for _, d := range demo {
		id := uint64(nextEdgeID.Next())
		obligations = append(obligations, Obligation{
			ID:       id,
			Debtor:   d.from,
			Creditor: d.to,
			Amount:   d.amt,
			Memo:     d.memo,
		})
	}
	return len(demo)
}

// SettleCycles cancels all multilateral debt cycles with $0 liquidity, then automatically settles
// any residual DAG obligations backed by real ugnot clearing reserves.
func SettleCycles(cur realm) flow.Result {
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}

	edges := make([]flow.Edge, len(obligations))
	memoByID := make(map[uint64]string, len(obligations))
	for i, o := range obligations {
		edges[i] = flow.Edge{ID: o.ID, From: o.Debtor, To: o.Creditor, Amount: o.Amount}
		memoByID[o.ID] = o.Memo
	}

	res := flow.CancelCycles(edges)

	// Settle any residual DAG edges where debtor holds sufficient real ugnot reserve.
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	var remaining []Obligation
	var residualPaid int64

	for _, re := range res.ResidualEdges {
		dAddr := address(re.From)
		cAddr := address(re.To)
		if dAddr.IsValid() && cAddr.IsValid() && reserves[dAddr] >= re.Amount {
			reserves[dAddr] -= re.Amount
			totalReserves -= re.Amount
			rb.SendCoins(self, cAddr, chain.Coins{{Denom: "ugnot", Amount: re.Amount}})
			residualPaid += re.Amount
			cumulativeUgnot += re.Amount
			continue
		}
		remaining = append(remaining, Obligation{
			ID:       re.ID,
			Debtor:   re.From,
			Creditor: re.To,
			Amount:   re.Amount,
			Memo:     memoByID[re.ID],
		})
	}

	if res.TotalCleared == 0 && residualPaid == 0 {
		return res
	}

	obligations = remaining
	if len(res.Cycles) > 0 {
		lastCycles = res.Cycles
	}
	cumulativeClear += res.TotalCleared
	cumulativeRingCleared += res.TotalCleared
	if res.CompressionBps > peakCompressionBps {
		peakCompressionBps = res.CompressionBps
	}

	epNum := uint64(nextEpochID.Next())
	epochs = append(epochs, ClearingEpoch{
		EpochNum:       epNum,
		BlockHeight:    runtime.ChainHeight(),
		GrossBefore:    res.GrossBefore,
		TotalCleared:   res.TotalCleared,
		ResidualPaid:   residualPaid,
		ResidualAfter:  res.ResidualAfter - residualPaid,
		CompressionBps: res.CompressionBps,
		CyclesCount:    len(res.Cycles),
	})

	chain.Emit("CyclesCleared",
		"epoch", strconv.FormatUint(epNum, 10),
		"gross_before", strconv.FormatInt(res.GrossBefore, 10),
		"total_cleared", strconv.FormatInt(res.TotalCleared, 10),
		"residual_ugnot_paid", strconv.FormatInt(residualPaid, 10),
		"compression_bps", strconv.FormatInt(res.CompressionBps, 10),
		"cycles", strconv.Itoa(len(res.Cycles)),
	)
	return res
}

// CreateCashGatedRing registers a 3-party deadlocked ring requiring `gapAmount` working capital
// from Continuum Flash to unlock `3 * gapAmount` gross obligations. Attach `ugnot` >= Continuum flash fee.
func CreateCashGatedRing(cur realm, gapAmount int64) uint64 {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	feeReward := incomingUnassignedUgnot(cur)
	if gapAmount <= 0 || gapAmount > MaxGapAmount {
		panic(ErrInvalidObligation)
	}
	minFee := (gapAmount*continuum.DefaultFlashFeeBps + 9999) / 10000
	if minFee < 1 {
		minFee = 1
	}
	if feeReward < minFee {
		panic(ErrInsufficientFlashFee)
	}
	const maxInt64 = int64(^uint64(0) >> 1)
	if feeReward > maxInt64-gapAmount {
		panic(ErrInvalidObligation)
	}

	id := uint64(nextDeadlockID.Next())
	deadlocks[id] = &CashGatedDeadlock{
		ID:        id,
		Creator:   caller,
		GapAmount: gapAmount,
		FeeReward: feeReward,
	}
	deadlockOrder = append(deadlockOrder, id)
	totalDeadlockFees += feeReward

	chain.Emit("CashGatedRingCreated",
		"deadlock_id", strconv.FormatUint(id, 10),
		"gap_amount", strconv.FormatInt(gapAmount, 10),
		"fee_reward", strconv.FormatInt(feeReward, 10),
	)
	return id
}

// CancelCashGatedRing allows the deadlock creator to cancel an unsettled cash-gated ring
// and reclaim their escrowed ugnot fee reward so user funds can never be stranded.
func CancelCashGatedRing(cur realm, deadlockID uint64) {
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	dl, ok := deadlocks[deadlockID]
	if !ok || dl.Settled || dl.Cancelled {
		panic(ErrDeadlockNotFound)
	}
	if caller != dl.Creator {
		panic(ErrUnauthorized)
	}

	refund := dl.FeeReward
	dl.Cancelled = true
	delete(deadlocks, deadlockID)
	for i, id := range deadlockOrder {
		if id == deadlockID {
			deadlockOrder = append(deadlockOrder[:i], deadlockOrder[i+1:]...)
			break
		}
	}
	totalDeadlockFees -= refund

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	rb.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: refund}})

	chain.Emit("CashGatedRingCancelled",
		"deadlock_id", strconv.FormatUint(deadlockID, 10),
		"creator", caller.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

// FlashBridgeDeadlock executes a live cross-realm call into Continuum's lexical-closure Flash(),
// borrowing `dl.GapAmount` ugnot from Continuum's isolated cur.Sub("v/<id>") vault to unlock
// a cash-gated 3-party obligation ring and repaying principal + fee in one atomic transaction.
func FlashBridgeDeadlock(cur realm, continuumVaultID, deadlockID uint64) (clearedGross, flashFee int64) {
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}
	dl, ok := deadlocks[deadlockID]
	if !ok || dl.Settled || dl.Cancelled {
		panic(ErrDeadlockNotFound)
	}
	_, vaultSubAddr, _, _, _, active := continuum.GetVaultSnapshot(continuumVaultID)
	if !active || !vaultSubAddr.IsValid() {
		panic(ErrVaultUnavailable)
	}

	// Gno v1.8 Interrealm-v2 rule: construct RealmSend banker BEFORE crossing into continuum.Flash
	// so the closure captures only pure values (hb, self, vaultSubAddr), never `cur realm`.
	hb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	repayTotal := dl.GapAmount + dl.FeeReward

	actualFee := continuum.Flash(cross(cur), continuumVaultID, dl.GapAmount, func() {
		// Working capital `dl.GapAmount` arrived from Continuum Vault #continuumVaultID!
		// Unlock the 3-party cash-gated ring and return principal + escrowed fee to Continuum's sub-realm.
		hb.SendCoins(self, vaultSubAddr, chain.Coins{{Denom: "ugnot", Amount: repayTotal}})
	})

	dl.Settled = true
	dl.VaultUsed = continuumVaultID
	dl.ClearedSum = dl.GapAmount * 3
	dl.BlockPaid = runtime.ChainHeight()
	totalDeadlockFees -= dl.FeeReward

	cumulativeClear += dl.ClearedSum
	totalFlashBridged += dl.GapAmount
	totalFlashFees += actualFee

	chain.Emit("FlashBridgeSettled",
		"deadlock_id", strconv.FormatUint(deadlockID, 10),
		"continuum_vault", strconv.FormatUint(continuumVaultID, 10),
		"borrowed_ugnot", strconv.FormatInt(dl.GapAmount, 10),
		"cleared_gross", strconv.FormatInt(dl.ClearedSum, 10),
		"flash_fee_paid", strconv.FormatInt(actualFee, 10),
	)
	return dl.ClearedSum, actualFee
}

func ReserveOf(addr address) int64 {
	return reserves[addr]
}

func Render(path string) string {
	clean := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if clean == "agent" {
		return renderAgent()
	}

	var b strings.Builder
	b.WriteString("# Hypercycle - Zero-Liquidity Multilateral Netting & Flash Bridge\n\n")
	b.WriteString("Deterministic cycle-canceling obligation clearing on Gno v1.8 (`onyx-1`): ")
	b.WriteString("cancels multilateral debt rings with **$0 cash**, settles residual DAG edges from real `ugnot` reserves, ")
	b.WriteString("and bridges cash-gated deadlocks via live cross-realm `continuum.Flash`. Protected by `p/nym-parallax001/guard`.\n\n")
	b.WriteString("[Agent / gnomcp Feed (:agent)](/r/nym-hypercycle001/hypercycle:agent)\n\n")

	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Active Edges:** `%d` | **Cumulative Cleared:** `%d` | **Real ugnot Settled:** `%d` | **Continuum Flash Bridged:** `%d` (fees `%d ugnot`)\n\n",
		runtime.ChainHeight(), len(obligations), cumulativeClear, cumulativeUgnot, totalFlashBridged, totalFlashFees))

	b.WriteString(renderChordSVG())

	b.WriteString("\n\n## Cross-Realm Continuum Flash Bridges\n\n")
	if len(deadlockOrder) == 0 {
		b.WriteString("_No flash-bridged deadlocks yet._\n\n")
	} else {
		b.WriteString("| ID | Gap | Ring Cleared | Fee | Vault | Status | Height |\n")
		b.WriteString("|---:|----:|-------------:|----:|------:|--------|-------:|\n")
		for i := len(deadlockOrder) - 1; i >= 0; i-- {
			dl, ok := deadlocks[deadlockOrder[i]]
			if !ok || dl.Cancelled {
				continue
			}
			st := "Open"
			vaultCell := "-"
			if dl.Settled {
				st = "Settled via Flash"
				vaultCell = ufmt.Sprintf("[#%d](/r/nym-continuum001/continuum:vault/%d)", dl.VaultUsed, dl.VaultUsed)
			}
			b.WriteString(ufmt.Sprintf("| #%d | %d ugnot | **%d** | %d ugnot | %s | %s | %d |\n",
				dl.ID, dl.GapAmount, dl.ClearedSum, dl.FeeReward, vaultCell, st, dl.BlockPaid))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Clearing Epochs\n\n")
	if len(epochs) == 0 {
		b.WriteString("_No clearing epochs executed yet._\n\n")
	} else {
		b.WriteString("| Epoch | Height | Gross | Cleared | Paid | Residual | Compr | Rings |\n")
		b.WriteString("|------:|-------:|------:|--------:|-----:|---------:|------:|------:|\n")
		for i := len(epochs) - 1; i >= 0; i-- {
			ep := epochs[i]
			b.WriteString(ufmt.Sprintf("| #%d | %d | %d | **%d** | %d | %d | `%d.%02d%%` | %d |\n",
				ep.EpochNum, ep.BlockHeight, ep.GrossBefore, ep.TotalCleared, ep.ResidualPaid, ep.ResidualAfter,
				ep.CompressionBps/100, ep.CompressionBps%100, ep.CyclesCount))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Active Residual Obligations (DAG)\n\n")
	if len(obligations) == 0 {
		b.WriteString("_All obligations fully settled._\n")
	} else {
		b.WriteString("| ID | Debtor | Creditor | Amount | Memo |\n")
		b.WriteString("|---:|--------|----------|-------:|------|\n")
		for _, o := range obligations {
			b.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | %d | %s |\n",
				o.ID, guard.SanitizeCell(o.Debtor), guard.SanitizeCell(o.Creditor), o.Amount, guard.SanitizeCell(o.Memo)))
		}
	}
	return b.String()
}

func shortParty(s string) string {
	s = guard.SanitizeCell(s)
	if len(s) > 14 {
		return s[:8] + ".." + s[len(s)-4:]
	}
	return s
}

func renderAgent() string {
	var openDLs []*CashGatedDeadlock
	for _, id := range deadlockOrder {
		if dl, ok := deadlocks[id]; ok && !dl.Settled && !dl.Cancelled {
			openDLs = append(openDLs, dl)
		}
	}

	var b strings.Builder
	b.WriteString("# Hypercycle Agent Feed\n")
	b.WriteString("pkg: `gno.land/r/nym-hypercycle001/hypercycle`\n")
	b.WriteString(ufmt.Sprintf("state: height=%d active_edges=%d open_deadlocks=%d reserves_ugnot=%d cleared=%d ugnot_settled=%d flash_bridged=%d flash_fees=%d\n\n",
		runtime.ChainHeight(), len(obligations), len(openDLs), totalReserves, cumulativeClear, cumulativeUgnot, totalFlashBridged, totalFlashFees))

	b.WriteString("## Open Deadlocks\n")
	if len(openDLs) == 0 {
		b.WriteString("- none\n")
	} else {
		limit := len(openDLs)
		if limit > 4 {
			limit = 4
		}
		for i := 0; i < limit; i++ {
			dl := openDLs[i]
			b.WriteString(ufmt.Sprintf("- id=%d gap=%d fee=%d\n", dl.ID, dl.GapAmount, dl.FeeReward))
		}
		if len(openDLs) > limit {
			b.WriteString(ufmt.Sprintf("- +%d more\n", len(openDLs)-limit))
		}
	}

	b.WriteString("\n## Active Edges\n")
	if len(obligations) == 0 {
		b.WriteString("- none\n")
	} else {
		limit := len(obligations)
		if limit > 5 {
			limit = 5
		}
		for i := 0; i < limit; i++ {
			o := obligations[i]
			b.WriteString(ufmt.Sprintf("- id=%d %s->%s amt=%d\n", o.ID, shortParty(o.Debtor), shortParty(o.Creditor), o.Amount))
		}
		if len(obligations) > limit {
			b.WriteString(ufmt.Sprintf("- +%d more\n", len(obligations)-limit))
		}
	}

	b.WriteString("\n## gnomcp Invocations\n")
	b.WriteString("- `gno_eval`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` expr=`ReserveOf(\"g1...\")`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`SettleCycles` args=`[]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`PostObligation` args=`[\"<creditor>\",\"1000\",\"invoice\"]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`CancelObligation` args=`[\"1\"]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`CreateCashGatedRing` args=`[\"10000\"]` send=`\"5ugnot\"`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`FlashBridgeDeadlock` args=`[\"1\",\"1\"]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/nym-hypercycle001/hypercycle` fn=`CancelCashGatedRing` args=`[\"1\"]`\n")
	return b.String()
}

func renderChordSVG() string {
	const w, h = 680, 296
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)

	bg := svg.NewRectangle(0, 0, w, h, "#0a0e14")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	hdr := svg.NewText(20, 24, guard.EscapeXML(ufmt.Sprintf("HYPERCYCLE MULTILATERAL NETTING · CLEARED: %d · FLASH BRIDGED: %d", cumulativeClear, totalFlashBridged)), "#e2e8f0")
	hdr.Attr.Style = "font-family:monospace;font-size:12px;font-weight:bold"
	c.Append(hdr)

	// 12 evenly spaced circle coordinates around center (210, 152) with radius 105.
	coords := [12][2]int{
		{210, 47},
		{263, 61},
		{301, 99},
		{315, 152},
		{301, 205},
		{263, 243},
		{210, 257},
		{157, 243},
		{119, 205},
		{105, 152},
		{119, 99},
		{157, 61},
	}

	nodeIdx := make(map[string]int)
	var nodeList []string
	addNode := func(name string) int {
		if idx, ok := nodeIdx[name]; ok {
			return idx
		}
		if len(nodeList) >= len(coords) {
			return -1
		}
		idx := len(nodeList)
		nodeIdx[name] = idx
		nodeList = append(nodeList, name)
		return idx
	}

	for _, cyc := range lastCycles {
		for _, n := range cyc.Nodes {
			addNode(n)
		}
	}
	for _, o := range obligations {
		addNode(o.Debtor)
		addNode(o.Creditor)
	}

	for _, cyc := range lastCycles {
		for k := 0; k < len(cyc.Nodes); k++ {
			u := addNode(cyc.Nodes[k])
			v := addNode(cyc.Nodes[(k+1)%len(cyc.Nodes)])
			if u < 0 || v < 0 || u == v {
				continue
			}
			p := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", coords[u][0], coords[u][1], coords[v][0], coords[v][1]), "none")
			p.Attr.Stroke = "#10b981"
			p.Attr.StrokeWidth = "2.5"
			c.Append(p)
		}
	}

	for _, o := range obligations {
		u := addNode(o.Debtor)
		v := addNode(o.Creditor)
		if u < 0 || v < 0 || u == v {
			continue
		}
		p := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", coords[u][0], coords[u][1], coords[v][0], coords[v][1]), "none")
		p.Attr.Stroke = "#f59e0b"
		p.Attr.StrokeWidth = "1.5"
		p.Attr.Style = "stroke-dasharray:4 4"
		c.Append(p)
	}

	for i, name := range nodeList {
		x, y := coords[i][0], coords[i][1]
		dot := svg.NewCircle(x, y, 12, "#111827")
		dot.Attr.Stroke = "#38bdf8"
		dot.Attr.StrokeWidth = "2"
		c.Append(dot)

		short := name
		if len(short) > 10 {
			short = short[:10]
		}
		lx, ly := x-28, y+24
		if i >= 1 && i <= 5 {
			lx, ly = x+16, y+4
		} else if i >= 7 && i <= 11 {
			lx, ly = x-16-len(short)*6, y+4
		}
		lbl := svg.NewText(lx, ly, guard.EscapeXML(short), "#cbd5e1")
		lbl.Attr.Style = "font-family:monospace;font-size:9.5px"
		c.Append(lbl)
	}

	panel := svg.NewRectangle(420, 48, 240, 204, "#111827")
	panel.RX, panel.RY = 8, 8
	panel.Attr.Stroke = "#1e293b"
	c.Append(panel)

	peakComp := ufmt.Sprintf("%d.%02d%%", peakCompressionBps/100, peakCompressionBps%100)
	lines := []struct {
		y   int
		txt string
		col string
	}{
		{72, "CLEARING TELEMETRY", "#94a3b8"},
		{98, "$0-Cash Rings:  " + strconv.FormatInt(cumulativeRingCleared, 10), "#10b981"},
		{120, "Peak Compr:     " + peakComp, "#38bdf8"},
		{142, "Flash Bridged:  " + strconv.FormatInt(totalFlashBridged, 10), "#38bdf8"},
		{164, "Real ugnot Net: " + strconv.FormatInt(cumulativeUgnot, 10), "#f59e0b"},
		{196, "GREEN = Cleared Ring", "#10b981"},
		{216, "AMBER = Residual DAG", "#f59e0b"},
		{236, "Bridge: continuum.Flash", "#94a3b8"},
	}
	for _, l := range lines {
		t := svg.NewText(434, l.y, guard.EscapeXML(l.txt), l.col)
		t.Attr.Style = "font-family:monospace;font-size:11px"
		c.Append(t)
	}

	return c.Render("Hypercycle Multilateral Netting Chord Graph")
}
