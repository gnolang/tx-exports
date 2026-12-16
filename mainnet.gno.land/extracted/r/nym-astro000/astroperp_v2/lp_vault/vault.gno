// Package lp_vault provides dual-asset (aUSDC + native ugnot) custody, ALP LP shares,
// cooldown protection, insurance fund accounting, treasury rebalancing, and solvency reporting.
package lp_vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astroperp_v2/fp"
	"gno.land/p/nym-astro000/astroperp_v2/ledger"
	"gno.land/p/nym-astro000/astroperp_v2/math"
	"gno.land/p/nym-astro000/astroperp_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-astro000/astroperp_v2/oracle_adapter"
)

const (
	DefaultInitialAdmin          = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultMaxUtilizationBps     = uint64(8000) // 80.00%
	DefaultWithdrawCooldownSec   = int64(900)   // 15 minutes
	DefaultLPFeeBps              = uint64(20)   // 0.20%
	DefaultUgnotFactorBps        = uint64(8500) // 85.00%
	DefaultRebalanceDiscountBps  = uint64(50)   // 0.50%
	DefaultInsuranceShareBps     = uint64(1500) // 15.00% of fees
	DefaultProtocolFeeShareBps   = uint64(2500) // 25.00% of fees
	DefaultLossRebateShareBps    = uint64(500)  // 5.00% of aUSDC fees (leaving 55% to LP)
	DefaultSeniorFeeShareBps     = uint64(5000) // 0.50x TVL-weighted fee share vs Junior 1.0x
	DefaultSeniorPnLGainShareBps = uint64(3000) // 0.30x TVL-weighted PnL gain share vs Junior 1.0x
	DefaultMinJuniorRatioBps     = uint64(2000) // 20.00% min Junior buffer ratio vs total LP pool
)

var (
	ErrUnauthorized        = errors.New("lp_vault: unauthorized caller")
	ErrInvalidAddress      = errors.New("lp_vault: invalid address")
	ErrNoPendingAdmin      = errors.New("lp_vault: no pending admin")
	ErrPaused              = errors.New("lp_vault: vault is paused")
	ErrInvalidAmount       = errors.New("lp_vault: invalid amount")
	ErrInvalidConfig       = errors.New("lp_vault: invalid configuration")
	ErrCooldownActive      = errors.New("lp_vault: LP withdraw cooldown active")
	ErrUtilizationCap      = errors.New("lp_vault: withdrawal exceeds max pool utilization")
	ErrSlippageExceeded    = errors.New("lp_vault: output below minimum")
	ErrInsufficientPool    = errors.New("lp_vault: insufficient pool balance")
	ErrInsufficientMargin  = errors.New("lp_vault: insufficient margin bucket")
	ErrInsufficientPend    = errors.New("lp_vault: insufficient pending bucket")
	ErrInvariantBroken     = errors.New("lp_vault: balance invariant violated")
	ErrInvalidTranche      = errors.New("lp_vault: invalid tranche")
	ErrJuniorRatioBreached    = errors.New("lp_vault: junior cushion ratio below minimum")
	ErrUnpaidClaimsPending    = errors.New("lp_vault: unpaid trader profit claims pending")
	ErrTimelockRequired       = errors.New("lp_vault: timelock proposal required")
	ErrTimelockNotReady       = errors.New("lp_vault: timelock delay not elapsed")
	ErrTimelockNotFound       = errors.New("lp_vault: timelock proposal not found")
	ErrInitialDepositTooSmall = errors.New("lp_vault: initial deposit below minimum")
)

var (
	selfAddr  address
	alp       *ledger.Ledger
	alpSenior *ledger.Ledger

	admin        address
	pendingAdmin address
	guardian     address
	engineAddr   address
	paused       bool
	closeOnly    bool

	// Separate aUSDC accounting buckets (1e6 scale)
	lpPoolAusdc            uint64
	seniorPoolAusdc        uint64
	juniorPoolAusdc        uint64
	seniorDeficitAusdc     uint64
	juniorPnLDeficitAusdc  uint64
	traderMarginAusdc      uint64
	pendingCollateralAusdc uint64
	insuranceAusdc         uint64
	lossRebateAusdc        uint64
	protocolFeesAusdc      uint64
	claimableAusdc         uint64
	totalUnpaidClaimsAusdc uint64
	unpaidClaimsAusdc      avl.Tree // address.String() -> uint64

	// Separate native ugnot accounting buckets (1e6 scale)
	traderMarginUgnot      uint64
	pendingCollateralUgnot uint64
	treasuryUgnot          uint64
	insuranceUgnot         uint64
	protocolFeesUgnot      uint64
	ugnotReserveAusdc      uint64
	ugnotReserveTargetAusdc uint64
	maxUgnotOIBps          uint64
	maxTreasuryUgnot       uint64

	pendingLPDepositAusdc uint64
	pendingLPSharesJunior uint64
	pendingLPSharesSenior uint64
	escrowedLPJunior      avl.Tree // address.String() -> uint64
	escrowedLPSenior      avl.Tree // address.String() -> uint64

	// Risk, fee & two-tranche parameters
	maxUtilizationBps         uint64
	withdrawCooldownSec       int64
	seniorWithdrawCooldownSec int64
	lpFeeBps                  uint64
	ugnotFactorBps            uint64
	rebalanceDiscountBps      uint64
	insuranceShareBps         uint64
	protocolFeeShareBps       uint64
	lossRebateShareBps        uint64
	seniorFeeShareBps         uint64
	seniorPnLGainShareBps     uint64
	minJuniorRatioBps         uint64

	lastDepositAt       avl.Tree // address.String() -> int64 (Junior / ALP)
	lastDepositAtSenior avl.Tree // address.String() -> int64 (Senior / sALP)
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	alp = ledger.New("Astro LP", "ALP", 6)
	alpSenior = ledger.New("Astro LP Senior", "sALP", 6)

	maxUtilizationBps = DefaultMaxUtilizationBps
	withdrawCooldownSec = DefaultWithdrawCooldownSec
	seniorWithdrawCooldownSec = DefaultWithdrawCooldownSec
	lpFeeBps = DefaultLPFeeBps
	ugnotFactorBps = DefaultUgnotFactorBps
	rebalanceDiscountBps = DefaultRebalanceDiscountBps
	insuranceShareBps = DefaultInsuranceShareBps
	protocolFeeShareBps = DefaultProtocolFeeShareBps
	lossRebateShareBps = DefaultLossRebateShareBps
	seniorFeeShareBps = DefaultSeniorFeeShareBps
	seniorPnLGainShareBps = DefaultSeniorPnLGainShareBps
	minJuniorRatioBps = DefaultMinJuniorRatioBps
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(ErrUnauthorized)
	}
}

func assertEngine(cur realm) {
	if engineAddr == "" || cur.Previous().Address() != engineAddr {
		panic(ErrUnauthorized)
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

func minU64(a, b uint64) uint64 {
	if a < b {
		return a
	}
	return b
}

func satAdd64(a, b uint64) uint64 {
	if a > ^uint64(0)-b {
		return ^uint64(0)
	}
	return a + b
}

func addU64(a, b uint64) (uint64, bool) {
	if a > ^uint64(0)-b {
		return 0, false
	}
	return a + b, true
}

func recordDepositTime(addr address, ts int64) {
	if !addr.IsValid() || ts <= 0 {
		return
	}
	if alp.BalanceOf(addr) == 0 {
		lastDepositAt.Remove(addr.String())
		return
	}
	if prevRaw := lastDepositAt.Get(addr.String()); prevRaw != nil {
		if prevRaw.(int64) >= ts {
			return
		}
	}
	lastDepositAt.Set(addr.String(), ts)
}

func assertTransferCooldownElapsed(from address) {
	if withdrawCooldownSec <= 0 {
		return
	}
	if v := lastDepositAt.Get(from.String()); v != nil {
		if time.Now().Unix() < v.(int64)+withdrawCooldownSec {
			panic(ErrCooldownActive)
		}
	}
}

// --- Governance ---

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("AdminProposed", "current", admin.String(), "pending", candidate.String())
}

func AcceptAdmin(cur realm) {
	if pendingAdmin == "" {
		panic(ErrNoPendingAdmin)
	}
	caller := cur.Previous().Address()
	if caller != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminAccepted", "from", prev.String(), "to", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	pendingAdmin = ""
	chain.Emit("AdminProposalCancelled", "by", admin.String())
}

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := guardian
	guardian = addr
	chain.Emit("GuardianUpdated", "from", prev.String(), "to", addr.String())
}

