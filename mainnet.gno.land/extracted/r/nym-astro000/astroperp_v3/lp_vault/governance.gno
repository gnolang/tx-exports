package lp_vault

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nym-astro000/astroperp_v2/fp"
	"gno.land/p/nt/avl/v0"
	ausdc "gno.land/r/nym-astro000/astrousd_beta/ausd"
)

const (
	MaxWithdrawCooldownSec   = int64(7 * 86400)
	MaxTimelockDelaySec      = int64(7 * 86400)
	MaxRebalanceVestSec      = int64(7 * 86400)
	MinInitialLPDepositAusdc = uint64(1_000_000)
	DeadLPShares             = uint64(1_000)
	DeadLPAddress            = address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqph4dxm0ppf")
)

// StablecoinTeller abstracts cross-realm quote-asset token custody so lp_vault
// can swap from testnet ausdc to a canonical GRC20 stablecoin when TVL is zero.
type StablecoinTeller interface {
	BalanceOf(owner address) int64
	Transfer(cur realm, to address, amount int64)
	TransferFrom(cur realm, from, to address, amount int64)
}

type defaultAusdcTeller struct{}

func (defaultAusdcTeller) BalanceOf(owner address) int64 {
	return ausdc.BalanceOf(owner)
}

func (defaultAusdcTeller) Transfer(cur realm, to address, amount int64) {
	ausdc.Transfer(cross(cur), to, amount)
}

func (defaultAusdcTeller) TransferFrom(cur realm, from, to address, amount int64) {
	ausdc.TransferFrom(cross(cur), from, to, amount)
}

var (
	stablecoinTeller StablecoinTeller = defaultAusdcTeller{}

	timelockDelaySec int64
	nextVaultGovID   uint64
	vaultGovQueue    avl.Tree // id -> *vaultGovProposal

	maxLossRebateAusdc uint64

	pendingRebalanceAusdc  uint64
	rebalanceVestLastTime  int64
	rebalanceVestEnd       int64
	rebalanceVestWindowSec int64
)

type vaultGovProposal struct {
	id         uint64
	kind       string
	readyAt    int64
	addrArg    address
	u64Args    [7]uint64
	i64Args    [2]int64
}

func stableBalanceOf(owner address) int64 {
	return stablecoinTeller.BalanceOf(owner)
}

func stableTransfer(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	stablecoinTeller.Transfer(cross(cur), to, amount)
}

func stableTransferFrom(cur realm, from, to address, amount int64) {
	if amount <= 0 {
		return
	}
	stablecoinTeller.TransferFrom(cross(cur), from, to, amount)
}

func SetStablecoinTeller(cur realm, teller StablecoinTeller) {
	assertAdmin(cur)
	if teller == nil {
		panic(ErrInvalidAddress)
	}
	if lpPoolAusdc != 0 || pendingLPDepositAusdc != 0 || traderMarginAusdc != 0 ||
		pendingCollateralAusdc != 0 || totalUnpaidClaimsAusdc != 0 || insuranceAusdc != 0 ||
		lossRebateAusdc != 0 || protocolFeesAusdc != 0 || ugnotReserveAusdc != 0 ||
		pendingRebalanceAusdc != 0 {
		panic(ErrInvalidConfig)
	}
	stablecoinTeller = teller
	chain.Emit("StablecoinTellerUpdated", "by", admin.String())
}

func assertNoTimelockRequired() {
	if timelockDelaySec > 0 {
		panic(ErrTimelockRequired)
	}
}

func queueVaultProposal(kind string, p *vaultGovProposal) uint64 {
	nextVaultGovID++
	p.id = nextVaultGovID
	p.kind = kind
	p.readyAt = time.Now().Unix() + timelockDelaySec
	vaultGovQueue.Set(strconv.FormatUint(p.id, 10), p)
	chain.Emit("VaultTimelockQueued", "id", strconv.FormatUint(p.id, 10), "kind", kind, "ready_at", strconv.FormatInt(p.readyAt, 10))
	return p.id
}

