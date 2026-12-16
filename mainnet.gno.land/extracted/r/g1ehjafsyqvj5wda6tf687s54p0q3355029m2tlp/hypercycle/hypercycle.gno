package hypercycle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"errors"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/flow"
	"gno.land/p/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/guard"
	"gno.land/r/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/continuum"
)

const (
	MaxActiveObligations    = 64
	MaxObligationsPerDebtor = 16
	MinObligationAmount     = 100
	MaxFlashGapAmount       = 1_000_000_000_000
	MaxMemoLen              = 120
	MaxEpochHistory         = 64

	maxInt64 = int64(^uint64(0) >> 1)
)

var (
	ErrInvalidObligation    = errors.New("hypercycle: invalid obligation parameters")
	ErrObligationNotFound   = errors.New("hypercycle: obligation not found")
	ErrUnauthorized         = errors.New("hypercycle: caller is not authorized")
	ErrQueueFull            = errors.New("hypercycle: active obligation cap reached")
	ErrDebtorQuotaExceeded  = errors.New("hypercycle: per-debtor obligation quota reached")
	ErrInsufficientRes      = errors.New("hypercycle: insufficient ugnot reserve")
	ErrInsufficientFlashFee = errors.New("hypercycle: escrowed RTGS fee bounty below continuum flash fee")
	ErrNoRTGSCycleFound     = errors.New("hypercycle: no active RTGS cycle found")
	ErrVaultUnavailable     = errors.New("hypercycle: continuum vault inactive or insufficient liquidity")
	ErrReentrancy           = errors.New("hypercycle: reentrant flash bridge blocked")
)

type Obligation struct {
	ID          uint64
	From        address
	To          address
	Sponsor     address
	Amount      int64
	CashSettled bool
	FeeBounty   int64
	Memo        string
	CreatedAt   int64
}

type EpochSummary struct {
	EpochNum          uint64
	BlockHeight       int64
	Mode              string
	GrossBefore       int64
	ClearedInCycles   int64
	SettledByReserves int64
	FlashPrincipal    int64
	FlashFee          int64
	VaultID           uint64
	ResidualAfter     int64
	CompressionBps    int64
	CyclesCount       int
}

var (
	nextEdgeID  seqid.ID
	nextEpochID seqid.ID

	obligations           []Obligation
	epochs                []EpochSummary
	lastCycles            []flow.Cycle
	reserves              = make(map[address]int64)
	deskAliases           = make(map[address]string)
	totalReserves         int64
	totalEscrowedBounties int64
	totalCleared          int64
	totalNetCleared       int64
	totalReserveSettled   int64
	totalFlashBridged     int64
	totalFlashFees        int64
	peakCompressionBps    int64
	flashBridgeLocked     bool
)

func satAdd64(a, b int64) int64 {
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	return a + b
}

func satMul64(a, b int64) int64 {
	if a <= 0 || b <= 0 {
		return 0
	}
	if a > maxInt64/b {
		return maxInt64
	}
	return a * b
}

func proportionalFee(bounty, part, total int64) int64 {
	if bounty <= 0 || part <= 0 || total <= 0 {
		return 0
	}
	if part >= total {
		return bounty
	}
	hi, lo := bits.Mul64(uint64(bounty), uint64(part))
	q, _ := bits.Div64(hi, lo, uint64(total))
	if q > uint64(bounty) {
		return bounty
	}
	return int64(q)
}

func mulDivBps(cleared, gross int64) int64 {
	if cleared <= 0 || gross <= 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(cleared), 10_000)
	if hi >= uint64(gross) {
		return 10_000
	}
	q, _ := bits.Div64(hi, lo, uint64(gross))
	if q > 10_000 {
		return 10_000
	}
	return int64(q)
}

func assertRealmSolvency(self address) {
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoin(self, "ugnot")
	if bal < satAdd64(totalReserves, totalEscrowedBounties) {
		panic(guard.ErrSolvencyViolated)
	}
}