func applyEngine(enginePkgAddr address) {
	if !enginePkgAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	engineAddr = enginePkgAddr
	chain.Emit("EngineSet", "engine", enginePkgAddr.String())
}

func SetEngine(cur realm, enginePkgAddr address) {
	assertAdmin(cur)
	assertNoTimelockRequired()
	applyEngine(enginePkgAddr)
}

func EmergencyPause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("EmergencyPaused", "by", cur.Previous().Address().String())
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
	chain.Emit("PausedSet", "paused", strconv.FormatBool(p))
}

func SetCloseOnly(cur realm, c bool) {
	assertAdmin(cur)
	closeOnly = c
	chain.Emit("CloseOnlySet", "close_only", strconv.FormatBool(c))
}

func validateRiskParams(
	maxUtilBps uint64,
	cooldownSec int64,
	lpFee uint64,
	ugnotFactor uint64,
	rebalanceDiscount uint64,
	insShare uint64,
	protShare uint64,
) {
	if maxUtilBps == 0 || maxUtilBps > fp.BpsScale || cooldownSec < 0 || cooldownSec > MaxWithdrawCooldownSec ||
		lpFee > 1000 || ugnotFactor > fp.BpsScale || rebalanceDiscount > 1000 ||
		insShare > fp.BpsScale || protShare > fp.BpsScale || insShare+protShare+lossRebateShareBps > fp.BpsScale {
		panic(ErrInvalidConfig)
	}
}

func applyRiskParams(
	maxUtilBps uint64,
	cooldownSec int64,
	lpFee uint64,
	ugnotFactor uint64,
	rebalanceDiscount uint64,
	insShare uint64,
	protShare uint64,
) {
	maxUtilizationBps = maxUtilBps
	withdrawCooldownSec = cooldownSec
	lpFeeBps = lpFee
	ugnotFactorBps = ugnotFactor
	rebalanceDiscountBps = rebalanceDiscount
	insuranceShareBps = insShare
	protocolFeeShareBps = protShare
	chain.Emit("VaultRiskUpdated", "max_util_bps", strconv.FormatUint(maxUtilBps, 10))
}

func SetRiskParams(
	cur realm,
	maxUtilBps uint64,
	cooldownSec int64,
	lpFee uint64,
	ugnotFactor uint64,
	rebalanceDiscount uint64,
	insShare uint64,
	protShare uint64,
) {
	assertAdmin(cur)
	assertNoTimelockRequired()
	validateRiskParams(maxUtilBps, cooldownSec, lpFee, ugnotFactor, rebalanceDiscount, insShare, protShare)
	applyRiskParams(maxUtilBps, cooldownSec, lpFee, ugnotFactor, rebalanceDiscount, insShare, protShare)
}

func SetLossRebateShare(cur realm, shareBps uint64) {
	assertAdmin(cur)
	if shareBps > fp.BpsScale || insuranceShareBps+protocolFeeShareBps+shareBps > fp.BpsScale {
		panic(ErrInvalidConfig)
	}
	lossRebateShareBps = shareBps
	chain.Emit("LossRebateShareUpdated", "loss_rebate_share_bps", strconv.FormatUint(shareBps, 10))
}

// --- ALP GRC20 Token Surface ---

func GetName() string               { return alp.Name() }
func GetSymbol() string             { return alp.Symbol() }
func GetDecimals() int              { return alp.Decimals() }
func TotalSupply() int64            { return alp.TotalSupply() }
func BalanceOf(owner address) int64 { return alp.BalanceOf(owner) }
func Allowance(o, s address) int64  { return alp.Allowance(o, s) }

func Transfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	if amount > 0 {
		assertTransferCooldownElapsed(from)
	}
	checkErr(alp.Transfer(from, to, amount))
	if alp.BalanceOf(from) == 0 && escrowedLPSharesOf(from, false) == 0 {
		lastDepositAt.Remove(from.String())
	}
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(alp.Approve(cur.Previous().Address(), spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	if amount > 0 {
		assertTransferCooldownElapsed(from)
	}
	checkErr(alp.TransferFrom(cur.Previous().Address(), from, to, amount))
	if alp.BalanceOf(from) == 0 && escrowedLPSharesOf(from, false) == 0 {
		lastDepositAt.Remove(from.String())
	}
}

// --- Engine-Only Custody & Settlement Hooks ---

func LockPendingAusdc(cur realm, trader address, amount uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	if amount == 0 {
		return
	}
	stableTransferFrom(cur, trader, selfAddr, int64(amount))
	pendingCollateralAusdc += amount
}

func RecordPendingUgnot(cur realm, amount uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	if amount == 0 {
		return
	}
	pendingCollateralUgnot += amount
	assertUgnotCoverage()
}

func RefundPending(cur realm, trader address, denom string, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if denom == types.CollateralAUSDC {
		if pendingCollateralAusdc < amount {
			panic(ErrInsufficientPend)
		}
		pendingCollateralAusdc -= amount
		stableTransfer(cur, trader, int64(amount))
		return
	}
	if denom == types.CollateralUGNOT {
		if pendingCollateralUgnot < amount {
			panic(ErrInsufficientPend)
		}
		pendingCollateralUgnot -= amount
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, trader, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
		return
	}
	panic(ErrInvalidConfig)
}

func PromotePendingToMargin(cur realm, denom string, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if denom == types.CollateralAUSDC {
		if pendingCollateralAusdc < amount {
			panic(ErrInsufficientPend)
		}
		pendingCollateralAusdc -= amount
		traderMarginAusdc += amount
		return
	}
	if denom == types.CollateralUGNOT {
		if pendingCollateralUgnot < amount {
			panic(ErrInsufficientPend)
		}
		pendingCollateralUgnot -= amount
		traderMarginUgnot += amount
		return
	}
	panic(ErrInvalidConfig)
}

func AddMarginAusdc(cur realm, trader address, amount uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	if amount == 0 {
		panic(ErrInvalidAmount)
	}
	stableTransferFrom(cur, trader, selfAddr, int64(amount))
	traderMarginAusdc += amount
}

func RecordMarginUgnot(cur realm, amount uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	if amount == 0 {
		panic(ErrInvalidAmount)
	}
	traderMarginUgnot += amount
	assertUgnotCoverage()
}

func ReleaseMargin(cur realm, trader address, denom string, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if denom == types.CollateralAUSDC {
		if traderMarginAusdc < amount {
			panic(ErrInsufficientMargin)
		}
		traderMarginAusdc -= amount
		stableTransfer(cur, trader, int64(amount))
		return
	}
	if denom == types.CollateralUGNOT {
		if traderMarginUgnot < amount {
			panic(ErrInsufficientMargin)
		}
		traderMarginUgnot -= amount
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, trader, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
		return
	}
	panic(ErrInvalidConfig)
}

func creditLossRebateAusdc(amount uint64) uint64 {
	if amount == 0 {
		return 0
	}
	if maxLossRebateAusdc == 0 {
		lossRebateAusdc += amount
		return amount
	}
	var room uint64
	if lossRebateAusdc < maxLossRebateAusdc {
		room = maxLossRebateAusdc - lossRebateAusdc
	}
	toRebate := minU64(amount, room)
	lossRebateAusdc += toRebate
	overflow := amount - toRebate
	if overflow > 0 {
		insuranceAusdc += overflow
	}
	return toRebate
}

func splitAusdcFee(amount uint64) {
	if amount == 0 {
		return
	}
	ins, ok1 := fp.MulDiv64Floor(amount, insuranceShareBps, fp.BpsScale)
	prot, ok2 := fp.MulDiv64Floor(amount, protocolFeeShareBps, fp.BpsScale)
	reb, ok3 := fp.MulDiv64Floor(amount, lossRebateShareBps, fp.BpsScale)
	if !ok1 || !ok2 || !ok3 || ins+prot+reb > amount {
		panic(ErrInvalidAmount)
	}
	lp := amount - ins - prot - reb
	insuranceAusdc += ins
	protocolFeesAusdc += prot
	creditLossRebateAusdc(reb)
	creditLPFee(lp)
}

func splitUgnotFee(amount uint64) {
	if amount == 0 {
		return
	}
	ins, ok1 := fp.MulDiv64Floor(amount, insuranceShareBps, fp.BpsScale)
	prot, ok2 := fp.MulDiv64Floor(amount, protocolFeeShareBps, fp.BpsScale)
	if !ok1 || !ok2 {
		panic(ErrInvalidAmount)
	}
	tres := amount - ins - prot
	insuranceUgnot += ins
	protocolFeesUgnot += prot
	treasuryUgnot += tres
}

func ChargeFeeAusdc(cur realm, fromMargin bool, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if fromMargin {
		if traderMarginAusdc < amount {
			panic(ErrInsufficientMargin)
		}
		traderMarginAusdc -= amount
	} else {
		if pendingCollateralAusdc < amount {
			panic(ErrInsufficientPend)
		}
		pendingCollateralAusdc -= amount
	}
	splitAusdcFee(amount)
}

// ChargeFundingAusdc routes positive accrued funding 100% into the LP pool without fee splitting.
func ChargeFundingAusdc(cur realm, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if traderMarginAusdc < amount {
		panic(ErrInsufficientMargin)
	}
	traderMarginAusdc -= amount
	creditLPPnL(amount)
}

// ChargeFundingUgnot routes positive accrued funding 100% into treasuryUgnot without fee splitting.
func ChargeFundingUgnot(cur realm, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if traderMarginUgnot < amount {
		panic(ErrInsufficientMargin)
	}
	traderMarginUgnot -= amount
	treasuryUgnot += amount
}

func ChargeFeeUgnot(cur realm, amount uint64) {
	assertEngine(cur)
	if amount == 0 {
		return
	}
	if traderMarginUgnot < amount {
		panic(ErrInsufficientMargin)
	}
	traderMarginUgnot -= amount
	splitUgnotFee(amount)
}

func i128MagToAusdcFloor(mag types_v2.U128) uint64 {
	if mag.Hi != 0 {
		return ^uint64(0)
	}
	return fp.Usd8ToTokens6Floor(mag.Lo)
}

func i128MagToAusdcCeil(mag types_v2.U128) uint64 {
	if mag.Hi != 0 {
		return ^uint64(0)
	}
	v, ok := fp.Usd8ToTokens6Ceil(mag.Lo)
	if !ok {
		return ^uint64(0)
	}
	return v
}

func i128MagToUgnotCeil(mag types_v2.U128, gnotPriceUSD uint64) uint64 {
	if mag.Hi != 0 {
		return ^uint64(0)
	}
	v, ok := math.UsdToCollateralCeil(types.CollateralUGNOT, mag.Lo, gnotPriceUSD)
	if !ok {
		return ^uint64(0)
	}
	return v
}

func recordUnpaidClaim(trader address, amount uint64) {
	if amount == 0 || !trader.IsValid() {
		return
	}
	var prev uint64
	if raw := unpaidClaimsAusdc.Get(trader.String()); raw != nil {
		prev = raw.(uint64)
	}
	unpaidClaimsAusdc.Set(trader.String(), satAdd64(prev, amount))
	totalUnpaidClaimsAusdc = satAdd64(totalUnpaidClaimsAusdc, amount)
	closeOnly = true
	chain.Emit(
		"UnpaidProfitRecorded",
		"trader", trader.String(),
		"amount_ausdc", strconv.FormatUint(amount, 10),
		"total_unpaid_ausdc", strconv.FormatUint(totalUnpaidClaimsAusdc, 10),
	)
}

func fundUnpaidClaims(amount uint64) uint64 {
	if amount == 0 || totalUnpaidClaimsAusdc <= claimableAusdc {
		return 0
	}
	need := totalUnpaidClaimsAusdc - claimableAusdc
	take := minU64(amount, need)
	claimableAusdc += take
	chain.Emit(
		"UnpaidClaimsFunded",
		"amount_ausdc", strconv.FormatUint(take, 10),
		"claimable_ausdc", strconv.FormatUint(claimableAusdc, 10),
		"total_unpaid_ausdc", strconv.FormatUint(totalUnpaidClaimsAusdc, 10),
	)
	return take
}

func debitBackstopForTraderProfit(rem uint64) uint64 {
	if rem == 0 {
		return 0
	}
	fromIns := minU64(rem, insuranceAusdc)
	insuranceAusdc -= fromIns
	rem -= fromIns
	fromReb := uint64(0)
	if rem > 0 {
		fromReb = minU64(rem, lossRebateAusdc)
		lossRebateAusdc -= fromReb
	}
	return fromIns + fromReb
}

func payAusdcProfit(cur realm, trader address, amount uint64) uint64 {
	if amount == 0 {
		return 0
	}
	fromLP := debitLPJuniorFirst(amount)
	fromBackstop := debitBackstopForTraderProfit(amount - fromLP)
	paid := fromLP + fromBackstop
	if paid > 0 {
		stableTransfer(cur, trader, int64(paid))
	}
	if paid < amount {
		recordUnpaidClaim(trader, amount-paid)
	}
	return paid
}

func payAusdcProfitUgnot(cur realm, trader address, amount uint64) uint64 {
	if amount == 0 {
		return 0
	}
	fromRes := minU64(amount, ugnotReserveAusdc)
	ugnotReserveAusdc -= fromRes
	rem := amount - fromRes
	fromLP := uint64(0)
	if rem > 0 {
		fromLP = debitLPJuniorFirst(rem)
		rem -= fromLP
	}
	fromBackstop := debitBackstopForTraderProfit(rem)
	paid := fromRes + fromLP + fromBackstop
	if paid > 0 {
		stableTransfer(cur, trader, int64(paid))
	}
	if paid < amount {
		recordUnpaidClaim(trader, amount-paid)
	}
	return paid
}

// SettlePnLAusdc settles an aUSDC-margined trade close or liquidation, keeping vault balances strictly conserved.
func SettlePnLAusdc(
	cur realm,
	trader address,
	marginToRelease uint64,
	netPnLUSD types_v2.I128,
	isLiquidation bool,
	liqBonusAusdc uint64,
	liquidator address,
) (badDebtAusdc uint64) {
	badDebtAusdc, _ = SettlePnLAusdcWithFee(cur, trader, marginToRelease, netPnLUSD, 0, isLiquidation, liqBonusAusdc, liquidator)
	return badDebtAusdc
}

// SettlePnLAusdcWithFee settles an aUSDC-margined trade close or liquidation, explicitly routing realized close/borrow
// fees through the protocol splitter (after LP principal & winning trader payout guarantees).
func SettlePnLAusdcWithFee(
	cur realm,
	trader address,
	marginToRelease uint64,
	preFeePnLUSD types_v2.I128,
	feeUSD uint64,
	isLiquidation bool,
	liqBonusAusdc uint64,
	liquidator address,
) (badDebtAusdc uint64, unpaidProfitAusdc uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	syncRebalanceVesting()
	if traderMarginAusdc < marginToRelease {
		panic(ErrInsufficientMargin)
	}
	netPnLUSD, ok := preFeePnLUSD.Sub(types_v2.I128FromUint64(feeUSD))
	if !ok {
		panic(ErrInvalidAmount)
	}
	traderMarginAusdc -= marginToRelease

	var feeAusdc uint64
	if feeUSD > 0 {
		feeAusdc = i128MagToAusdcCeil(types_v2.U128{Lo: feeUSD})
	}

	// Branch A: Trader ends net >= 0 (after fees)
	if !netPnLUSD.IsNeg() {
		netProfitTarget := i128MagToAusdcFloor(netPnLUSD.Mag)
		fromLP := debitLPJuniorFirst(netProfitTarget)
		fromBackstop := debitBackstopForTraderProfit(netProfitTarget - fromLP)
		paidProfit := fromLP + fromBackstop
		if paidProfit < netProfitTarget {
			unpaidProfitAusdc = netProfitTarget - paidProfit
			recordUnpaidClaim(trader, unpaidProfitAusdc)
		}
		totalAvail := marginToRelease + paidProfit
		if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusAusdc, totalAvail)
			if bonus > 0 {
				stableTransfer(cur, liquidator, int64(bonus))
				totalAvail -= bonus
			}
		}
		if totalAvail > 0 {
			stableTransfer(cur, trader, int64(totalAvail))
		}
		if unpaidProfitAusdc == 0 && feeAusdc > 0 {
			feeFromLP := debitLPFeeOrDivert(feeAusdc)
			splitAusdcFee(feeFromLP)
		}
		return 0, unpaidProfitAusdc
	}

	// Branch B: Trader was >= 0 before fee, turned net < 0 solely because of close/borrow fee
	if !preFeePnLUSD.IsNeg() {
		lossAusdc := i128MagToAusdcCeil(netPnLUSD.Mag)
		feeFromMargin := minU64(lossAusdc, marginToRelease)
		if lossAusdc <= marginToRelease {
			rem := marginToRelease - lossAusdc
			if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() {
				bonus := minU64(liqBonusAusdc, rem)
				if bonus > 0 {
					stableTransfer(cur, liquidator, int64(bonus))
					rem -= bonus
				}
			}
			if rem > 0 {
				stableTransfer(cur, trader, int64(rem))
			}
		} else if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() && insuranceAusdc > 0 {
			bonus := minU64(liqBonusAusdc, insuranceAusdc)
			if bonus > 0 {
				insuranceAusdc -= bonus
				stableTransfer(cur, liquidator, int64(bonus))
			}
		}
		var extraFromGross uint64
		if feeAusdc > lossAusdc {
			extraFromGross = debitLPFeeOrDivert(feeAusdc - lossAusdc)
		}
		splitAusdcFee(feeFromMargin + extraFromGross)
		return 0, 0
	}

	// Branch C: Trader was already losing before fees; recover LP principal first, then protocol fee from remaining margin.
	preFeeLossAusdc := i128MagToAusdcCeil(preFeePnLUSD.Mag)
	netLossAusdc := i128MagToAusdcCeil(netPnLUSD.Mag)
	var feeTarget uint64
	if netLossAusdc > preFeeLossAusdc {
		feeTarget = netLossAusdc - preFeeLossAusdc
	}

	toLP := minU64(preFeeLossAusdc, marginToRelease)
	creditLPPnL(toLP)
	remAfterLP := marginToRelease - toLP
	feePaid := minU64(feeTarget, remAfterLP)
	splitAusdcFee(feePaid)
	rem := remAfterLP - feePaid

	if netLossAusdc <= marginToRelease {
		if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusAusdc, rem)
			if bonus > 0 {
				stableTransfer(cur, liquidator, int64(bonus))
				rem -= bonus
			}
		}
		if rem > 0 {
			stableTransfer(cur, trader, int64(rem))
		}
		return 0, 0
	}

	// Underwater close: absorb remaining LP principal shortfall via InsuranceFund
	lpShortfall := preFeeLossAusdc - toLP
	fromIns := minU64(lpShortfall, insuranceAusdc)
	insuranceAusdc -= fromIns
	creditLPPnL(fromIns)
	badDebtAusdc = lpShortfall - fromIns

	if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() && insuranceAusdc > 0 {
		bonus := minU64(liqBonusAusdc, insuranceAusdc)
		if bonus > 0 {
			insuranceAusdc -= bonus
			stableTransfer(cur, liquidator, int64(bonus))
		}
	}
	return badDebtAusdc, 0
}

