package fee_escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/committee"
)

const (
	DenomUgnot            = "ugnot"
	DefaultInitialAdmin   = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	MaxBps                = uint64(10000)
	DefaultValidatorBps   = uint64(8000)
	DefaultTreasuryBps    = uint64(2000)
	DefaultFeePerUpdate   = uint64(1000) // 0.001 GNOT per settled report when funding enforced
)

var (
	ErrUnauthorized       = errors.New("astrooracle_fee_escrow: unauthorized caller")
	ErrInvalidAddress     = errors.New("astrooracle_fee_escrow: invalid address")
	ErrInvalidAmount      = errors.New("astrooracle_fee_escrow: invalid amount")
	ErrInvalidFeeSplit    = errors.New("astrooracle_fee_escrow: validatorBps + treasuryBps must equal 10000")
	ErrPaused             = errors.New("astrooracle_fee_escrow: escrow is paused")
	ErrNoPendingAdmin     = errors.New("astrooracle_fee_escrow: no pending admin handover")
	ErrInsufficientEscrow = errors.New("astrooracle_fee_escrow: insufficient subscription balance")
	ErrNoRewards          = errors.New("astrooracle_fee_escrow: zero claimable rewards")
)

var (
	admin             address
	pendingAdmin      address
	guardian          address
	paused            bool
	feePerUpdateUgnot uint64
	validatorBps      uint64
	treasuryBps       uint64
	treasuryBalance   uint64
	totalSettledFees  uint64

	authorizedCallers map[address]bool
	subBalances       map[address]uint64
	validatorRewards  map[address]uint64
)

func init(cur realm) {
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	guardian = deployer
	feePerUpdateUgnot = DefaultFeePerUpdate
	validatorBps = DefaultValidatorBps
	treasuryBps = DefaultTreasuryBps
	authorizedCallers = make(map[address]bool)
	subBalances = make(map[address]uint64)
	validatorRewards = make(map[address]uint64)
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

// --- Governance ---

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	if !newAdmin.IsValid() {
		panic(ErrInvalidAddress)
	}
	prev := admin
	admin = newAdmin
	pendingAdmin = ""
	chain.Emit("EscrowAdminTransferred", "from", prev.String(), "to", newAdmin.String())
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() {
		panic(ErrInvalidAddress)
	}
	pendingAdmin = candidate
	chain.Emit("EscrowAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	if !pendingAdmin.IsValid() {
		panic(ErrNoPendingAdmin)
	}
	if cur.Previous().Address() != pendingAdmin {
		panic(ErrUnauthorized)
	}
	prev := admin
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("EscrowAdminAccepted", "from", prev.String(), "to", admin.String())
}

func SetGuardian(cur realm, newGuardian address) {
	assertAdmin(cur)
	if !newGuardian.IsValid() {
		panic(ErrInvalidAddress)
	}
	guardian = newGuardian
	chain.Emit("EscrowGuardianUpdated", "guardian", newGuardian.String())
}

func Pause(cur realm) {
	assertAdminOrGuardian(cur)
	paused = true
	chain.Emit("EscrowPaused", "by", cur.Previous().Address().String())
}

func Unpause(cur realm) {
	assertAdmin(cur)
	paused = false
	chain.Emit("EscrowUnpaused", "by", cur.Previous().Address().String())
}

func SetFeeConfig(cur realm, newFeeUgnot, newValidatorBps, newTreasuryBps uint64) {
	assertAdmin(cur)
	if newValidatorBps+newTreasuryBps != MaxBps {
		panic(ErrInvalidFeeSplit)
	}
	feePerUpdateUgnot = newFeeUgnot
	validatorBps = newValidatorBps
	treasuryBps = newTreasuryBps
	chain.Emit(
		"EscrowFeeConfigUpdated",
		"fee_ugnot", strconv.FormatUint(newFeeUgnot, 10),
		"validator_bps", strconv.FormatUint(newValidatorBps, 10),
		"treasury_bps", strconv.FormatUint(newTreasuryBps, 10),
	)
}

func SetAuthorizedCaller(cur realm, caller address, allowed bool) {
	assertAdmin(cur)
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	if allowed {
		authorizedCallers[caller] = true
	} else {
		delete(authorizedCallers, caller)
	}
	chain.Emit(
		"EscrowAuthorizedCallerUpdated",
		"caller", caller.String(),
		"allowed", strconv.FormatBool(allowed),
	)
}