func incomingUnassignedUgnot(cur realm) int64 {
	if cur.Previous().IsUserCall() {

		ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
		ob.SendCoins(cur.Address(), cur.Address(), chain.Coins{})
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoin(cur.Address(), "ugnot")
	accounted := satAdd64(totalReserves, totalEscrowedBounties)
	if bal <= accounted {
		return 0
	}
	return bal - accounted
}

func countDebtorObligations(debtor address) int {
	n := 0
	for _, o := range obligations {
		if o.From == debtor {
			n++
		}
	}
	return n
}

func deskAddr(cur realm, slug string) address {
	addr := cur.Sub("desk/" + slug).Address()
	deskAliases[addr] = slug
	return addr
}

func recordEpoch(ep EpochSummary) uint64 {
	ep.EpochNum = uint64(nextEpochID.Next())
	epochs = append(epochs, ep)
	if len(epochs) > MaxEpochHistory {
		epochs = epochs[len(epochs)-MaxEpochHistory:]
	}
	return ep.EpochNum
}

func DepositReserve(cur realm) int64 {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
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
	assertRealmSolvency(cur.Address())

	chain.Emit("ReserveDeposited",
		"account", caller.String(),
		"amount", strconv.FormatInt(amt, 10),
	)
	return reserves[caller]
}

func WithdrawReserve(cur realm, amount int64) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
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
	assertRealmSolvency(cur.Address())

	chain.Emit("ReserveWithdrawn",
		"account", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
}

func PostObligation(cur realm, creditor address, amount int64, memo string) uint64 {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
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
	if countDebtorObligations(debtor) >= MaxObligationsPerDebtor {
		panic(ErrDebtorQuotaExceeded)
	}

	id := uint64(nextEdgeID.Next())
	obligations = append(obligations, Obligation{
		ID:          id,
		From:        debtor,
		To:          creditor,
		Amount:      amount,
		CashSettled: false,
		FeeBounty:   0,
		Memo:        memo,
		CreatedAt:   runtime.ChainHeight(),
	})

	chain.Emit("ObligationPosted",
		"id", strconv.FormatUint(id, 10),
		"from", debtor.String(),
		"to", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
		"mode", "NET",
		"bounty", "0",
	)
	return id
}

func PostCashObligation(cur realm, creditor address, amount int64, memo string) uint64 {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
	debtor, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	bounty := incomingUnassignedUgnot(cur)
	if !creditor.IsValid() || creditor == debtor || amount < MinObligationAmount || amount > MaxFlashGapAmount || len(memo) > MaxMemoLen {
		panic(ErrInvalidObligation)
	}
	if bounty < 1 || bounty > maxInt64-MaxFlashGapAmount {
		panic(ErrInsufficientFlashFee)
	}
	if len(obligations) >= MaxActiveObligations {
		panic(ErrQueueFull)
	}
	if countDebtorObligations(debtor) >= MaxObligationsPerDebtor {
		panic(ErrDebtorQuotaExceeded)
	}

	id := uint64(nextEdgeID.Next())
	totalEscrowedBounties += bounty
	obligations = append(obligations, Obligation{
		ID:          id,
		From:        debtor,
		To:          creditor,
		Amount:      amount,
		CashSettled: true,
		FeeBounty:   bounty,
		Memo:        memo,
		CreatedAt:   runtime.ChainHeight(),
	})
	assertRealmSolvency(cur.Address())

	chain.Emit("ObligationPosted",
		"id", strconv.FormatUint(id, 10),
		"from", debtor.String(),
		"to", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
		"mode", "RTGS",
		"bounty", strconv.FormatInt(bounty, 10),
	)
	return id
}

func SeedRTGSDeadlock(cur realm) (uint64, uint64, uint64) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	bounty := incomingUnassignedUgnot(cur)
	const legAmount int64 = 10_000
	minFee := (legAmount*continuum.DefaultFlashFeeBps + 9999) / 10000
	if minFee < 1 {
		minFee = 1
	}
	if bounty < minFee || bounty > maxInt64-MaxFlashGapAmount {
		panic(ErrInsufficientFlashFee)
	}
	if len(obligations)+3 > MaxActiveObligations {
		panic(ErrQueueFull)
	}

	dx := deskAddr(cur, "desk-x")
	dy := deskAddr(cur, "desk-y")
	dz := deskAddr(cur, "desk-z")
	if countDebtorObligations(dx) >= MaxObligationsPerDebtor ||
		countDebtorObligations(dy) >= MaxObligationsPerDebtor ||
		countDebtorObligations(dz) >= MaxObligationsPerDebtor {
		panic(ErrDebtorQuotaExceeded)
	}

	h := runtime.ChainHeight()
	id1 := uint64(nextEdgeID.Next())
	id2 := uint64(nextEdgeID.Next())
	id3 := uint64(nextEdgeID.Next())

	totalEscrowedBounties += bounty
	obligations = append(obligations,
		Obligation{
			ID:          id1,
			From:        dx,
			To:          dy,
			Sponsor:     caller,
			Amount:      legAmount,
			CashSettled: true,
			FeeBounty:   bounty,
			Memo:        "RTGS liquidity covenant X->Y",
			CreatedAt:   h,
		},
		Obligation{
			ID:          id2,
			From:        dy,
			To:          dz,
			Sponsor:     caller,
			Amount:      legAmount,
			CashSettled: true,
			FeeBounty:   0,
			Memo:        "RTGS liquidity covenant Y->Z",
			CreatedAt:   h,
		},
		Obligation{
			ID:          id3,
			From:        dz,
			To:          dx,
			Sponsor:     caller,
			Amount:      legAmount,
			CashSettled: true,
			FeeBounty:   0,
			Memo:        "RTGS liquidity covenant Z->X",
			CreatedAt:   h,
		},
	)
	assertRealmSolvency(cur.Address())

	chain.Emit("RTGSDeadlockSeeded",
		"id1", strconv.FormatUint(id1, 10),
		"id2", strconv.FormatUint(id2, 10),
		"id3", strconv.FormatUint(id3, 10),
		"leg_amount", strconv.FormatInt(legAmount, 10),
		"bounty", strconv.FormatInt(bounty, 10),
		"sponsor", caller.String(),
	)
	return id1, id2, id3
}