// SettlePnLUgnot settles a native ugnot-margined trade close or liquidation:
// profits pay out in aUSDC from LP pool while losses seize ugnot into treasuryUgnot.
func SettlePnLUgnot(
	cur realm,
	trader address,
	marginToRelease uint64,
	netPnLUSD types_v2.I128,
	gnotPriceUSD uint64,
	isLiquidation bool,
	liqBonusUgnot uint64,
	liquidator address,
) (seizedUgnot uint64, badDebtAusdc uint64) {
	seizedUgnot, badDebtAusdc, _ = SettlePnLUgnotWithFee(cur, trader, marginToRelease, netPnLUSD, 0, gnotPriceUSD, isLiquidation, liqBonusUgnot, liquidator)
	return seizedUgnot, badDebtAusdc
}

// SettlePnLUgnotWithFee settles a native ugnot-margined close/liquidation and routes realized fees
// through splitAusdcFee (when funded out of profit/LP) or splitUgnotFee (when seized from margin).
func SettlePnLUgnotWithFee(
	cur realm,
	trader address,
	marginToRelease uint64,
	preFeePnLUSD types_v2.I128,
	feeUSD uint64,
	gnotPriceUSD uint64,
	isLiquidation bool,
	liqBonusUgnot uint64,
	liquidator address,
) (seizedUgnot uint64, badDebtAusdc uint64, unpaidProfitAusdc uint64) {
	assertEngine(cur)
	if paused {
		panic(ErrPaused)
	}
	syncRebalanceVesting()
	netPnLUSD, ok := preFeePnLUSD.Sub(types_v2.I128FromUint64(feeUSD))
	if !ok {
		panic(ErrInvalidAmount)
	}
	if netPnLUSD.IsNeg() && gnotPriceUSD == 0 {
		panic(ErrInvalidAmount)
	}
	if traderMarginUgnot < marginToRelease {
		panic(ErrInsufficientMargin)
	}
	traderMarginUgnot -= marginToRelease

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)

	// Branch A: Trader ends net >= 0 (after fees)
	if !netPnLUSD.IsNeg() {
		remUgnot := marginToRelease
		if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusUgnot, remUgnot)
			if bonus > 0 {
				b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
				remUgnot -= bonus
			}
		}
		if remUgnot > 0 {
			b.SendCoins(selfAddr, trader, chain.Coins{{Denom: "ugnot", Amount: int64(remUgnot)}})
		}
		if netPnLUSD.IsPos() {
			netProfitTarget := i128MagToAusdcFloor(netPnLUSD.Mag)
			paid := payAusdcProfitUgnot(cur, trader, netProfitTarget)
			unpaidProfitAusdc = netProfitTarget - paid
		}
		if unpaidProfitAusdc == 0 && feeUSD > 0 {
			feeAusdc := i128MagToAusdcCeil(types_v2.U128{Lo: feeUSD})
			fromRes := minU64(feeAusdc, ugnotReserveAusdc)
			ugnotReserveAusdc -= fromRes
			fromLP := uint64(0)
			if feeAusdc > fromRes {
				fromLP = debitLPFeeOrDivert(feeAusdc - fromRes)
			}
			splitAusdcFee(fromRes + fromLP)
		}
		return 0, 0, unpaidProfitAusdc
	}

	// Branch B: Pre-fee >= 0, fee flips net PnL negative -> part of fee came from gross profit, rest seized in ugnot
	if !preFeePnLUSD.IsNeg() {
		lossUgnot := i128MagToUgnotCeil(netPnLUSD.Mag, gnotPriceUSD)
		feeFromMargin := minU64(lossUgnot, marginToRelease)
		splitUgnotFee(feeFromMargin)
		if lossUgnot <= marginToRelease {
			rem := marginToRelease - feeFromMargin
			if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() {
				bonus := minU64(liqBonusUgnot, rem)
				if bonus > 0 {
					b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
					rem -= bonus
				}
			}
			if rem > 0 {
				b.SendCoins(selfAddr, trader, chain.Coins{{Denom: "ugnot", Amount: int64(rem)}})
			}
		} else if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() && insuranceUgnot > 0 {
			bonus := minU64(liqBonusUgnot, insuranceUgnot)
			if bonus > 0 {
				insuranceUgnot -= bonus
				b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
			}
		}
		if preFeePnLUSD.IsPos() {
			grossAusdc := i128MagToAusdcFloor(preFeePnLUSD.Mag)
			fromRes := minU64(grossAusdc, ugnotReserveAusdc)
			ugnotReserveAusdc -= fromRes
			fromLP := uint64(0)
			if grossAusdc > fromRes {
				fromLP = debitLPFeeOrDivert(grossAusdc - fromRes)
			}
			splitAusdcFee(fromRes + fromLP)
		}
		return feeFromMargin, 0, 0
	}

	// Branch C: Pre-fee already negative -> seize principal loss to treasuryUgnot first, then fee to splitUgnotFee
	preFeeLossUgnot := i128MagToUgnotCeil(preFeePnLUSD.Mag, gnotPriceUSD)
	netLossUgnot := i128MagToUgnotCeil(netPnLUSD.Mag, gnotPriceUSD)
	var feeTargetUgnot uint64
	if netLossUgnot > preFeeLossUgnot {
		feeTargetUgnot = netLossUgnot - preFeeLossUgnot
	}

	toTreasury := minU64(preFeeLossUgnot, marginToRelease)
	treasuryUgnot += toTreasury
	feePaidUgnot := minU64(feeTargetUgnot, marginToRelease-toTreasury)
	splitUgnotFee(feePaidUgnot)
	seizedUgnot = toTreasury + feePaidUgnot

	if netLossUgnot <= marginToRelease {
		rem := marginToRelease - seizedUgnot
		if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusUgnot, rem)
			if bonus > 0 {
				b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
				rem -= bonus
			}
		}
		if rem > 0 {
			b.SendCoins(selfAddr, trader, chain.Coins{{Denom: "ugnot", Amount: int64(rem)}})
		}
		return seizedUgnot, 0, 0
	}

	// Underwater close
	shortfallUgnot := preFeeLossUgnot - toTreasury
	var shortfallAusdc uint64
	if shortfallUSD, ok := fp.MulDiv64Ceil(shortfallUgnot, gnotPriceUSD, fp.TokenScale); ok {
		if s, ok2 := fp.Usd8ToTokens6Ceil(shortfallUSD); ok2 {
			shortfallAusdc = s
		} else {
			shortfallAusdc = ^uint64(0)
		}
	} else {
		shortfallAusdc = ^uint64(0)
	}
	fromRes := minU64(shortfallAusdc, ugnotReserveAusdc)
	ugnotReserveAusdc -= fromRes
	remShortfall := shortfallAusdc - fromRes
	fromIns := minU64(remShortfall, insuranceAusdc)
	insuranceAusdc -= fromIns
	covered := fromRes + fromIns
	if covered > 0 {
		creditLPPnL(covered)
	}
	badDebtAusdc = shortfallAusdc - covered

	if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() && insuranceUgnot > 0 {
		bonus := minU64(liqBonusUgnot, insuranceUgnot)
		if bonus > 0 {
			insuranceUgnot -= bonus
			b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
		}
	}
	return seizedUgnot, badDebtAusdc, 0
}

