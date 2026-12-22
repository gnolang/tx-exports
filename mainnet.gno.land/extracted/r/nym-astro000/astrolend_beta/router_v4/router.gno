// Package router_v3 implements 1-click atomic Flash-Looping (LeverageLong) and
// debt unwinding (Deleverage) across core_v1, swap_desk_v2, and adp_perp_lp
// via core_v1.FlashLoan callbacks.
//
// Security Hardening (vs router_v1):
//   - pullUserCollateral enforces cur.Previous().IsUserCall() and bal >= sent
//     for AssetNativeUgnot so unsolicited realm balance can never spoof user coins.
//   - Rejects unexpected OriginSend ugnot on zero-collateral / GRC20 / Deleverage paths.
//   - Adds two-step ProposeAdmin / AcceptAdmin and SweepSurplusUgnot recovery.
package router_v4

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astrolend_beta/adp_perp_lp_v2"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
	"gno.land/r/nym-astro000/astrolend_beta/swap_desk_v3"
	"gno.land/r/nym-astro000/astroperp_v2/lp_vault"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath   = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultMinLoopCooldownSec  = int64(300) // 5m anti-arbitrage cooldown between LeverageLong & Deleverage
	MaxLoopCooldownSec         = int64(3_600)
	maxInt64                   = uint64(1<<63 - 1)

	opNone       = uint8(0)
	opLeverage   = uint8(1)
	opDeleverage = uint8(2)
)

type flashOp struct {
	kind            uint8
	user            address
	marketID        string
	collKind        types.AssetKind
	collAssetID     string
	collTokenKey    string
	userCollAmt     uint64
	minCollSwapped  uint64
	maxBorrowShares uint64
	collToSwap      uint64
	repayShares     uint64
	minAusdOut      uint64
	packedObs       string

	outTotalColl    uint64
	outBorrowed     uint64
	outBorrowShares uint64
	outRepaid       uint64
	outSurplus      uint64
}

type routerReceiver struct{}

var _ interfaces.FlashLoanReceiver = (*routerReceiver)(nil)

var (
	selfAddr           address
	admin              address
	pendingAdmin       address
	paused             bool
	reentrancyDepth    int
	activeOp           flashOp
	totalLoopsCount    uint64
	minLoopCooldownSec int64 = DefaultMinLoopCooldownSec
	lastLeverageAt     avl.Tree // user.String() -> int64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
}


func isSeniorPerpKey(k string) bool { return k == "salp" || k == "salp_v2" }
func isJuniorPerpKey(k string) bool { return k == "alp" || k == "alp_v2" }

func Address() address          { return selfAddr }
func Admin() address            { return admin }
func IsPaused() bool            { return paused }
func MinLoopCooldownSec() int64 { return minLoopCooldownSec }

func SetMinLoopCooldown(cur realm, sec int64) {
	assertAdmin(cur)
	if sec < 0 || sec > MaxLoopCooldownSec {
		panic(types.ErrInvalidConfig)
	}
	minLoopCooldownSec = sec
	chain.Emit("RouterCooldownSet", "sec", strconv.FormatInt(sec, 10))
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "admin", admin.String(), "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("AdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = address("")
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("RouterPaused", "paused", strconv.FormatBool(p))
}

func SweepSurplusUgnot(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	ro := banker.NewReadonlyBanker()
	bal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	if bal <= 0 {
		return 0
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: bal}})
	return uint64(bal)
}

func SweepSurplusGRC20(cur realm, tokenKey string, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if tokenKey == "" || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	tok := grc20reg.MustGet(tokenKey)
	bal := tok.BalanceOf(selfAddr)
	if bal <= 0 {
		return 0
	}
	grc20reg.Transfer(0, cur, tokenKey, to, bal)
	return uint64(bal)
}

func enterNonReentrant() {
	if reentrancyDepth != 0 {
		panic(types.ErrReentrancy)
	}
	reentrancyDepth = 1
}

func exitNonReentrant() {
	reentrancyDepth = 0
}