func SeedMultilateralGraph(cur realm) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
	caller, err := guard.VerifyLiveCaller(0, cur)
	if err != nil {
		panic(err)
	}
	if len(obligations)+6 > MaxActiveObligations {
		panic(ErrQueueFull)
	}

	dAlpha := deskAddr(cur, "dao-alpha")
	dBeta := deskAddr(cur, "guild-beta")
	dGamma := deskAddr(cur, "labs-gamma")
	dDelta := deskAddr(cur, "vault-delta")
	dEps := deskAddr(cur, "treasury-eps")

	if countDebtorObligations(dAlpha)+1 > MaxObligationsPerDebtor ||
		countDebtorObligations(dBeta)+2 > MaxObligationsPerDebtor ||
		countDebtorObligations(dGamma)+1 > MaxObligationsPerDebtor ||
		countDebtorObligations(dDelta)+2 > MaxObligationsPerDebtor {
		panic(ErrDebtorQuotaExceeded)
	}

	demo := []struct {
		from, to address
		amt      int64
		memo     string
	}{
		{dAlpha, dBeta, 12_000, "Audit milestone invoice"},
		{dBeta, dGamma, 9_000, "RPC indexer hosting"},
		{dGamma, dAlpha, 10_000, "Liquidity grant rebate"},
		{dBeta, dDelta, 4_000, "Security retainer"},
		{dDelta, dAlpha, 3_000, "Protocol fee share"},
		{dDelta, dEps, 1_500, "Residual infra bill"},
	}

	h := runtime.ChainHeight()
	for _, d := range demo {
		id := uint64(nextEdgeID.Next())
		obligations = append(obligations, Obligation{
			ID:          id,
			From:        d.from,
			To:          d.to,
			Sponsor:     caller,
			Amount:      d.amt,
			CashSettled: false,
			FeeBounty:   0,
			Memo:        d.memo,
			CreatedAt:   h,
		})
	}

	chain.Emit("MultilateralGraphSeeded",
		"edges", "6",
		"gross", "39500",
		"sponsor", caller.String(),
	)
}

func CancelObligation(cur realm, obligationID uint64) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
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
	ob := obligations[idx]
	if caller != ob.From && (ob.Sponsor == "" || caller != ob.Sponsor) {
		panic(ErrUnauthorized)
	}

	refund := ob.FeeBounty
	obligations = append(obligations[:idx], obligations[idx+1:]...)
	if refund > 0 {
		totalEscrowedBounties -= refund
		rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		rb.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: refund}})
	}
	assertRealmSolvency(cur.Address())

	chain.Emit("ObligationCancelled",
		"id", strconv.FormatUint(obligationID, 10),
		"caller", caller.String(),
		"refund_ugnot", strconv.FormatInt(refund, 10),
	)
}

