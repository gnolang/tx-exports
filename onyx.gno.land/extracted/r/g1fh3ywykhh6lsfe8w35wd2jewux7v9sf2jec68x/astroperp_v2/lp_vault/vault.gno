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

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/ledger"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/math"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/ausdc"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v2/oracle_adapter"
)

const (
	DefaultInitialAdmin          = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	DefaultMaxUtilizationBps     = uint64(8000) // 80.00%
	DefaultWithdrawCooldownSec   = int64(900)   // 15 minutes
	DefaultLPFeeBps              = uint64(20)   // 0.20%
	DefaultUgnotFactorBps        = uint64(8500) // 85.00%
	DefaultRebalanceDiscountBps  = uint64(50)   // 0.50%
	DefaultInsuranceShareBps        = uint64(2000) // 20.00% of fees
	DefaultProtocolFeeShareBps      = uint64(1000) // 10.00% of fees
	DefaultLossRebateShareBps       = uint64(1000) // 10.00% of aUSDC fees
	DefaultSeniorFeeShareBps        = uint64(3000) // 30.00% of LP fees to ALP-Senior when both tranches active
	DefaultSeniorPnLGainShareBps    = uint64(2000) // 20.00% of realized LP PnL gains to ALP-Senior
	DefaultMinJuniorRatioBps        = uint64(2000) // 20.00% min Junior buffer ratio vs total LP pool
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
	ErrJuniorRatioBreached = errors.New("lp_vault: junior cushion ratio below minimum")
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
	traderMarginAusdc      uint64
	pendingCollateralAusdc uint64
	insuranceAusdc         uint64
	lossRebateAusdc        uint64
	protocolFeesAusdc      uint64

	// Separate native ugnot accounting buckets (1e6 scale)
	traderMarginUgnot      uint64
	pendingCollateralUgnot uint64
	treasuryUgnot          uint64
	insuranceUgnot         uint64
	protocolFeesUgnot      uint64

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

func propagateDepositTime(from, to address) {
	if from == to {
		return
	}
	if v := lastDepositAt.Get(from.String()); v != nil {
		recordDepositTime(to, v.(int64))
	}
	if alp.BalanceOf(from) == 0 {
		lastDepositAt.Remove(from.String())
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

func SetEngine(cur realm, enginePkgAddr address) {
	assertAdmin(cur)
	if !enginePkgAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	engineAddr = enginePkgAddr
	chain.Emit("EngineSet", "engine", enginePkgAddr.String())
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
	if maxUtilBps == 0 || maxUtilBps > fp.BpsScale || cooldownSec < 0 || lpFee > 1000 || ugnotFactor > fp.BpsScale || rebalanceDiscount > 1000 || insShare > fp.BpsScale || protShare > fp.BpsScale || insShare+protShare+lossRebateShareBps > fp.BpsScale {
		panic(ErrInvalidConfig)
	}
	maxUtilizationBps = maxUtilBps
	withdrawCooldownSec = cooldownSec
	lpFeeBps = lpFee
	ugnotFactorBps = ugnotFactor
	rebalanceDiscountBps = rebalanceDiscount
	insuranceShareBps = insShare
	protocolFeeShareBps = protShare
	chain.Emit("VaultRiskUpdated", "max_util_bps", strconv.FormatUint(maxUtilBps, 10))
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
	checkErr(alp.Transfer(from, to, amount))
	if amount > 0 {
		propagateDepositTime(from, to)
	}
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(alp.Approve(cur.Previous().Address(), spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(alp.TransferFrom(cur.Previous().Address(), from, to, amount))
	if amount > 0 {
		propagateDepositTime(from, to)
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
	ausdc.TransferFrom(cross(cur), trader, selfAddr, int64(amount))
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
		ausdc.Transfer(cross(cur), trader, int64(amount))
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
	ausdc.TransferFrom(cross(cur), trader, selfAddr, int64(amount))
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
		ausdc.Transfer(cross(cur), trader, int64(amount))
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
	lossRebateAusdc += reb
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

func payAusdcProfit(cur realm, trader address, amount uint64) uint64 {
	if amount == 0 {
		return 0
	}
	fromLP := debitLPJuniorFirst(amount)
	rem := amount - fromLP
	fromIns := uint64(0)
	if rem > 0 {
		fromIns = minU64(rem, insuranceAusdc)
		insuranceAusdc -= fromIns
	}
	paid := fromLP + fromIns
	if paid > 0 {
		ausdc.Transfer(cross(cur), trader, int64(paid))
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
	assertEngine(cur)
	if traderMarginAusdc < marginToRelease {
		panic(ErrInsufficientMargin)
	}
	traderMarginAusdc -= marginToRelease

	if !netPnLUSD.IsNeg() {
		var profitAusdc uint64
		if netPnLUSD.Mag.Hi == 0 {
			profitAusdc = fp.Usd8ToTokens6Floor(netPnLUSD.Mag.Lo)
		}
		fromLP := debitLPJuniorFirst(profitAusdc)
		rem := profitAusdc - fromLP
		fromIns := uint64(0)
		if rem > 0 {
			fromIns = minU64(rem, insuranceAusdc)
			insuranceAusdc -= fromIns
		}
		totalAvail := marginToRelease + fromLP + fromIns
		if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusAusdc, totalAvail)
			if bonus > 0 {
				ausdc.Transfer(cross(cur), liquidator, int64(bonus))
				totalAvail -= bonus
			}
		}
		if totalAvail > 0 {
			ausdc.Transfer(cross(cur), trader, int64(totalAvail))
		}
		return 0
	}

	// Trader suffered net loss
	var lossAusdc uint64
	if netPnLUSD.Mag.Hi != 0 {
		lossAusdc = ^uint64(0)
	} else {
		var ok bool
		lossAusdc, ok = fp.Usd8ToTokens6Ceil(netPnLUSD.Mag.Lo)
		if !ok {
			lossAusdc = ^uint64(0)
		}
	}

	if lossAusdc <= marginToRelease {
		creditLPPnL(lossAusdc)
		rem := marginToRelease - lossAusdc
		if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() {
			bonus := minU64(liqBonusAusdc, rem)
			if bonus > 0 {
				ausdc.Transfer(cross(cur), liquidator, int64(bonus))
				rem -= bonus
			}
		}
		if rem > 0 {
			ausdc.Transfer(cross(cur), trader, int64(rem))
		}
		return 0
	}

	// Underwater close: absorb shortfall via InsuranceFund -> LP Pool
	creditLPPnL(marginToRelease)
	shortfall := lossAusdc - marginToRelease
	fromIns := minU64(shortfall, insuranceAusdc)
	insuranceAusdc -= fromIns
	creditLPPnL(fromIns)
	badDebtAusdc = shortfall - fromIns

	if isLiquidation && liqBonusAusdc > 0 && liquidator.IsValid() && insuranceAusdc > 0 {
		bonus := minU64(liqBonusAusdc, insuranceAusdc)
		if bonus > 0 {
			insuranceAusdc -= bonus
			ausdc.Transfer(cross(cur), liquidator, int64(bonus))
		}
	}
	return badDebtAusdc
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
	assertEngine(cur)
	if traderMarginUgnot < marginToRelease {
		panic(ErrInsufficientMargin)
	}
	traderMarginUgnot -= marginToRelease

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)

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
		if netPnLUSD.IsPos() && netPnLUSD.Mag.Hi == 0 {
			profitAusdc := fp.Usd8ToTokens6Floor(netPnLUSD.Mag.Lo)
			payAusdcProfit(cur, trader, profitAusdc)
		}
		return 0, 0
	}

	// Trader suffered net loss: seize ugnot up to marginToRelease
	var lossUgnot uint64
	if netPnLUSD.Mag.Hi != 0 {
		lossUgnot = ^uint64(0)
	} else {
		var ok bool
		lossUgnot, ok = math.UsdToCollateralCeil(types.CollateralUGNOT, netPnLUSD.Mag.Lo, gnotPriceUSD)
		if !ok {
			lossUgnot = ^uint64(0)
		}
	}

	if lossUgnot <= marginToRelease {
		seizedUgnot = lossUgnot
		treasuryUgnot += seizedUgnot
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
		return seizedUgnot, 0
	}

	// Underwater close
	seizedUgnot = marginToRelease
	treasuryUgnot += seizedUgnot
	shortfallUgnot := lossUgnot - marginToRelease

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
	fromIns := minU64(shortfallAusdc, insuranceAusdc)
	insuranceAusdc -= fromIns
	creditLPPnL(fromIns)
	badDebtAusdc = shortfallAusdc - fromIns

	if isLiquidation && liqBonusUgnot > 0 && liquidator.IsValid() && insuranceUgnot > 0 {
		bonus := minU64(liqBonusUgnot, insuranceUgnot)
		if bonus > 0 {
			insuranceUgnot -= bonus
			b.SendCoins(selfAddr, liquidator, chain.Coins{{Denom: "ugnot", Amount: int64(bonus)}})
		}
	}
	return seizedUgnot, badDebtAusdc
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
	return mintLPInternal(cur, provider, types.TrancheJunior, amountAusdc, netTraderUPnLUSD)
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
	return burnLPInternal(cur, provider, types.TrancheJunior, shares, minOutAusdc, netTraderUPnLUSD, totalReservedUSD)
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
	pd := oracle_adapter.VerifyAndFetch(cross(cur), "GNOT/USD", packedGnotObs, 0, 0, 0)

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

	ausdc.TransferFrom(cross(cur), caller, selfAddr, int64(ausdcAmount))
	creditLPPnL(ausdcAmount)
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

// SeedInsurance lets anyone contribute aUSDC into the InsuranceFund.
func SeedInsurance(cur realm, amountAusdc uint64) {
	if paused {
		panic(ErrPaused)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	ausdc.TransferFrom(cross(cur), caller, selfAddr, int64(amountAusdc))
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
	ausdc.TransferFrom(cross(cur), caller, selfAddr, int64(amountAusdc))
	lossRebateAusdc += amountAusdc
	chain.Emit("LossRebateSeeded", "from", caller.String(), "amount_ausdc", strconv.FormatUint(amountAusdc, 10))
}

// DivertLPToLossRebate transfers a portion of positive skew funding collected in LP pool
// into the ring-fenced lossRebateAusdc bucket.
func DivertLPToLossRebate(cur realm, amountAusdc uint64) uint64 {
	assertEngine(cur)
	if amountAusdc == 0 || lpPoolAusdc == 0 {
		return 0
	}
	moved := debitLPJuniorFirst(amountAusdc)
	lossRebateAusdc += moved
	chain.Emit("LossRebateFunded", "source", "funding_split", "amount_ausdc", strconv.FormatUint(moved, 10))
	return moved
}

// PayLossRebateAusdc pays counter-skew maker or realized-loss rebates strictly out of lossRebateAusdc.
func PayLossRebateAusdc(cur realm, trader address, amountAusdc uint64) uint64 {
	assertEngine(cur)
	if amountAusdc == 0 || lossRebateAusdc == 0 || !trader.IsValid() {
		return 0
	}
	paid := minU64(amountAusdc, lossRebateAusdc)
	lossRebateAusdc -= paid
	ausdc.Transfer(cross(cur), trader, int64(paid))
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
		ausdc.Transfer(cross(cur), to, int64(ausdcAmt))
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
	ausdcBal := ausdc.BalanceOf(selfAddr)
	expectedAusdc := lpPoolAusdc + traderMarginAusdc + pendingCollateralAusdc + insuranceAusdc + lossRebateAusdc + protocolFeesAusdc
	if ausdcBal < 0 || uint64(ausdcBal) != expectedAusdc {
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
	ausdcTotal := lpPoolAusdc + traderMarginAusdc + pendingCollateralAusdc + insuranceAusdc + lossRebateAusdc + protocolFeesAusdc
	ausdcUSD, _ := fp.Tokens6ToUsd8(ausdcTotal)

	ugnotTotal := traderMarginUgnot + pendingCollateralUgnot + treasuryUgnot + insuranceUgnot + protocolFeesUgnot
	ugnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, ugnotTotal, gnotPriceUSD)

	totalAssetsUSD := ausdcUSD + ugnotUSD
	poolEqUSD := PoolEquityUSD(netTraderUPnLUSD)

	mAusdcUSD, _ := fp.Tokens6ToUsd8(traderMarginAusdc)
	mUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, traderMarginUgnot, gnotPriceUSD)
	pAusdcUSD, _ := fp.Tokens6ToUsd8(pendingCollateralAusdc)
	pUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, pendingCollateralUgnot, gnotPriceUSD)
	iAusdcUSD, _ := fp.Tokens6ToUsd8(insuranceAusdc)
	iUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, insuranceUgnot, gnotPriceUSD)
	rAusdcUSD, _ := fp.Tokens6ToUsd8(lossRebateAusdc)
	fAusdcUSD, _ := fp.Tokens6ToUsd8(protocolFeesAusdc)
	fUgnotUSD, _ := math.CollateralSpotValueUSD(types.CollateralUGNOT, protocolFeesUgnot, gnotPriceUSD)

	liabilities := poolEqUSD + mAusdcUSD + mUgnotUSD + pAusdcUSD + pUgnotUSD + rAusdcUSD + fAusdcUSD + fUgnotUSD
	var backingBps uint64 = fp.BpsScale
	if liabilities > 0 {
		if b, ok := fp.MulDiv64Floor(totalAssetsUSD, fp.BpsScale, liabilities); ok {
			backingBps = b
		}
	}

	return types.SolvencySnapshot{
		TotalAssetsUSD:   totalAssetsUSD,
		PoolEquityUSD:    poolEqUSD,
		TraderMarginsUSD: mAusdcUSD + mUgnotUSD,
		PendingUSD:       pAusdcUSD + pUgnotUSD,
		InsuranceUSD:     iAusdcUSD + iUgnotUSD,
		LossRebateUSD:    rAusdcUSD,
		ProtocolFeesUSD:  fAusdcUSD + fUgnotUSD,
		NetTraderUPnLUSD: netTraderUPnLUSD,
		TreasuryUgnot:    treasuryUgnot,
		BackingRatioBps:  backingBps,
		Timestamp:        time.Now().Unix(),
		BlockHeight:      runtime.ChainHeight(),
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
func TreasuryUgnot() uint64          { return treasuryUgnot }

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