// --- Subscriptions & Withdrawals ---

// DepositSubscription credits msg.sender's prepaid ugnot balance from origin send coins.
func DepositSubscription(cur realm) uint64 {
	if paused {
		panic(ErrPaused)
	}
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	sent := unsafe.OriginSend().AmountOf(DenomUgnot)
	if sent <= 0 {
		panic(ErrInvalidAmount)
	}
	amount := uint64(sent)
	subBalances[caller] += amount
	chain.Emit(
		"EscrowSubscriptionDeposited",
		"sponsor", caller.String(),
		"amount_ugnot", strconv.FormatUint(amount, 10),
		"balance_ugnot", strconv.FormatUint(subBalances[caller], 10),
	)
	return subBalances[caller]
}

// DepositFor credits a specified sponsor address from origin send coins.
func DepositFor(cur realm, sponsor address) uint64 {
	if paused {
		panic(ErrPaused)
	}
	runtime.AssertOriginCall()
	if !sponsor.IsValid() {
		panic(ErrInvalidAddress)
	}
	sent := unsafe.OriginSend().AmountOf(DenomUgnot)
	if sent <= 0 {
		panic(ErrInvalidAmount)
	}
	amount := uint64(sent)
	subBalances[sponsor] += amount
	chain.Emit(
		"EscrowSubscriptionDeposited",
		"sponsor", sponsor.String(),
		"amount_ugnot", strconv.FormatUint(amount, 10),
		"balance_ugnot", strconv.FormatUint(subBalances[sponsor], 10),
	)
	return subBalances[sponsor]
}

// WithdrawSubscription returns unused subscription ugnot back to the caller (CEI pattern).
func WithdrawSubscription(cur realm, amount uint64) {
	if amount == 0 {
		panic(ErrInvalidAmount)
	}
	caller := cur.Previous().Address()
	bal := subBalances[caller]
	if bal < amount {
		panic(ErrInsufficientEscrow)
	}
	subBalances[caller] = bal - amount
	if subBalances[caller] == 0 {
		delete(subBalances, caller)
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DenomUgnot, int64(amount))))

	chain.Emit(
		"EscrowSubscriptionWithdrawn",
		"sponsor", caller.String(),
		"amount_ugnot", strconv.FormatUint(amount, 10),
	)
}

// --- Cross-Realm Fee Settlement ---

func settleLocked(sponsor address, epoch uint64, signerMask [4]uint64) uint64 {
	fee := feePerUpdateUgnot
	if fee == 0 {
		return 0
	}
	bal := subBalances[sponsor]
	if bal < fee {
		panic(ErrInsufficientEscrow)
	}
	subBalances[sponsor] = bal - fee
	if subBalances[sponsor] == 0 {
		delete(subBalances, sponsor)
	}

	valPool := (fee * validatorBps) / MaxBps
	treasuryPart := fee - valPool

	payouts := committee.ActivePayoutsForEpochMask(epoch, signerMask)
	if len(payouts) > 0 && valPool > 0 {
		each := valPool / uint64(len(payouts))
		distributed := uint64(0)
		for _, addr := range payouts {
			validatorRewards[addr] += each
			distributed += each
		}
		treasuryPart += valPool - distributed
	} else {
		treasuryPart += valPool
	}

	treasuryBalance += treasuryPart
	totalSettledFees += fee
	chain.Emit(
		"EscrowReportSettled",
		"sponsor", sponsor.String(),
		"epoch", strconv.FormatUint(epoch, 10),
		"fee_ugnot", strconv.FormatUint(fee, 10),
		"recipients", strconv.Itoa(len(payouts)),
	)
	return fee
}

// SettleReport deducts feePerUpdateUgnot from sponsor and accrues rewards to active signers in signerMask.
func SettleReport(cur realm, sponsor address, epoch uint64, signerMask [4]uint64) uint64 {
	if paused {
		panic(ErrPaused)
	}
	if !authorizedCallers[cur.Previous().Address()] {
		panic(ErrUnauthorized)
	}
	if !sponsor.IsValid() {
		panic(ErrInvalidAddress)
	}
	return settleLocked(sponsor, epoch, signerMask)
}