func SettleCycles(cur realm) (clearedInCycles, settledByReserves int64) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}

	netEdges := make([]flow.Edge, 0, len(obligations))
	netByID := make(map[uint64]Obligation, len(obligations))
	for _, o := range obligations {
		if !o.CashSettled {
			netEdges = append(netEdges, flow.Edge{
				ID:     o.ID,
				From:   o.From.String(),
				To:     o.To.String(),
				Amount: o.Amount,
			})
			netByID[o.ID] = o
		}
	}
	if len(netEdges) == 0 {
		return 0, 0
	}

	res := flow.CancelCycles(netEdges)

	type payout struct {
		to  address
		amt int64
	}
	var payouts []payout
	survivingNet := make(map[uint64]Obligation, len(res.ResidualEdges))

	for _, re := range res.ResidualEdges {
		orig := netByID[re.ID]
		dAddr := orig.From
		cAddr := orig.To
		if dAddr.IsValid() && cAddr.IsValid() && reserves[dAddr] >= re.Amount {
			reserves[dAddr] -= re.Amount
			totalReserves -= re.Amount
			settledByReserves += re.Amount
			payouts = append(payouts, payout{to: cAddr, amt: re.Amount})
			continue
		}
		orig.Amount = re.Amount
		survivingNet[re.ID] = orig
	}

	clearedInCycles = res.TotalCleared
	if clearedInCycles == 0 && settledByReserves == 0 {
		return 0, 0
	}

	nextObs := make([]Obligation, 0, len(obligations))
	for _, o := range obligations {
		if o.CashSettled {
			nextObs = append(nextObs, o)
			continue
		}
		if upd, ok := survivingNet[o.ID]; ok {
			nextObs = append(nextObs, upd)
		}
	}
	obligations = nextObs

	if len(payouts) > 0 {
		rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		self := cur.Address()
		for _, p := range payouts {
			rb.SendCoins(self, p.to, chain.Coins{{Denom: "ugnot", Amount: p.amt}})
		}
	}
	assertRealmSolvency(cur.Address())

	if len(res.Cycles) > 0 {
		lastCycles = res.Cycles
	}
	totalCleared = satAdd64(totalCleared, clearedInCycles)
	totalNetCleared = satAdd64(totalNetCleared, clearedInCycles)
	totalReserveSettled = satAdd64(totalReserveSettled, settledByReserves)
	if res.CompressionBps > peakCompressionBps {
		peakCompressionBps = res.CompressionBps
	}

	epNum := recordEpoch(EpochSummary{
		BlockHeight:       runtime.ChainHeight(),
		Mode:              "NET-BARTER",
		GrossBefore:       res.GrossBefore,
		ClearedInCycles:   clearedInCycles,
		SettledByReserves: settledByReserves,
		ResidualAfter:     res.ResidualAfter - settledByReserves,
		CompressionBps:    res.CompressionBps,
		CyclesCount:       len(res.Cycles),
	})

	chain.Emit("CyclesCleared",
		"epoch", strconv.FormatUint(epNum, 10),
		"mode", "NET-BARTER",
		"gross_before", strconv.FormatInt(res.GrossBefore, 10),
		"cleared_in_cycles", strconv.FormatInt(clearedInCycles, 10),
		"settled_by_reserves", strconv.FormatInt(settledByReserves, 10),
		"compression_bps", strconv.FormatInt(res.CompressionBps, 10),
		"cycles", strconv.Itoa(len(res.Cycles)),
	)
	return clearedInCycles, settledByReserves
}