// PoolEquityUSD returns max(0, Tokens6ToUsd8(lpPoolAusdc) - netTraderUPnLUSD) in 1e8 USD scale.
func PoolEquityUSD(netTraderUPnLUSD types_v2.I128) uint64 {
	lpUSD, ok := fp.Tokens6ToUsd8(lpPoolAusdc)
	if !ok {
		return 0
	}
	eq, ok := types_v2.I128FromUint64(lpUSD).Sub(netTraderUPnLUSD)
	if !ok || !eq.IsPos() || eq.Mag.Hi != 0 {
		return 0
	}
	return eq.Mag.Lo
}

// MintLP deposits aUSDC into the LP pool and mints ALP (Junior tranche) shares at Junior NAV.
func MintLP(cur realm, provider address, amountAusdc uint64, netTraderUPnLUSD types_v2.I128) uint64 {
	assertEngine(cur)
	return mintLPInternal(cur, provider, types.TrancheJunior, amountAusdc, 0, netTraderUPnLUSD, false)
}

// BurnLP burns ALP (Junior tranche) shares and returns aUSDC subject to cooldown, utilization, and cushion guards.
func BurnLP(
	cur realm,
	provider address,
	shares uint64,
	minOutAusdc uint64,
	netTraderUPnLUSD types_v2.I128,
	totalReservedUSD uint64,
) uint64 {
	assertEngine(cur)
	if totalUnpaidClaimsAusdc > claimableAusdc {
		panic(ErrUnpaidClaimsPending)
	}
	return burnLPInternal(cur, provider, types.TrancheJunior, shares, minOutAusdc, netTraderUPnLUSD, totalReservedUSD, false)
}

// --- Track C Public Methods: Treasury Rebalance, Insurance Seeding & Solvency ---

// BuyTreasuryUgnot swaps trader-supplied aUSDC for seized treasury ugnot at a small discount using fresh GNOT/USD.
func BuyTreasuryUgnot(cur realm, ausdcAmount, minUgnotOut uint64, packedGnotObs string) uint64 {
	if paused {
		panic(ErrPaused)
	}
	if ausdcAmount == 0 || treasuryUgnot == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0)

	// Discounted price = oraclePrice * (10000 - rebalanceDiscountBps) / 10000
	discBps := fp.BpsScale - rebalanceDiscountBps
	discPrice, ok := fp.MulDiv64Ceil(pd.Price, discBps, fp.BpsScale)
	if !ok || discPrice == 0 {
		panic(ErrInvalidAmount)
	}
	usdIn, ok := fp.Tokens6ToUsd8(ausdcAmount)
	if !ok {
		panic(ErrInvalidAmount)
	}
	ugnotOut, ok := fp.MulDiv64Floor(usdIn, fp.TokenScale, discPrice)
	if !ok || ugnotOut == 0 {
		panic(ErrInvalidAmount)
	}
	if ugnotOut > treasuryUgnot {
		panic(ErrInsufficientPool)
	}
	if ugnotOut < minUgnotOut {
		panic(ErrSlippageExceeded)
	}

	stableTransferFrom(cur, caller, selfAddr, int64(ausdcAmount))
	rem := ausdcAmount
	rem -= fundUnpaidClaims(rem)
	if rem > 0 && ugnotReserveAusdc < ugnotReserveTargetAusdc {
		need := ugnotReserveTargetAusdc - ugnotReserveAusdc
		toRes := minU64(rem, need)
		ugnotReserveAusdc += toRes
		rem -= toRes
	}
	if rem > 0 {
		creditRebalanceSurplus(rem)
	}
	treasuryUgnot -= ugnotOut

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, caller, chain.Coins{{Denom: "ugnot", Amount: int64(ugnotOut)}})

	chain.Emit(
		"TreasuryRebalanced",
		"buyer", caller.String(),
		"ausdc_in", strconv.FormatUint(ausdcAmount, 10),
		"ugnot_out", strconv.FormatUint(ugnotOut, 10),
		"gnot_price", strconv.FormatUint(pd.Price, 10),
	)
	return ugnotOut
}

// RebalanceInsuranceUgnot swaps aUSDC for seized insurance ugnot at a small discount so
// insuranceUgnot can backstop aUSDC bad debt instead of remaining stranded.
func RebalanceInsuranceUgnot(cur realm, ausdcAmount, minUgnotOut uint64, packedGnotObs string) uint64 {
	if paused {
		panic(ErrPaused)
	}
	if ausdcAmount == 0 || insuranceUgnot == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	pd := oracle_adapter.VerifyLatestOrNewer(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0)

	discBps := fp.BpsScale - rebalanceDiscountBps
	discPrice, ok := fp.MulDiv64Ceil(pd.Price, discBps, fp.BpsScale)
	if !ok || discPrice == 0 {
		panic(ErrInvalidAmount)
	}
	usdIn, ok := fp.Tokens6ToUsd8(ausdcAmount)
	if !ok {
		panic(ErrInvalidAmount)
	}
	ugnotOut, ok := fp.MulDiv64Floor(usdIn, fp.TokenScale, discPrice)
	if !ok || ugnotOut == 0 {
		panic(ErrInvalidAmount)
	}
	if ugnotOut > insuranceUgnot {
		panic(ErrInsufficientPool)
	}
	if ugnotOut < minUgnotOut {
		panic(ErrSlippageExceeded)
	}

	stableTransferFrom(cur, caller, selfAddr, int64(ausdcAmount))
	rem := ausdcAmount
	rem -= fundUnpaidClaims(rem)
	if rem > 0 {
		insuranceAusdc += rem
	}
	insuranceUgnot -= ugnotOut

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, caller, chain.Coins{{Denom: "ugnot", Amount: int64(ugnotOut)}})

	chain.Emit(
		"InsuranceRebalanced",
		"buyer", caller.String(),
		"ausdc_in", strconv.FormatUint(ausdcAmount, 10),
		"ugnot_out", strconv.FormatUint(ugnotOut, 10),
		"gnot_price", strconv.FormatUint(pd.Price, 10),
	)
	return ugnotOut
}