// TrySettleReport settles feePerUpdateUgnot if sponsor has sufficient balance; otherwise returns (0, false).
func TrySettleReport(cur realm, sponsor address, epoch uint64, signerMask [4]uint64) (uint64, bool) {
	if paused {
		panic(ErrPaused)
	}
	if !authorizedCallers[cur.Previous().Address()] {
		panic(ErrUnauthorized)
	}
	if feePerUpdateUgnot == 0 {
		return 0, true
	}
	if !sponsor.IsValid() || subBalances[sponsor] < feePerUpdateUgnot {
		return 0, false
	}
	return settleLocked(sponsor, epoch, signerMask), true
}

// --- Reward & Treasury Claims (Pull Payment) ---

func ClaimValidatorRewards(cur realm) uint64 {
	caller := cur.Previous().Address()
	amt := validatorRewards[caller]
	if amt == 0 {
		panic(ErrNoRewards)
	}
	delete(validatorRewards, caller)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DenomUgnot, int64(amt))))

	chain.Emit(
		"EscrowValidatorRewardsClaimed",
		"validator", caller.String(),
		"amount_ugnot", strconv.FormatUint(amt, 10),
	)
	return amt
}

func ClaimTreasury(cur realm, to address) uint64 {
	assertAdmin(cur)
	if !to.IsValid() {
		panic(ErrInvalidAddress)
	}
	amt := treasuryBalance
	if amt == 0 {
		panic(ErrNoRewards)
	}
	treasuryBalance = 0

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(DenomUgnot, int64(amt))))

	chain.Emit(
		"EscrowTreasuryClaimed",
		"to", to.String(),
		"amount_ugnot", strconv.FormatUint(amt, 10),
	)
	return amt
}

// --- Read-Only Queries & Render ---

func SubscriptionOf(addr address) uint64 {
	return subBalances[addr]
}

func ValidatorRewardOf(addr address) uint64 {
	return validatorRewards[addr]
}

func TreasuryBalance() uint64 {
	return treasuryBalance
}

func TotalSettledFees() uint64 {
	return totalSettledFees
}

func FeeConfig() (uint64, uint64, uint64) {
	return feePerUpdateUgnot, validatorBps, treasuryBps
}

func IsAuthorizedCaller(addr address) bool {
	return authorizedCallers[addr]
}

func Admin() address {
	return admin
}

func Guardian() address {
	return guardian
}

func ExportEscrowJSON() string {
	var b strings.Builder
	b.WriteString(`{"paused":`)
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString(`,"fee_per_update_ugnot":`)
	b.WriteString(strconv.FormatUint(feePerUpdateUgnot, 10))
	b.WriteString(`,"validator_bps":`)
	b.WriteString(strconv.FormatUint(validatorBps, 10))
	b.WriteString(`,"treasury_bps":`)
	b.WriteString(strconv.FormatUint(treasuryBps, 10))
	b.WriteString(`,"treasury_balance_ugnot":`)
	b.WriteString(strconv.FormatUint(treasuryBalance, 10))
	b.WriteString(`,"total_settled_fees_ugnot":`)
	b.WriteString(strconv.FormatUint(totalSettledFees, 10))
	b.WriteString(`,"admin":"`)
	b.WriteString(types_v2.EscapeJSON(admin.String()))
	b.WriteString(`","guardian":"`)
	b.WriteString(types_v2.EscapeJSON(guardian.String()))
	b.WriteString(`"}`)
	return b.String()
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# AstroOracle v3 Fee Escrow\n\n")
	b.WriteString("- **Paused:** ")
	b.WriteString(strconv.FormatBool(paused))
	b.WriteString("\n- **Fee per Update:** ")
	b.WriteString(strconv.FormatUint(feePerUpdateUgnot, 10))
	b.WriteString(" ugnot\n- **Split (Validators / Treasury):** ")
	b.WriteString(strconv.FormatUint(validatorBps, 10))
	b.WriteString(" / ")
	b.WriteString(strconv.FormatUint(treasuryBps, 10))
	b.WriteString(" bps\n- **Treasury Balance:** ")
	b.WriteString(strconv.FormatUint(treasuryBalance, 10))
	b.WriteString(" ugnot\n- **Total Settled Fees:** ")
	b.WriteString(strconv.FormatUint(totalSettledFees, 10))
	b.WriteString(" ugnot\n")
	return b.String()
}