func FlashBridgeCycle(cur realm, continuumVaultID uint64) (cycleCleared, flashPrincipal, flashFee int64) {
	if flashBridgeLocked {
		panic(ErrReentrancy)
	}
	if _, err := guard.VerifyLiveCaller(0, cur); err != nil {
		panic(err)
	}

	rtgsEdges := make([]flow.Edge, 0, len(obligations))
	rtgsObIdx := make([]int, 0, len(obligations))
	var rtgsGrossBefore int64
	for i, o := range obligations {
		if o.CashSettled && o.Amount > 0 {
			rtgsEdges = append(rtgsEdges, flow.Edge{
				ID:     o.ID,
				From:   o.From.String(),
				To:     o.To.String(),
				Amount: o.Amount,
			})
			rtgsObIdx = append(rtgsObIdx, i)
			rtgsGrossBefore = satAdd64(rtgsGrossBefore, o.Amount)
		}
	}

	edgeIndices, b, found := flow.FindFirstCycle(rtgsEdges)
	if !found || len(edgeIndices) < 2 || b <= 0 {
		panic(ErrNoRTGSCycleFound)
	}
	if b > MaxFlashGapAmount {
		panic(ErrInvalidObligation)
	}

	k := len(edgeIndices)
	minFee := (b*continuum.DefaultFlashFeeBps + 9999) / 10000
	if minFee < 1 {
		minFee = 1
	}

	var availBounty int64
	for _, rIdx := range edgeIndices {
		availBounty = satAdd64(availBounty, obligations[rtgsObIdx[rIdx]].FeeBounty)
	}
	if availBounty < minFee {
		panic(ErrInsufficientFlashFee)
	}

	takes := make([]int64, k)
	var feePaid int64
	for m, rIdx := range edgeIndices {
		ob := obligations[rtgsObIdx[rIdx]]
		if ob.FeeBounty <= 0 {
			continue
		}
		if ob.Amount <= b {
			takes[m] = ob.FeeBounty
		} else {
			takes[m] = proportionalFee(ob.FeeBounty, b, ob.Amount)
		}
		feePaid = satAdd64(feePaid, takes[m])
	}
	if feePaid < minFee {
		deficit := minFee - feePaid
		for m, rIdx := range edgeIndices {
			ob := obligations[rtgsObIdx[rIdx]]
			rem := ob.FeeBounty - takes[m]
			if rem <= 0 {
				continue
			}
			extra := deficit
			if extra > rem {
				extra = rem
			}
			takes[m] += extra
			feePaid += extra
			deficit -= extra
			if deficit == 0 {
				break
			}
		}
	}
	if feePaid < minFee {
		panic(ErrInsufficientFlashFee)
	}
	if feePaid > maxInt64-b {
		panic(ErrInvalidObligation)
	}

	_, vaultSubAddr, _, _, quoteBal, active := continuum.GetVaultSnapshot(continuumVaultID)
	if !active || !vaultSubAddr.IsValid() || quoteBal < b {
		panic(ErrVaultUnavailable)
	}

	hb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	self := cur.Address()
	repayTotal := b + feePaid

	flashBridgeLocked = true
	defer func() { flashBridgeLocked = false }()

	actualFee := continuum.Flash(cross(cur), continuumVaultID, b, func() {
		hb.SendCoins(self, vaultSubAddr, chain.Coins{{Denom: "ugnot", Amount: repayTotal}})
	})

	cycEdgeIDs := make([]uint64, k)
	cycNodes := make([]string, k)
	for m, rIdx := range edgeIndices {
		oi := rtgsObIdx[rIdx]
		cycEdgeIDs[m] = obligations[oi].ID
		cycNodes[m] = obligations[oi].From.String()
		obligations[oi].Amount -= b
		obligations[oi].FeeBounty -= takes[m]
	}
	totalEscrowedBounties -= feePaid

	nextObs := make([]Obligation, 0, len(obligations))
	for _, o := range obligations {
		if o.Amount > 0 {
			nextObs = append(nextObs, o)
		}
	}
	obligations = nextObs
	assertRealmSolvency(self)

	cycleCleared = satMul64(b, int64(k))
	flashPrincipal = b
	flashFee = actualFee

	totalFlashBridged = satAdd64(totalFlashBridged, b)
	totalCleared = satAdd64(totalCleared, cycleCleared)
	totalFlashFees = satAdd64(totalFlashFees, actualFee)

	lastCycles = []flow.Cycle{{
		EdgeIDs:    cycEdgeIDs,
		Nodes:      cycNodes,
		Bottleneck: b,
		ClearedSum: cycleCleared,
	}}

	compBps := mulDivBps(cycleCleared, rtgsGrossBefore)
	if compBps > peakCompressionBps {
		peakCompressionBps = compBps
	}
	remAfter := rtgsGrossBefore - cycleCleared
	if remAfter < 0 {
		remAfter = 0
	}

	epNum := recordEpoch(EpochSummary{
		BlockHeight:       runtime.ChainHeight(),
		Mode:              "FLASH-RTGS",
		GrossBefore:       rtgsGrossBefore,
		ClearedInCycles:   cycleCleared,
		SettledByReserves: 0,
		FlashPrincipal:    b,
		FlashFee:          actualFee,
		VaultID:           continuumVaultID,
		ResidualAfter:     remAfter,
		CompressionBps:    compBps,
		CyclesCount:       1,
	})

	chain.Emit("FlashBridgeCycleCleared",
		"epoch", strconv.FormatUint(epNum, 10),
		"mode", "FLASH-RTGS",
		"continuum_vault", strconv.FormatUint(continuumVaultID, 10),
		"cycle_legs", strconv.Itoa(k),
		"flash_principal", strconv.FormatInt(b, 10),
		"cycle_cleared", strconv.FormatInt(cycleCleared, 10),
		"flash_fee_paid", strconv.FormatInt(actualFee, 10),
	)
	return cycleCleared, flashPrincipal, flashFee
}