// SetUgnotRiskConfig configures global ugnot collateral caps and reserve refill target.
func SetUgnotRiskConfig(cur realm, maxOIBps, reserveTargetAusdc, maxTreasuryUgnotCap uint64) {
	assertAdmin(cur)
	if maxOIBps > fp.BpsScale {
		panic(ErrInvalidConfig)
	}
	maxUgnotOIBps = maxOIBps
	ugnotReserveTargetAusdc = reserveTargetAusdc
	maxTreasuryUgnot = maxTreasuryUgnotCap
	chain.Emit(
		"UgnotRiskConfigUpdated",
		"max_ugnot_oi_bps", strconv.FormatUint(maxOIBps, 10),
		"ugnot_reserve_target_ausdc", strconv.FormatUint(reserveTargetAusdc, 10),
		"max_treasury_ugnot", strconv.FormatUint(maxTreasuryUgnotCap, 10),
	)
}

// SeedUgnotReserve lets anyone contribute aUSDC into the ring-fenced ugnot-margin payout reserve.
func SeedUgnotReserve(cur realm, amountAusdc uint64) {
	if paused {
		panic(ErrPaused)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	stableTransferFrom(cur, caller, selfAddr, int64(amountAusdc))
	ugnotReserveAusdc += amountAusdc
	chain.Emit("UgnotReserveSeeded", "from", caller.String(), "amount_ausdc", strconv.FormatUint(amountAusdc, 10))
}

func applyWithdrawUgnotReserve(cur realm, to address, amountAusdc uint64) {
	if totalUnpaidClaimsAusdc > claimableAusdc {
		panic(ErrUnpaidClaimsPending)
	}
	if !to.IsValid() {
		panic(ErrInvalidAddress)
	}
	if amountAusdc == 0 || amountAusdc > ugnotReserveAusdc {
		panic(ErrInsufficientPool)
	}
	ugnotReserveAusdc -= amountAusdc
	stableTransfer(cur, to, int64(amountAusdc))
	chain.Emit("UgnotReserveWithdrawn", "to", to.String(), "amount_ausdc", strconv.FormatUint(amountAusdc, 10))
}

// WithdrawUgnotReserve lets admin withdraw excess ugnot reserve when no unpaid trader claims exist.
func WithdrawUgnotReserve(cur realm, to address, amountAusdc uint64) {
	assertAdmin(cur)
	assertNoTimelockRequired()
	applyWithdrawUgnotReserve(cur, to, amountAusdc)
}

// SeedInsurance lets anyone contribute aUSDC into the InsuranceFund.
func SeedInsurance(cur realm, amountAusdc uint64) {
	if paused {
		panic(ErrPaused)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	stableTransferFrom(cur, caller, selfAddr, int64(amountAusdc))
	insuranceAusdc += amountAusdc
	chain.Emit("InsuranceSeeded", "from", caller.String(), "amount_ausdc", strconv.FormatUint(amountAusdc, 10))
}

// SeedLossRebate lets anyone contribute aUSDC directly into the Skew Loss Rebate Pool.
func SeedLossRebate(cur realm, amountAusdc uint64) {
	if paused {
		panic(ErrPaused)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	stableTransferFrom(cur, caller, selfAddr, int64(amountAusdc))
	creditLossRebateAusdc(amountAusdc)
	chain.Emit("LossRebateSeeded", "from", caller.String(), "amount_ausdc", strconv.FormatUint(amountAusdc, 10))
}

// SeedClaimReserve funds pending unpaid trader profit claims first and routes any excess into InsuranceFund.
func SeedClaimReserve(cur realm, amountAusdc uint64) {
	if paused {
		panic(ErrPaused)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	stableTransferFrom(cur, caller, selfAddr, int64(amountAusdc))
	funded := fundUnpaidClaims(amountAusdc)
	rem := amountAusdc - funded
	if rem > 0 {
		insuranceAusdc += rem
	}
	chain.Emit(
		"ClaimReserveSeeded",
		"from", caller.String(),
		"funded_ausdc", strconv.FormatUint(funded, 10),
		"excess_insurance_ausdc", strconv.FormatUint(rem, 10),
	)
}

// ClaimUnpaidProfit lets a trader claim funded unpaid profit IOUs once vault liquidity recovers.
func ClaimUnpaidProfit(cur realm, maxAmount uint64) uint64 {
	if paused {
		panic(ErrPaused)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	raw := unpaidClaimsAusdc.Get(caller.String())
	if raw == nil {
		panic(ErrInsufficientPool)
	}
	owed := raw.(uint64)
	payout := minU64(owed, claimableAusdc)
	if maxAmount > 0 && maxAmount < payout {
		payout = maxAmount
	}
	if payout == 0 {
		panic(ErrInsufficientPool)
	}
	remOwed := owed - payout
	if remOwed == 0 {
		unpaidClaimsAusdc.Remove(caller.String())
	} else {
		unpaidClaimsAusdc.Set(caller.String(), remOwed)
	}
	totalUnpaidClaimsAusdc -= payout
	claimableAusdc -= payout
	stableTransfer(cur, caller, int64(payout))
	chain.Emit(
		"UnpaidProfitClaimed",
		"trader", caller.String(),
		"payout_ausdc", strconv.FormatUint(payout, 10),
		"remaining_owed_ausdc", strconv.FormatUint(remOwed, 10),
	)
	return payout
}

// DivertLPToLossRebate transfers a portion of positive skew funding collected in LP pool
// into the ring-fenced lossRebateAusdc bucket without inflating juniorPnLDeficitAusdc.
func DivertLPToLossRebate(cur realm, amountAusdc uint64) uint64 {
	assertEngine(cur)
	if amountAusdc == 0 || lpPoolAusdc == 0 {
		return 0
	}
	moved := debitLPFeeOrDivert(amountAusdc)
	credited := creditLossRebateAusdc(moved)
	chain.Emit("LossRebateFunded", "source", "funding_split", "amount_ausdc", strconv.FormatUint(credited, 10))
	return credited
}

// PayLossRebateAusdc pays counter-skew maker or realized-loss rebates strictly out of lossRebateAusdc.
func PayLossRebateAusdc(cur realm, trader address, amountAusdc uint64) uint64 {
	assertEngine(cur)
	if amountAusdc == 0 || lossRebateAusdc == 0 || !trader.IsValid() {
		return 0
	}
	paid := minU64(amountAusdc, lossRebateAusdc)
	lossRebateAusdc -= paid
	stableTransfer(cur, trader, int64(paid))
	chain.Emit("LossRebatePaid", "trader", trader.String(), "amount_ausdc", strconv.FormatUint(paid, 10))
	return paid
}

func WithdrawProtocolFees(cur realm, to address, ausdcAmt, ugnotAmt uint64) {
	assertAdmin(cur)
	if !to.IsValid() {
		panic(ErrInvalidAddress)
	}
	if ausdcAmt > protocolFeesAusdc || ugnotAmt > protocolFeesUgnot {
		panic(ErrInsufficientPool)
	}
	if ausdcAmt > 0 {
		protocolFeesAusdc -= ausdcAmt
		stableTransfer(cur, to, int64(ausdcAmt))
	}
	if ugnotAmt > 0 {
		protocolFeesUgnot -= ugnotAmt
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: int64(ugnotAmt)}})
	}
	chain.Emit("ProtocolFeesWithdrawn", "to", to.String(), "ausdc", strconv.FormatUint(ausdcAmt, 10), "ugnot", strconv.FormatUint(ugnotAmt, 10))
}

func assertUgnotCoverage() {
	ro := banker.NewReadonlyBanker()
	actual := ro.GetCoins(selfAddr).AmountOf("ugnot")
	needed := traderMarginUgnot + pendingCollateralUgnot + treasuryUgnot + insuranceUgnot + protocolFeesUgnot
	if actual < 0 || uint64(actual) < needed {
		panic(ErrInvariantBroken)
	}
}

// CheckInvariants verifies strict balance conservation for both aUSDC and native ugnot.
func CheckInvariants() error {
	if seniorPoolAusdc+juniorPoolAusdc != lpPoolAusdc {
		return ErrInvariantBroken
	}
	if claimableAusdc > totalUnpaidClaimsAusdc {
		return ErrInvariantBroken
	}
	ausdcBal := stableBalanceOf(selfAddr)
	expectedAusdc := lpPoolAusdc + traderMarginAusdc + pendingCollateralAusdc + insuranceAusdc + lossRebateAusdc + protocolFeesAusdc + claimableAusdc + ugnotReserveAusdc + pendingLPDepositAusdc + pendingRebalanceAusdc
	if ausdcBal < 0 || uint64(ausdcBal) < expectedAusdc {
		return ErrInvariantBroken
	}
	if alp.BalanceOf(selfAddr) < int64(pendingLPSharesJunior) || alpSenior.BalanceOf(selfAddr) < int64(pendingLPSharesSenior) {
		return ErrInvariantBroken
	}
	ro := banker.NewReadonlyBanker()
	ugnotBal := ro.GetCoins(selfAddr).AmountOf("ugnot")
	expectedUgnot := traderMarginUgnot + pendingCollateralUgnot + treasuryUgnot + insuranceUgnot + protocolFeesUgnot
	if ugnotBal < 0 || uint64(ugnotBal) < expectedUgnot {
		return ErrInvariantBroken
	}
	return nil
}

// GetSolvencySnapshot builds a Proof-of-Solvency snapshot (1e8 USD precision) compatible with Astro PoR.
func GetSolvencySnapshot(netTraderUPnLUSD types_v2.I128, gnotPriceUSD uint64) types.SolvencySnapshot {
	ausdcTotal := lpPoolAusdc + traderMarginAusdc + pendingCollateralAusdc + insuranceAusdc + lossRebateAusdc + protocolFeesAusdc + claimableAusdc + ugnotReserveAusdc + pendingLPDepositAusdc + pendingRebalanceAusdc
	ausdcUSD, _ := fp.Tokens6ToUsd8(ausdcTotal)

	ugnotTotal := traderMarginUgnot + pendingCollateralUgnot + treasuryUgnot + insuranceUgnot + protocolFeesUgnot
	ugnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, ugnotTotal, gnotPriceUSD)

	totalAssetsUSD := satAdd64(ausdcUSD, ugnotUSD)

	mAusdcUSD, _ := fp.Tokens6ToUsd8(traderMarginAusdc)
	mUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, traderMarginUgnot, gnotPriceUSD)
	traderMarginsUSD := satAdd64(mAusdcUSD, mUgnotUSD)

	effectiveUPnL := netTraderUPnLUSD
	if effectiveUPnL.IsNeg() {
		maxLoss := types_v2.U128{Lo: traderMarginsUSD}
		if effectiveUPnL.Mag.Cmp(maxLoss) > 0 {
			effectiveUPnL = types_v2.I128FromU128(maxLoss, true)
		}
	}
	poolEqUSD := PoolEquityUSD(effectiveUPnL)
	srPoolUSD, _ := fp.Tokens6ToUsd8(seniorPoolAusdc)
	jrPoolUSD, _ := fp.Tokens6ToUsd8(juniorPoolAusdc)

	var traderLiabUSD uint64
	if tLiab, ok := types_v2.I128FromUint64(traderMarginsUSD).Add(netTraderUPnLUSD); !ok && netTraderUPnLUSD.IsPos() {
		traderLiabUSD = ^uint64(0)
	} else if ok && tLiab.IsPos() {
		if tLiab.Mag.Hi != 0 {
			traderLiabUSD = ^uint64(0)
		} else {
			traderLiabUSD = tLiab.Mag.Lo
		}
	}

	pAusdcUSD, _ := fp.Tokens6ToUsd8(pendingCollateralAusdc)
	pLPAusdcUSD, _ := fp.Tokens6ToUsd8(pendingLPDepositAusdc)
	pUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, pendingCollateralUgnot, gnotPriceUSD)
	iAusdcUSD, _ := fp.Tokens6ToUsd8(insuranceAusdc)
	iUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, insuranceUgnot, gnotPriceUSD)
	rAusdcUSD, _ := fp.Tokens6ToUsd8(lossRebateAusdc)
	cAusdcUSD, _ := fp.Tokens6ToUsd8(totalUnpaidClaimsAusdc)
	fAusdcUSD, _ := fp.Tokens6ToUsd8(protocolFeesAusdc)
	fUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, protocolFeesUgnot, gnotPriceUSD)
	vestAusdcUSD, _ := fp.Tokens6ToUsd8(pendingRebalanceAusdc)

	liabilities := satAdd64(poolEqUSD, traderLiabUSD)
	liabilities = satAdd64(liabilities, pAusdcUSD)
	liabilities = satAdd64(liabilities, pLPAusdcUSD)
	liabilities = satAdd64(liabilities, pUgnotUSD)
	liabilities = satAdd64(liabilities, rAusdcUSD)
	liabilities = satAdd64(liabilities, cAusdcUSD)
	liabilities = satAdd64(liabilities, fAusdcUSD)
	liabilities = satAdd64(liabilities, fUgnotUSD)
	liabilities = satAdd64(liabilities, vestAusdcUSD)
	var backingBps uint64 = fp.BpsScale
	if liabilities > 0 {
		if b, ok := fp.MulDiv64Floor(totalAssetsUSD, fp.BpsScale, liabilities); ok {
			backingBps = b
		}
	}

	return types.SolvencySnapshot{
		TotalAssetsUSD:      totalAssetsUSD,
		PoolEquityUSD:       poolEqUSD,
		TotalLiabilitiesUSD: liabilities,
		SeniorPoolUSD:       srPoolUSD,
		JuniorPoolUSD:       jrPoolUSD,
		UnpaidClaimsUSD:     cAusdcUSD,
		TraderMarginsUSD:    traderMarginsUSD,
		PendingUSD:          pAusdcUSD + pLPAusdcUSD + pUgnotUSD,
		InsuranceUSD:        iAusdcUSD + iUgnotUSD,
		LossRebateUSD:       rAusdcUSD,
		ProtocolFeesUSD:     fAusdcUSD + fUgnotUSD,
		NetTraderUPnLUSD:    netTraderUPnLUSD,
		TreasuryUgnot:       treasuryUgnot,
		BackingRatioBps:     backingBps,
		Timestamp:           time.Now().Unix(),
		BlockHeight:         runtime.ChainHeight(),
	}
}