func popReadyVaultProposal(id uint64, expectedKind string) *vaultGovProposal {
	k := strconv.FormatUint(id, 10)
	raw := vaultGovQueue.Get(k)
	if raw == nil {
		panic(ErrTimelockNotFound)
	}
	p := raw.(*vaultGovProposal)
	if p.kind != expectedKind {
		panic(ErrInvalidConfig)
	}
	if time.Now().Unix() < p.readyAt {
		panic(ErrTimelockNotReady)
	}
	vaultGovQueue.Remove(k)
	return p
}

func SetTimelockDelay(cur realm, delaySec int64) {
	assertAdmin(cur)
	if delaySec < 0 || delaySec > MaxTimelockDelaySec {
		panic(ErrInvalidConfig)
	}
	if timelockDelaySec > 0 && delaySec < timelockDelaySec {
		panic(ErrTimelockRequired)
	}
	timelockDelaySec = delaySec
	chain.Emit("TimelockDelayUpdated", "delay_sec", strconv.FormatInt(delaySec, 10))
}

func ProposeTimelockDelay(cur realm, delaySec int64) uint64 {
	assertAdmin(cur)
	if delaySec < 0 || delaySec > MaxTimelockDelaySec {
		panic(ErrInvalidConfig)
	}
	return queueVaultProposal("timelock", &vaultGovProposal{i64Args: [2]int64{delaySec, 0}})
}

func ExecuteTimelockDelay(cur realm, proposalID uint64) {
	assertAdmin(cur)
	p := popReadyVaultProposal(proposalID, "timelock")
	timelockDelaySec = p.i64Args[0]
	chain.Emit("TimelockDelayUpdated", "delay_sec", strconv.FormatInt(timelockDelaySec, 10))
}

func CancelVaultTimelock(cur realm, proposalID uint64) {
	assertAdmin(cur)
	k := strconv.FormatUint(proposalID, 10)
	if !vaultGovQueue.Has(k) {
		panic(ErrTimelockNotFound)
	}
	vaultGovQueue.Remove(k)
	chain.Emit("VaultTimelockCancelled", "id", k)
}

func ProposeEngine(cur realm, enginePkgAddr address) uint64 {
	assertAdmin(cur)
	if !enginePkgAddr.IsValid() {
		panic(ErrInvalidAddress)
	}
	return queueVaultProposal("engine", &vaultGovProposal{addrArg: enginePkgAddr})
}

func ExecuteEngine(cur realm, proposalID uint64) {
	assertAdmin(cur)
	p := popReadyVaultProposal(proposalID, "engine")
	applyEngine(p.addrArg)
}

func ProposeRiskParams(
	cur realm,
	maxUtilBps uint64,
	cooldownSec int64,
	lpFee uint64,
	ugnotFactor uint64,
	rebalanceDiscount uint64,
	insShare uint64,
	protShare uint64,
) uint64 {
	assertAdmin(cur)
	validateRiskParams(maxUtilBps, cooldownSec, lpFee, ugnotFactor, rebalanceDiscount, insShare, protShare)
	return queueVaultProposal("risk", &vaultGovProposal{
		u64Args: [7]uint64{maxUtilBps, lpFee, ugnotFactor, rebalanceDiscount, insShare, protShare, 0},
		i64Args: [2]int64{cooldownSec, 0},
	})
}

func ExecuteRiskParams(cur realm, proposalID uint64) {
	assertAdmin(cur)
	p := popReadyVaultProposal(proposalID, "risk")
	applyRiskParams(p.u64Args[0], p.i64Args[0], p.u64Args[1], p.u64Args[2], p.u64Args[3], p.u64Args[4], p.u64Args[5])
}

func ProposeTrancheConfig(
	cur realm,
	srFeeShareBps uint64,
	srPnLGainShareBps uint64,
	minJrRatioBps uint64,
	srCooldownSec int64,
) uint64 {
	assertAdmin(cur)
	validateTrancheConfig(srFeeShareBps, srPnLGainShareBps, minJrRatioBps, srCooldownSec)
	return queueVaultProposal("tranche", &vaultGovProposal{
		u64Args: [7]uint64{srFeeShareBps, srPnLGainShareBps, minJrRatioBps, 0, 0, 0, 0},
		i64Args: [2]int64{srCooldownSec, 0},
	})
}