func ReserveOf(addr address) int64 {
	return reserves[addr]
}

func GetGraphStats() (activeNet, activeRTGS int, reservesUgnot, escrowedBountyUgnot, totalClearedVol, totalFlashVol int64) {
	for _, o := range obligations {
		if o.CashSettled {
			activeRTGS++
		} else {
			activeNet++
		}
	}
	return activeNet, activeRTGS, totalReserves, totalEscrowedBounties, totalCleared, totalFlashBridged
}

func formatParty(addr address) string {
	if alias, ok := deskAliases[addr]; ok {
		return alias
	}
	return guard.SanitizeCell(addr.String())
}

func shortParty(addr address) string {
	if alias, ok := deskAliases[addr]; ok {
		return alias
	}
	s := guard.SanitizeCell(addr.String())
	if len(s) > 14 {
		return s[:8] + ".." + s[len(s)-4:]
	}
	return s
}

func shortNodeStr(raw string) string {
	if alias, ok := deskAliases[address(raw)]; ok {
		return alias
	}
	s := guard.SanitizeCell(raw)
	if len(s) > 10 {
		return s[:6] + ".." + s[len(s)-2:]
	}
	return s
}

func inspectActiveRTGSCycle() (legs int, bottleneck int64, found bool) {
	var rtgsEdges []flow.Edge
	for _, o := range obligations {
		if o.CashSettled && o.Amount > 0 {
			rtgsEdges = append(rtgsEdges, flow.Edge{
				ID:     o.ID,
				From:   o.From.String(),
				To:     o.To.String(),
				Amount: o.Amount,
			})
		}
	}
	idx, b, ok := flow.FindFirstCycle(rtgsEdges)
	if !ok {
		return 0, 0, false
	}
	return len(idx), b, true
}

func Render(path string) string {
	clean := strings.TrimPrefix(strings.TrimSpace(path), "/")
	if clean == "agent" {
		return renderAgent()
	}

	activeNet, activeRTGS, _, _, _, _ := GetGraphStats()

	var b strings.Builder
	b.WriteString("# Hypercycle - Unified Multilateral Netting & RTGS Flash Clearinghouse\n\n")
	b.WriteString("Deterministic cycle-canceling obligation multigraph on Gno v1.8 (`onyx-1`): ")
	b.WriteString("compresses `NET` debt cycles with **$0 cash**, sweeps funded residual `NET` DAG edges from real `ugnot` reserves, ")
	b.WriteString("and injects atomic working capital into strict `RTGS` cycles via cross-realm `continuum.Flash`. Protected by `p/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/guard`.\n\n")
	b.WriteString("[Agent / gnomcp Feed (:agent)](/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle:agent)\n\n")

	b.WriteString(ufmt.Sprintf("**Block Height:** `%d` | **Active Edges:** `%d` (NET: `%d`, RTGS: `%d`) | **Cumulative Cleared:** `%d` | **Real ugnot Settled:** `%d` | **Continuum Flash Bridged:** `%d` (fees `%d ugnot`) | **Escrowed Bounties:** `%d ugnot`\n\n",
		runtime.ChainHeight(), len(obligations), activeNet, activeRTGS, totalCleared, totalReserveSettled, totalFlashBridged, totalFlashFees, totalEscrowedBounties))

	b.WriteString(renderChordSVG(activeNet, activeRTGS))

	b.WriteString("\n\n## Active Multilateral Obligations\n\n")
	if len(obligations) == 0 {
		b.WriteString("_All obligations fully settled._\n\n")
	} else {
		b.WriteString("| ID | Mode | From | To | Amount | Bounty | Memo |\n")
		b.WriteString("|---:|------|------|----|-------:|-------:|------|\n")
		for _, o := range obligations {
			mode := "NET"
			if o.CashSettled {
				mode = "RTGS"
			}
			b.WriteString(ufmt.Sprintf("| #%d | `%s` | `%s` | `%s` | %d | %d | %s |\n",
				o.ID, mode, formatParty(o.From), formatParty(o.To), o.Amount, o.FeeBounty, guard.SanitizeCell(o.Memo)))
		}
		b.WriteString("\n")
	}

	b.WriteString("## Clearing Epochs\n\n")
	if len(epochs) == 0 {
		b.WriteString("_No clearing epochs executed yet._\n")
	} else {
		b.WriteString("| Epoch | Height | Mode | Gross | Cleared | Reserves Paid | Flash Principal | Flash Fee | Vault |\n")
		b.WriteString("|------:|-------:|------|------:|--------:|--------------:|----------------:|----------:|------:|\n")
		limit := 0
		if len(epochs) > 20 {
			limit = len(epochs) - 20
		}
		for i := len(epochs) - 1; i >= limit; i-- {
			ep := epochs[i]
			vaultCell := "-"
			if ep.VaultID > 0 {
				vaultCell = ufmt.Sprintf("[#%d](/r/g19p8hvhucrsfr76yvzeut82k66arlgg4ddd0ckh/continuum:vault/%d)", ep.VaultID, ep.VaultID)
			}
			b.WriteString(ufmt.Sprintf("| #%d | %d | `%s` | %d | **%d** | %d | %d | %d | %s |\n",
				ep.EpochNum, ep.BlockHeight, ep.Mode, ep.GrossBefore, ep.ClearedInCycles,
				ep.SettledByReserves, ep.FlashPrincipal, ep.FlashFee, vaultCell))
		}
	}
	return b.String()
}