func clearActiveOp() {
	activeOp = flashOp{}
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func pullUserCollateral(cur realm, kind types.AssetKind, tokenKey string, user address, amount uint64) {
	if amount == 0 {
		rejectUnexpectedSend(cur)
		return
	}
	switch kind {
	case types.AssetNativeUgnot:
		if !cur.Previous().IsUserCall() {
			panic(types.ErrUnauthorized)
		}
		origSend := unsafe.OriginSend()
		if len(origSend) != 1 || origSend[0].Denom != "ugnot" {
			panic(types.ErrInvalidAmount)
		}
		amt64 := mustInt64(amount)
		sent := origSend[0].Amount
		if sent < amt64 {
			panic(types.ErrInvalidAmount)
		}
		ro := banker.NewReadonlyBanker()
		if ro.GetCoins(selfAddr).AmountOf("ugnot") < sent {
			panic(types.ErrInvalidAmount)
		}
		if sent > amt64 {
			b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
			b.SendCoins(selfAddr, user, chain.Coins{{Denom: "ugnot", Amount: sent - amt64}})
		}
	case types.AssetGRC20:
		rejectUnexpectedSend(cur)
		tok := grc20reg.MustGet(tokenKey)
		pre := tok.BalanceOf(selfAddr)
		grc20reg.TransferFrom(0, cur, tokenKey, user, selfAddr, mustInt64(amount))
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != amount {
			panic(types.ErrInvalidAmount)
		}
	case types.AssetCustomAdapter:
		rejectUnexpectedSend(cur)
		if isSeniorPerpKey(tokenKey) {
			pre := lp_vault.SeniorBalanceOf(selfAddr)
			lp_vault.SeniorTransferFrom(cross(cur), user, selfAddr, mustInt64(amount))
			post := lp_vault.SeniorBalanceOf(selfAddr)
			if post < pre || uint64(post-pre) != amount {
				panic(types.ErrInvalidAmount)
			}
		} else if isJuniorPerpKey(tokenKey) {
			pre := lp_vault.BalanceOf(selfAddr)
			lp_vault.TransferFrom(cross(cur), user, selfAddr, mustInt64(amount))
			post := lp_vault.BalanceOf(selfAddr)
			if post < pre || uint64(post-pre) != amount {
				panic(types.ErrInvalidAmount)
			}
		} else {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}
}

func pushUserCollateral(cur realm, kind types.AssetKind, tokenKey string, user address, amount uint64) {
	if amount == 0 {
		return
	}
	amt64 := mustInt64(amount)
	switch kind {
	case types.AssetNativeUgnot:
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, user, chain.Coins{{Denom: "ugnot", Amount: amt64}})
	case types.AssetGRC20:
		grc20reg.Transfer(0, cur, tokenKey, user, amt64)
	case types.AssetCustomAdapter:
		if isSeniorPerpKey(tokenKey) {
			lp_vault.SeniorTransfer(cross(cur), user, amt64)
		} else if isJuniorPerpKey(tokenKey) {
			lp_vault.Transfer(cross(cur), user, amt64)
		} else {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}
}

func stageCollateralForTarget(cur realm, kind types.AssetKind, tokenKey string, targetAddr, adapterAddr address, amount uint64) {
	amt64 := mustInt64(amount)
	switch kind {
	case types.AssetNativeUgnot:
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, targetAddr, chain.Coins{{Denom: "ugnot", Amount: amt64}})
	case types.AssetGRC20:
		grc20reg.Approve(0, cur, tokenKey, targetAddr, amt64)
	case types.AssetCustomAdapter:
		spender := targetAddr
		if adapterAddr.IsValid() {
			spender = adapterAddr
		}
		if isSeniorPerpKey(tokenKey) {
			lp_vault.SeniorApprove(cross(cur), spender, amt64)
		} else if isJuniorPerpKey(tokenKey) {
			lp_vault.Approve(cross(cur), spender, amt64)
		} else {
			panic(types.ErrInvalidConfig)
		}
	default:
		panic(types.ErrInvalidConfig)
	}
}

// ---------------------------------------------------------------- FlashLoan Callback

func (r *routerReceiver) ReceiverAddress() address { return selfAddr }

func (r *routerReceiver) OnAstroFlashLoan(cur realm, initiator address, assetKey string, amount, fee uint64, _ string) error {
	if cur.Previous().Address() != core_v1.Address() || initiator != selfAddr || activeOp.kind == opNone {
		return types.ErrUnauthorized
	}
	coreAddr := core_v1.Address()
	deskAddr := swap_desk_v3.Address()

	switch activeOp.kind {
	case opLeverage:
		grc20reg.Approve(0, cur, assetKey, deskAddr, mustInt64(amount))
		swapped := swap_desk_v3.SwapAusdToAsset(cross(cur), activeOp.collAssetID, amount, activeOp.minCollSwapped, activeOp.packedObs)
		totalColl, okC := fp.AddU64(activeOp.userCollAmt, swapped)
		if !okC || totalColl == 0 {
			return types.ErrInvalidAmount
		}
		stageCollateralForTarget(cur, activeOp.collKind, activeOp.collTokenKey, coreAddr, adp_perp_lp_v2.Address(), totalColl)
		core_v1.SupplyCollateral(cross(cur), activeOp.marketID, totalColl, activeOp.user, "")
		needBorrow, okB := fp.AddU64(amount, fee)
		if !okB {
			return types.ErrInvalidAmount
		}
		borrowed, bShares := core_v1.Borrow(cross(cur), activeOp.marketID, needBorrow, activeOp.maxBorrowShares, activeOp.user, coreAddr, activeOp.packedObs)
		activeOp.outTotalColl = totalColl
		activeOp.outBorrowed = borrowed
		activeOp.outBorrowShares = bShares
		return nil

	case opDeleverage:
		grc20reg.Approve(0, cur, assetKey, coreAddr, mustInt64(amount))
		repaid, _ := core_v1.Repay(cross(cur), activeOp.marketID, 0, activeOp.repayShares, activeOp.user)
		core_v1.WithdrawCollateral(cross(cur), activeOp.marketID, activeOp.collToSwap, activeOp.user, selfAddr, activeOp.packedObs)

		needRepay, okR := fp.AddU64(amount, fee)
		capAusd, okCap := fp.MulDivUp(needRepay, 11_500, fp.BpsScale) // 1.15x cap blocks 5x desk latency-arb while allowing low-LTV unwinds
		if !okR || !okCap {
			return types.ErrInvalidAmount
		}
		swapColl := activeOp.collToSwap
		if qAusd, okQ := swap_desk_v3.QuoteAssetToAusd(activeOp.collAssetID, activeOp.collToSwap); okQ && qAusd > capAusd {
			if scaled, okSc := fp.MulDivUp(activeOp.collToSwap, capAusd, qAusd); okSc && scaled > 0 && scaled < activeOp.collToSwap {
				swapColl = scaled
			}
		}
		refundColl := activeOp.collToSwap - swapColl
		if refundColl > 0 {
			pushUserCollateral(cur, activeOp.collKind, activeOp.collTokenKey, activeOp.user, refundColl)
		}

		stageCollateralForTarget(cur, activeOp.collKind, activeOp.collTokenKey, deskAddr, address(""), swapColl)
		effMinOut := activeOp.minAusdOut
		if refundColl > 0 && effMinOut > needRepay {
			// When partial collateral is refunded unsold directly to user, ensure swapped portion still clears needRepay.
			effMinOut = needRepay
		}
		ausdOut := swap_desk_v3.SwapAssetToAusd(cross(cur), activeOp.collAssetID, swapColl, effMinOut, activeOp.packedObs)
		if ausdOut < needRepay || ausdOut > capAusd+1_000_000 {
			return types.ErrSlippageExceeded
		}
		grc20reg.Transfer(0, cur, assetKey, coreAddr, mustInt64(needRepay))
		surplus := ausdOut - needRepay
		if surplus > 0 {
			grc20reg.Transfer(0, cur, assetKey, activeOp.user, mustInt64(surplus))
		}
		activeOp.outRepaid = repaid
		activeOp.outSurplus = surplus
		return nil
	}

	return types.ErrInvalidConfig
}

// ---------------------------------------------------------------- 1-Click Entry Points

func LeverageLong(
	cur realm,
	marketID string,
	userCollAmt uint64,
	flashAusdAmt uint64,
	minCollSwapped uint64,
	maxBorrowShares uint64,
	packedObs string,
) (totalColl uint64, borrowed uint64, borrowShares uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	defer clearActiveOp()

	if paused {
		panic(types.ErrPaused)
	}
	if flashAusdAmt == 0 || marketID == "" {
		panic(types.ErrInvalidAmount)
	}
	mp, _, ok := core_v1.GetMarket(marketID)
	if !ok || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != ausd.RegistryKey {
		panic(types.ErrInvalidConfig)
	}

	user := cur.Previous().Address()
	pullUserCollateral(cur, mp.CollKind, mp.CollTokenKey, user, userCollAmt)

	activeOp = flashOp{
		kind:            opLeverage,
		user:            user,
		marketID:        marketID,
		collKind:        mp.CollKind,
		collAssetID:     mp.CollAssetID,
		collTokenKey:    mp.CollTokenKey,
		userCollAmt:     userCollAmt,
		minCollSwapped:  minCollSwapped,
		maxBorrowShares: maxBorrowShares,
		packedObs:       packedObs,
	}

	core_v1.FlashLoan(cross(cur), mp.LoanTokenKey, &routerReceiver{}, flashAusdAmt, "")
	lastLeverageAt.Set(user.String(), time.Now().Unix())

	totalColl = activeOp.outTotalColl
	borrowed = activeOp.outBorrowed
	borrowShares = activeOp.outBorrowShares
	totalLoopsCount++

	chain.Emit(
		"LeverageOpened",
		"market_id", marketID,
		"user", user.String(),
		"total_coll", strconv.FormatUint(totalColl, 10),
		"borrowed", strconv.FormatUint(borrowed, 10),
	)
	return totalColl, borrowed, borrowShares
}

func Deleverage(
	cur realm,
	marketID string,
	collToSwap uint64,
	repayShares uint64,
	minAusdOut uint64,
	packedObs string,
) (repaidAssets uint64, surplusAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	defer clearActiveOp()

	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if collToSwap == 0 || repayShares == 0 || marketID == "" {
		panic(types.ErrInvalidAmount)
	}

	core_v1.AccrueInterest(cross(cur), marketID)
	mp, st, ok := core_v1.GetMarket(marketID)
	if !ok || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != ausd.RegistryKey {
		panic(types.ErrInvalidConfig)
	}

	user := cur.Previous().Address()
	if minLoopCooldownSec > 0 {
		if lv := lastLeverageAt.Get(user.String()); lv != nil {
			if time.Now().Unix() < lv.(int64)+minLoopCooldownSec {
				panic(types.ErrPaused)
			}
		}
	}
	pos := core_v1.GetPosition(marketID, user)
	if pos.BorrowShares == 0 || collToSwap > pos.Collateral {
		panic(types.ErrInvalidAmount)
	}
	if repayShares > pos.BorrowShares {
		repayShares = pos.BorrowShares
	}

	var exactRepay uint64
	if repayShares == st.TotalBorrowShares {
		exactRepay = st.TotalBorrowAssets
	} else {
		var okA bool
		exactRepay, okA = math.ToAssetsUp(repayShares, st.TotalBorrowAssets, st.TotalBorrowShares)
		if !okA || exactRepay == 0 {
			panic(types.ErrZeroAssets)
		}
	}

	activeOp = flashOp{
		kind:         opDeleverage,
		user:         user,
		marketID:     marketID,
		collKind:     mp.CollKind,
		collAssetID:  mp.CollAssetID,
		collTokenKey: mp.CollTokenKey,
		collToSwap:   collToSwap,
		repayShares:  repayShares,
		minAusdOut:   minAusdOut,
		packedObs:    packedObs,
	}

	core_v1.FlashLoan(cross(cur), mp.LoanTokenKey, &routerReceiver{}, exactRepay, "")

	repaidAssets = activeOp.outRepaid
	surplusAusd = activeOp.outSurplus

	chain.Emit(
		"LeverageClosed",
		"market_id", marketID,
		"user", user.String(),
		"repaid", strconv.FormatUint(repaidAssets, 10),
		"surplus_ausd", strconv.FormatUint(surplusAusd, 10),
	)
	return repaidAssets, surplusAusd
}

func ExportRouterJSON() string {
	return `{"paused":` + strconv.FormatBool(paused) +
		`,"address":` + strconv.Quote(selfAddr.String()) +
		`,"core":` + strconv.Quote(core_v1.Address().String()) +
		`,"swap_desk":` + strconv.Quote(swap_desk_v3.Address().String()) +
		`,"total_loops":` + strconv.FormatUint(totalLoopsCount, 10) + `}`
}

func Render(_ string) string {
	return "# AstroLend 1-Click Leverage Router (`router_v3`)\n\n" +
		"- Address: `" + selfAddr.String() + "`\n" +
		"- Total Flash-Loops Executed: `" + strconv.FormatUint(totalLoopsCount, 10) + "`\n"
}