func ExecuteTrancheConfig(cur realm, proposalID uint64) {
	assertAdmin(cur)
	p := popReadyVaultProposal(proposalID, "tranche")
	applyTrancheConfig(p.u64Args[0], p.u64Args[1], p.u64Args[2], p.i64Args[0])
}

func ProposeWithdrawUgnotReserve(cur realm, to address, amountAusdc uint64) uint64 {
	assertAdmin(cur)
	if !to.IsValid() {
		panic(ErrInvalidAddress)
	}
	if amountAusdc == 0 {
		panic(ErrInvalidAmount)
	}
	return queueVaultProposal("ugnot_res", &vaultGovProposal{
		addrArg: to,
		u64Args: [7]uint64{amountAusdc, 0, 0, 0, 0, 0, 0},
	})
}

func ExecuteWithdrawUgnotReserve(cur realm, proposalID uint64) {
	assertAdmin(cur)
	p := popReadyVaultProposal(proposalID, "ugnot_res")
	applyWithdrawUgnotReserve(cur, p.addrArg, p.u64Args[0])
}

func SetLossRebateConfig(cur realm, shareBps uint64, maxPoolAusdc uint64) {
	assertAdmin(cur)
	if shareBps > fp.BpsScale || insuranceShareBps+protocolFeeShareBps+shareBps > fp.BpsScale {
		panic(ErrInvalidConfig)
	}
	lossRebateShareBps = shareBps
	maxLossRebateAusdc = maxPoolAusdc
	chain.Emit(
		"LossRebateConfigUpdated",
		"loss_rebate_share_bps", strconv.FormatUint(shareBps, 10),
		"max_loss_rebate_ausdc", strconv.FormatUint(maxPoolAusdc, 10),
	)
}

func SetRebalanceVestWindow(cur realm, windowSec int64) {
	assertAdmin(cur)
	if windowSec < 0 || windowSec > MaxRebalanceVestSec {
		panic(ErrInvalidConfig)
	}
	syncRebalanceVesting()
	rebalanceVestWindowSec = windowSec
	chain.Emit("RebalanceVestWindowUpdated", "window_sec", strconv.FormatInt(windowSec, 10))
}

func creditRebalanceSurplus(amount uint64) {
	if amount == 0 {
		return
	}
	syncRebalanceVesting()
	if rebalanceVestWindowSec <= 0 {
		creditLPPnL(amount)
		return
	}
	now := time.Now().Unix()
	nextPend, ok := addU64(pendingRebalanceAusdc, amount)
	if !ok {
		panic(ErrInvalidAmount)
	}
	pendingRebalanceAusdc = nextPend
	rebalanceVestLastTime = now
	rebalanceVestEnd = now + rebalanceVestWindowSec
}

func syncRebalanceVesting() {
	if pendingRebalanceAusdc == 0 {
		return
	}
	now := time.Now().Unix()
	if now <= rebalanceVestLastTime {
		return
	}
	var release uint64
	if now >= rebalanceVestEnd || rebalanceVestEnd <= rebalanceVestLastTime {
		release = pendingRebalanceAusdc
	} else {
		totalRemSec := uint64(rebalanceVestEnd - rebalanceVestLastTime)
		elapsedSec := uint64(now - rebalanceVestLastTime)
		var ok bool
		release, ok = fp.MulDiv64Floor(pendingRebalanceAusdc, elapsedSec, totalRemSec)
		if !ok {
			release = 0
		}
		if release > pendingRebalanceAusdc {
			release = pendingRebalanceAusdc
		}
	}
	rebalanceVestLastTime = now
	if release > 0 {
		pendingRebalanceAusdc -= release
		creditLPPnL(release)
	}
}

func TimelockDelaySec() int64       { return timelockDelaySec }
func PendingTimelockCount() int     { return vaultGovQueue.Size() }
func MaxLossRebateAusdc() uint64    { return maxLossRebateAusdc }
func PendingRebalanceAusdc() uint64 { return pendingRebalanceAusdc }
func RebalanceVestWindowSec() int64 { return rebalanceVestWindowSec }