func renderAgent() string {
	activeNet, activeRTGS, _, _, _, _ := GetGraphStats()
	rtgsLegs, rtgsBot, rtgsReady := inspectActiveRTGSCycle()
	readyFlag := "false"
	if rtgsReady {
		readyFlag = "true"
	}

	var b strings.Builder
	b.WriteString("# Hypercycle Agent Feed\n")
	b.WriteString("pkg: `gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle`\n")
	b.WriteString(ufmt.Sprintf("state: height=%d active_net=%d active_rtgs=%d rtgs_cycle=%s rtgs_legs=%d rtgs_bottleneck=%d reserves_ugnot=%d escrowed_bounty=%d cleared=%d ugnot_settled=%d flash_bridged=%d flash_fees=%d\n\n",
		runtime.ChainHeight(), activeNet, activeRTGS, readyFlag, rtgsLegs, rtgsBot,
		totalReserves, totalEscrowedBounties, totalCleared, totalReserveSettled, totalFlashBridged, totalFlashFees))

	b.WriteString("## Active Edges\n")
	if len(obligations) == 0 {
		b.WriteString("- none\n")
	} else {
		limit := len(obligations)
		if limit > 5 {
			limit = 5
		}
		for i := 0; i < limit; i++ {
			o := obligations[i]
			mode := "NET"
			if o.CashSettled {
				mode = "RTGS"
			}
			b.WriteString(ufmt.Sprintf("- id=%d mode=%s %s->%s amt=%d bounty=%d\n",
				o.ID, mode, shortParty(o.From), shortParty(o.To), o.Amount, o.FeeBounty))
		}
		if len(obligations) > limit {
			b.WriteString(ufmt.Sprintf("- +%d more\n", len(obligations)-limit))
		}
	}

	b.WriteString("\n## gnomcp Invocations\n")
	b.WriteString("- `gno_eval`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` expr=`GetGraphStats()`\n")
	b.WriteString("- `gno_eval`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` expr=`ReserveOf(\"g1...\")`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`PostObligation` args=`[\"<creditor>\",\"1000\",\"invoice\"]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`PostCashObligation` args=`[\"<creditor>\",\"10000\",\"rtgs\"]` send=`\"5ugnot\"`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`SeedMultilateralGraph` args=`[]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`SeedRTGSDeadlock` args=`[]` send=`\"5ugnot\"`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`SettleCycles` args=`[]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`FlashBridgeCycle` args=`[\"1\"]`\n")
	b.WriteString("- `gno_call`: pkg=`gno.land/r/g1ehjafsyqvj5wda6tf687s54p0q3355029m2tlp/hypercycle` fn=`CancelObligation` args=`[\"1\"]`\n")
	return b.String()
}