func ExportSolvencyJSON(netTraderUPnLUSD int64, gnotPriceUSD uint64) string {
	snap := GetSolvencySnapshot(types_v2.I128FromInt64(netTraderUPnLUSD), gnotPriceUSD)
	var b strings.Builder
	types.WriteSolvencyJSON(&b, snap)
	return b.String()
}

// --- Read-Only State Accessors ---

func Admin() address                 { return admin }
func SelfAddress() address           { return selfAddr }
func PendingAdmin() address          { return pendingAdmin }
func Guardian() address              { return guardian }
func Engine() address                { return engineAddr }
func IsPaused() bool                 { return paused }
func IsCloseOnly() bool              { return closeOnly }
func MaxUtilizationBps() uint64      { return maxUtilizationBps }
func WithdrawCooldownSec() int64     { return withdrawCooldownSec }
func LPFeeBps() uint64               { return lpFeeBps }
func UgnotFactorBps() uint64         { return ugnotFactorBps }
func RebalanceDiscountBps() uint64   { return rebalanceDiscountBps }
func LPPoolAusdc() uint64            { return lpPoolAusdc }
func TraderMarginAusdc() uint64      { return traderMarginAusdc }
func PendingCollateralAusdc() uint64 { return pendingCollateralAusdc }
func InsuranceAusdc() uint64         { return insuranceAusdc }
func LossRebateAusdc() uint64        { return lossRebateAusdc }
func LossRebateShareBps() uint64     { return lossRebateShareBps }
func ProtocolFeesAusdc() uint64      { return protocolFeesAusdc }
func ProtocolFeesUgnot() uint64      { return protocolFeesUgnot }
func TreasuryUgnot() uint64          { return treasuryUgnot }
func TotalUnpaidClaimsAusdc() uint64  { return totalUnpaidClaimsAusdc }
func ClaimableAusdc() uint64          { return claimableAusdc }
func UgnotReserveAusdc() uint64       { return ugnotReserveAusdc }
func UgnotReserveTargetAusdc() uint64 { return ugnotReserveTargetAusdc }
func MaxUgnotOIBps() uint64           { return maxUgnotOIBps }
func MaxTreasuryUgnot() uint64        { return maxTreasuryUgnot }
func PendingLPDepositAusdc() uint64   { return pendingLPDepositAusdc }
func PendingLPSharesJunior() uint64   { return pendingLPSharesJunior }
func PendingLPSharesSenior() uint64   { return pendingLPSharesSenior }