func renderChordSVG(activeNet, activeRTGS int) string {
	const w, h = 680, 296
	c := svg.NewCanvas(w, h).WithViewBox(0, 0, w, h)

	bg := svg.NewRectangle(0, 0, w, h, "#0a0e14")
	bg.RX, bg.RY = 10, 10
	bg.Attr.Stroke = "#1e293b"
	bg.Attr.StrokeWidth = "1"
	c.Append(bg)

	hdr := svg.NewText(20, 24, guard.EscapeXML(ufmt.Sprintf("HYPERCYCLE UNIFIED MULTIGRAPH | CLEARED: %d | FLASH BRIDGED: %d", totalCleared, totalFlashBridged)), "#e2e8f0")
	hdr.Attr.Style = "font-family:monospace;font-size:12px;font-weight:bold"
	c.Append(hdr)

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
	addNode := func(key string) int {
		if idx, ok := nodeIdx[key]; ok {
			return idx
		}
		if len(nodeList) >= len(coords) {
			return -1
		}
		idx := len(nodeList)
		nodeIdx[key] = idx
		nodeList = append(nodeList, key)
		return idx
	}

	for _, o := range obligations {
		addNode(o.From.String())
		addNode(o.To.String())
	}
	for _, cyc := range lastCycles {
		for _, n := range cyc.Nodes {
			addNode(n)
		}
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
			p.Attr.StrokeWidth = "2.2"
			p.Attr.Style = "stroke-opacity:0.55"
			c.Append(p)
		}
	}

	for _, o := range obligations {
		u := addNode(o.From.String())
		v := addNode(o.To.String())
		if u < 0 || v < 0 || u == v {
			continue
		}
		p := svg.NewPath(ufmt.Sprintf("M %d %d L %d %d", coords[u][0], coords[u][1], coords[v][0], coords[v][1]), "none")
		if o.CashSettled {
			p.Attr.Stroke = "#f59e0b"
			p.Attr.StrokeWidth = "2.4"
		} else {
			p.Attr.Stroke = "#22d3ee"
			p.Attr.StrokeWidth = "1.8"
			p.Attr.Style = "stroke-dasharray:5 3"
		}
		c.Append(p)
	}

	for i, rawKey := range nodeList {
		x, y := coords[i][0], coords[i][1]
		dot := svg.NewCircle(x, y, 12, "#111827")
		dot.Attr.Stroke = "#38bdf8"
		dot.Attr.StrokeWidth = "2"
		c.Append(dot)

		short := shortNodeStr(rawKey)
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

	panel := svg.NewRectangle(420, 44, 240, 218, "#111827")
	panel.RX, panel.RY = 8, 8
	panel.Attr.Stroke = "#1e293b"
	c.Append(panel)

	peakComp := ufmt.Sprintf("%d.%02d%%", peakCompressionBps/100, peakCompressionBps%100)
	lines := []struct {
		y   int
		txt string
		col string
	}{
		{66, "GRAPH & RTGS TELEMETRY", "#94a3b8"},
		{88, ufmt.Sprintf("Active NET / RTGS: %d / %d", activeNet, activeRTGS), "#e2e8f0"},
		{108, "$0-Cash Netted: " + strconv.FormatInt(totalNetCleared, 10), "#10b981"},
		{128, "Peak Compr:     " + peakComp, "#38bdf8"},
		{148, "Flash Bridged:  " + strconv.FormatInt(totalFlashBridged, 10), "#f59e0b"},
		{168, "Reserves Paid:  " + strconv.FormatInt(totalReserveSettled, 10), "#cbd5e1"},
		{196, "CYAN = Active NET Edge", "#22d3ee"},
		{214, "GOLD = Active RTGS Edge", "#f59e0b"},
		{232, "LIME = Cleared Ring", "#10b981"},
		{250, "Bridge: continuum.Flash", "#94a3b8"},
	}
	for _, l := range lines {
		t := svg.NewText(434, l.y, guard.EscapeXML(l.txt), l.col)
		t.Attr.Style = "font-family:monospace;font-size:10.5px"
		c.Append(t)
	}

	return c.Render("Hypercycle Unified Multilateral Netting and RTGS Chord Graph")
}