func UnpaidClaimOf(addr address) uint64 {
	if !addr.IsValid() {
		return 0
	}
	v := unpaidClaimsAusdc.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func LastDepositTime(addr address) int64 {
	if !addr.IsValid() {
		return 0
	}
	v := lastDepositAt.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func ExportVaultJSON(addrStr string) string {
	var userALP int64
	var userLastDep int64
	var userSALP int64
	var userSeniorLastDep int64
	if addrStr != "" {
		a := address(addrStr)
		if a.IsValid() {
			userALP = alp.BalanceOf(a)
			userLastDep = LastDepositTime(a)
			userSALP = alpSenior.BalanceOf(a)
			userSeniorLastDep = SeniorLastDepositTime(a)
		}
	}
	var b strings.Builder
	b.WriteString(`{"self_address":"`)
	b.WriteString(types_v2.EscapeJSON(selfAddr.String()))
	b.WriteString(`","paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"close_only":`)
	b.WriteString(strconv.FormatBool(closeOnly))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`","guardian":"`)
	b.WriteString(types_v2.EscapeJSON(guardian.String()))
	b.WriteString(`","engine":"`)
	b.WriteString(types_v2.EscapeJSON(engineAddr.String()))
	b.WriteString(`","alp_total_supply":`)
	b.WriteString(strconv.FormatInt(alp.TotalSupply(), 10))
	b.WriteString(`,"salp_total_supply":`)
	b.WriteString(strconv.FormatInt(alpSenior.TotalSupply(), 10))
	b.WriteString(`,"lp_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(lpPoolAusdc, 10))
	b.WriteString(`,"senior_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(seniorPoolAusdc, 10))
	b.WriteString(`,"junior_pool_ausdc":`)
	b.WriteString(strconv.FormatUint(juniorPoolAusdc, 10))
	b.WriteString(`,"senior_fee_share_bps":`)
	b.WriteString(strconv.FormatUint(seniorFeeShareBps, 10))
	b.WriteString(`,"senior_pnl_gain_share_bps":`)
	b.WriteString(strconv.FormatUint(seniorPnLGainShareBps, 10))
	b.WriteString(`,"min_junior_ratio_bps":`)
	b.WriteString(strconv.FormatUint(minJuniorRatioBps, 10))
	b.WriteString(`,"senior_withdraw_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(seniorWithdrawCooldownSec, 10))
	b.WriteString(`,"trader_margin_ausdc":`)
	b.WriteString(strconv.FormatUint(traderMarginAusdc, 10))
	b.WriteString(`,"pending_ausdc":`)
	b.WriteString(strconv.FormatUint(pendingCollateralAusdc, 10))
	b.WriteString(`,"insurance_ausdc":`)
	b.WriteString(strconv.FormatUint(insuranceAusdc, 10))
	b.WriteString(`,"loss_rebate_ausdc":`)
	b.WriteString(strconv.FormatUint(lossRebateAusdc, 10))
	b.WriteString(`,"loss_rebate_share_bps":`)
	b.WriteString(strconv.FormatUint(lossRebateShareBps, 10))
	b.WriteString(`,"protocol_fee_share_bps":`)
	b.WriteString(strconv.FormatUint(protocolFeeShareBps, 10))
	b.WriteString(`,"insurance_share_bps":`)
	b.WriteString(strconv.FormatUint(insuranceShareBps, 10))
	b.WriteString(`,"protocol_fees_ausdc":`)
	b.WriteString(strconv.FormatUint(protocolFeesAusdc, 10))
	b.WriteString(`,"trader_margin_ugnot":`)
	b.WriteString(strconv.FormatUint(traderMarginUgnot, 10))
	b.WriteString(`,"pending_ugnot":`)
	b.WriteString(strconv.FormatUint(pendingCollateralUgnot, 10))
	b.WriteString(`,"treasury_ugnot":`)
	b.WriteString(strconv.FormatUint(treasuryUgnot, 10))
	b.WriteString(`,"insurance_ugnot":`)
	b.WriteString(strconv.FormatUint(insuranceUgnot, 10))
	b.WriteString(`,"protocol_fees_ugnot":`)
	b.WriteString(strconv.FormatUint(protocolFeesUgnot, 10))
	b.WriteString(`,"max_utilization_bps":`)
	b.WriteString(strconv.FormatUint(maxUtilizationBps, 10))
	b.WriteString(`,"withdraw_cooldown_sec":`)
	b.WriteString(strconv.FormatInt(withdrawCooldownSec, 10))
	b.WriteString(`,"lp_fee_bps":`)
	b.WriteString(strconv.FormatUint(lpFeeBps, 10))
	b.WriteString(`,"ugnot_factor_bps":`)
	b.WriteString(strconv.FormatUint(ugnotFactorBps, 10))
	b.WriteString(`,"rebalance_discount_bps":`)
	b.WriteString(strconv.FormatUint(rebalanceDiscountBps, 10))
	b.WriteString(`,"user_alp_balance":`)
	b.WriteString(strconv.FormatInt(userALP, 10))
	b.WriteString(`,"user_last_deposit":`)
	b.WriteString(strconv.FormatInt(userLastDep, 10))
	b.WriteString(`,"user_salp_balance":`)
	b.WriteString(strconv.FormatInt(userSALP, 10))
	b.WriteString(`,"user_senior_last_deposit":`)
	b.WriteString(strconv.FormatInt(userSeniorLastDep, 10))
	b.WriteString(`,"total_unpaid_claims_ausdc":`)
	b.WriteString(strconv.FormatUint(totalUnpaidClaimsAusdc, 10))
	b.WriteString(`,"claimable_ausdc":`)
	b.WriteString(strconv.FormatUint(claimableAusdc, 10))
	b.WriteString(`,"ugnot_reserve_ausdc":`)
	b.WriteString(strconv.FormatUint(ugnotReserveAusdc, 10))
	b.WriteString(`,"ugnot_reserve_target_ausdc":`)
	b.WriteString(strconv.FormatUint(ugnotReserveTargetAusdc, 10))
	b.WriteString(`,"max_ugnot_oi_bps":`)
	b.WriteString(strconv.FormatUint(maxUgnotOIBps, 10))
	b.WriteString(`,"max_treasury_ugnot":`)
	b.WriteString(strconv.FormatUint(maxTreasuryUgnot, 10))
	b.WriteString(`,"pending_lp_deposit_ausdc":`)
	b.WriteString(strconv.FormatUint(pendingLPDepositAusdc, 10))
	b.WriteString(`,"pending_lp_shares_junior":`)
	b.WriteString(strconv.FormatUint(pendingLPSharesJunior, 10))
	b.WriteString(`,"pending_lp_shares_senior":`)
	b.WriteString(strconv.FormatUint(pendingLPSharesSenior, 10))
	b.WriteByte('}')
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroPerp LP Vault (ALP)\n\n")
	b.WriteString("- **Paused:** " + strconv.FormatBool(paused) + " · **CloseOnly:** " + strconv.FormatBool(closeOnly) + "\n")
	b.WriteString("- **ALP Supply:** " + types_v2.FormatFixed(uint64(alp.TotalSupply()), 6) + " ALP\n")
	b.WriteString("- **LP Pool aUSDC:** " + types_v2.FormatFixed(lpPoolAusdc, 6) + " aUSDC\n")
	b.WriteString("- **Senior Pool aUSDC:** " + types_v2.FormatFixed(seniorPoolAusdc, 6) + " aUSDC (" + types_v2.FormatFixed(uint64(alpSenior.TotalSupply()), 6) + " sALP) · **Junior Pool aUSDC:** " + types_v2.FormatFixed(juniorPoolAusdc, 6) + " aUSDC · **Min Junior Ratio:** " + strconv.FormatUint(minJuniorRatioBps, 10) + " bps\n")
	b.WriteString("- **Trader Margin aUSDC:** " + types_v2.FormatFixed(traderMarginAusdc, 6) + " aUSDC\n")
	b.WriteString("- **Insurance Fund aUSDC:** " + types_v2.FormatFixed(insuranceAusdc, 6) + " aUSDC\n")
	b.WriteString("- **Loss Rebate Pool aUSDC:** " + types_v2.FormatFixed(lossRebateAusdc, 6) + " aUSDC\n")
	b.WriteString("- **Treasury ugnot:** " + strconv.FormatUint(treasuryUgnot, 10) + " ugnot\n")
	b.WriteString("- **Max Utilization:** " + strconv.FormatUint(maxUtilizationBps, 10) + " bps · **Cooldown:** " + strconv.FormatInt(withdrawCooldownSec, 10) + "s\n")
	return b.String()
}
