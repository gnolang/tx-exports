// Package storage_grants_v1 implements B2B DAO Storage Grant Programs and
// Zero-Upfront Revenue-Share Paymaster sponsorship on top of storage_vault_v1.
//
// Commercial Model:
//   - 0% fee on DAO funding, unallocated withdrawal, or lease close refund.
//   - 5.00% B2B platform fee (DefaultPlatformFeeBps=500, capped at 15.00%)
//     collected strictly on protocol revenue inflows via RouteProtocolRevenue.
//   - Net revenue splits 60% into storage_vault_v1.TopUpRentAusd and 40% into
//     recouping the DAO grant budget until InitialDepositAusd is repaid, then 100% top-up.
package storage_grants_v1

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_vault_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	DefaultPlatformFeeBps uint64 = 500   // 5.00% B2B platform fee on rev-share inflows
	MaxPlatformFeeBps     uint64 = 1_500 // 15.00% hard cap
	DefaultTopUpSplitBps  uint64 = 6_000 // 60.00% net rev -> TopUpRentAusd (40% -> DAO recoupment)
	maxInt64                     = uint64(9223372036854775807)

	Tier0ThresholdAusd uint64 = 0
	Tier1ThresholdAusd uint64 = 10_000_000    // >= 10 aUSD
	Tier2ThresholdAusd uint64 = 100_000_000   // >= 100 aUSD
	Tier3ThresholdAusd uint64 = 1_000_000_000 // >= 1,000 aUSD
)

var (
	ErrProgramNotFound    = errors.New("storage_grants: grant program not found")
	ErrProgramInactive    = errors.New("storage_grants: grant program inactive")
	ErrSponsoredNotFound  = errors.New("storage_grants: sponsored lease not found")
	ErrSponsoredInactive  = errors.New("storage_grants: sponsored lease already closed")
	ErrInsufficientBudget = errors.New("storage_grants: insufficient program budget")
	ErrQuotaExceeded      = errors.New("storage_grants: exceeds program lease quota")
)

type GrantProgram struct {
	ProgramID      uint64
	Name           string
	Sponsor        address
	BudgetAusd     uint64
	AllocatedAusd  uint64
	MaxLeaseUgnot  uint64
	MaxDepositAusd uint64
	Active         bool
}

type SponsoredLease struct {
	LeaseID               uint64
	ProgramID             uint64
	Tenant                address
	TargetRealmPath       string
	InitialDepositAusd    uint64
	RecoupedAusd          uint64
	TotalTopUpAusd        uint64
	CumulativeRevenueAusd uint64
	TotalRefundedAusd     uint64
	CreditTier            uint8
	Active                bool
}

var (
	selfAddr     address
	admin        address
	pendingAdmin address
	paused       bool

	platformFeeBps uint64 = DefaultPlatformFeeBps
	topUpSplitBps  uint64 = DefaultTopUpSplitBps

	reentrancyDepth int
	nextProgramID   uint64

	treasuryFeeAusd      uint64
	totalPlatformFees    uint64
	totalFundedAusd      uint64
	totalSponsoredAusd   uint64
	totalRevenueRouted   uint64
	totalRecoupedToDaos  uint64

	programs        avl.Tree // programID str -> *GrantProgram
	programIDs      []uint64
	sponsoredLeases avl.Tree // leaseID str -> *SponsoredLease
	leaseIDs        []uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
}

func enterNonReentrant() {
	if reentrancyDepth > 0 {
		panic(types.ErrReentrancy)
	}
	reentrancyDepth = 1
}

func exitNonReentrant() {
	reentrancyDepth = 0
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func mustInt64(v uint64) int64 {
	if v == 0 || v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func safeAusdBalance(addr address) uint64 {
	tok := grc20reg.Get(ausd.RegistryKey)
	if tok == nil {
		return 0
	}
	bal := tok.BalanceOf(addr)
	if bal <= 0 {
		return 0
	}
	return uint64(bal)
}

func tierForRevenue(cumAusd uint64) uint8 {
	if cumAusd >= Tier3ThresholdAusd {
		return 3
	}
	if cumAusd >= Tier2ThresholdAusd {
		return 2
	}
	if cumAusd >= Tier1ThresholdAusd {
		return 1
	}
	return 0
}

func mustGetProgram(programID uint64) *GrantProgram {
	v := programs.Get(strconv.FormatUint(programID, 10))
	if v == nil {
		panic(ErrProgramNotFound)
	}
	return v.(*GrantProgram)
}

func mustGetSponsoredLease(leaseID uint64) *SponsoredLease {
	v := sponsoredLeases.Get(strconv.FormatUint(leaseID, 10))
	if v == nil {
		panic(ErrSponsoredNotFound)
	}
	return v.(*SponsoredLease)
}

func totalProgramBudgets() uint64 {
	var sum uint64
	for _, id := range programIDs {
		p := programs.Get(strconv.FormatUint(id, 10)).(*GrantProgram)
		sum += p.BudgetAusd
	}
	return sum
}

// ---------------------------------------------------------------- Read API

func Address() address        { return selfAddr }
func Admin() address          { return admin }
func IsPaused() bool          { return paused }
func PlatformFeeBps() uint64  { return platformFeeBps }
func TopUpSplitBps() uint64   { return topUpSplitBps }
func TreasuryFeeAusd() uint64 { return treasuryFeeAusd }

func GetProgram(programID uint64) (GrantProgram, bool) {
	v := programs.Get(strconv.FormatUint(programID, 10))
	if v == nil {
		return GrantProgram{}, false
	}
	return *(v.(*GrantProgram)), true
}

func GetSponsoredLease(leaseID uint64) (SponsoredLease, bool) {
	v := sponsoredLeases.Get(strconv.FormatUint(leaseID, 10))
	if v == nil {
		return SponsoredLease{}, false
	}
	return *(v.(*SponsoredLease)), true
}

// ---------------------------------------------------------------- Admin & Commercial Governance

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	paused = p
	chain.Emit("StorageGrantsPaused", "paused", strconv.FormatBool(p))
}

func SetCommercialParams(cur realm, newPlatformFeeBps, newTopUpSplitBps uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if newPlatformFeeBps > MaxPlatformFeeBps || newTopUpSplitBps > fp.BpsScale {
		panic(types.ErrInvalidConfig)
	}
	platformFeeBps = newPlatformFeeBps
	topUpSplitBps = newTopUpSplitBps
}

func WithdrawTreasuryFees(cur realm, to address) uint64 {
	assertAdmin(cur)
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	amt := treasuryFeeAusd
	if amt == 0 {
		return 0
	}
	treasuryFeeAusd = 0
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(amt))
	chain.Emit("GrantsTreasuryFeesWithdrawn", "to", to.String(), "amount_ausd", strconv.FormatUint(amt, 10))
	return amt
}

// ---------------------------------------------------------------- Program & Sponsored Lease Lifecycle

func CreateGrantProgram(cur realm, name string, maxLeaseUgnot, maxDepositAusd uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() || caller == selfAddr || name == "" || maxLeaseUgnot == 0 || maxDepositAusd == 0 {
		panic(types.ErrInvalidConfig)
	}

	nextProgramID++
	pid := nextProgramID
	prog := &GrantProgram{
		ProgramID:      pid,
		Name:           name,
		Sponsor:        caller,
		MaxLeaseUgnot:  maxLeaseUgnot,
		MaxDepositAusd: maxDepositAusd,
		Active:         true,
	}
	programs.Set(strconv.FormatUint(pid, 10), prog)
	programIDs = append(programIDs, pid)

	chain.Emit("GrantProgramCreated", "program_id", strconv.FormatUint(pid, 10), "sponsor", caller.String(), "name", name)
	return pid
}

func SetProgramStatus(cur realm, programID uint64, active bool) {
	rejectUnexpectedSend(cur)
	prog := mustGetProgram(programID)
	caller := cur.Previous().Address()
	if caller != prog.Sponsor && caller != admin {
		panic(types.ErrUnauthorized)
	}
	prog.Active = active
}

// FundGrantProgram deposits aUSD into a grant program budget at 0% fee.
func FundGrantProgram(cur realm, programID, amountAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if amountAusd == 0 {
		panic(types.ErrInvalidAmount)
	}
	prog := mustGetProgram(programID)
	if !prog.Active {
		panic(ErrProgramInactive)
	}
	caller := cur.Previous().Address()
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(amountAusd))
	prog.BudgetAusd += amountAusd
	totalFundedAusd += amountAusd

	chain.Emit("GrantProgramFunded", "program_id", strconv.FormatUint(programID, 10), "funder", caller.String(), "amount_ausd", strconv.FormatUint(amountAusd, 10))
}

// WithdrawUnallocatedGrant lets the DAO sponsor reclaim unallocated grant budget at 0% fee.
func WithdrawUnallocatedGrant(cur realm, programID, amountAusd uint64, to address) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if amountAusd == 0 || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	prog := mustGetProgram(programID)
	caller := cur.Previous().Address()
	if caller != prog.Sponsor && caller != admin {
		panic(types.ErrUnauthorized)
	}
	if prog.BudgetAusd < amountAusd {
		panic(ErrInsufficientBudget)
	}
	prog.BudgetAusd -= amountAusd
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(amountAusd))
	chain.Emit("GrantBudgetWithdrawn", "program_id", strconv.FormatUint(programID, 10), "to", to.String(), "amount_ausd", strconv.FormatUint(amountAusd, 10))
}

// SponsorRealmLease opens a zero-upfront storage lease for a dApp realm on storage_vault_v1,
// locking RefundRecipient = selfAddr so the tenant cannot drain DAO escrow.
func SponsorRealmLease(
	cur realm,
	programID uint64,
	label string,
	targetRealmPath string,
	tenant address,
	sponsorAddr address,
	leasedUgnot uint64,
	initialDepositAusd uint64,
	baseBountyAusd uint64,
	maxBountyAusd uint64,
	maxSweepAusd uint64,
	packedObs string,
) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}

	prog := mustGetProgram(programID)
	if !prog.Active {
		panic(ErrProgramInactive)
	}
	caller := cur.Previous().Address()
	if caller != prog.Sponsor && caller != admin {
		panic(types.ErrUnauthorized)
	}
	if leasedUgnot == 0 || initialDepositAusd == 0 || !tenant.IsValid() || tenant == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if leasedUgnot > prog.MaxLeaseUgnot || initialDepositAusd > prog.MaxDepositAusd {
		panic(ErrQuotaExceeded)
	}
	if prog.BudgetAusd < initialDepositAusd {
		panic(ErrInsufficientBudget)
	}
	if !sponsorAddr.IsValid() {
		sponsorAddr = prog.Sponsor
	}

	prog.BudgetAusd -= initialDepositAusd
	prog.AllocatedAusd += initialDepositAusd
	totalSponsoredAusd += initialDepositAusd

	vaultAddr := storage_vault_v1.Address()
	grc20reg.Approve(0, cur, ausd.RegistryKey, vaultAddr, mustInt64(initialDepositAusd))
	leaseID := storage_vault_v1.OpenSponsoredLease(
		cross(cur),
		label,
		targetRealmPath,
		tenant,
		sponsorAddr,
		selfAddr,
		leasedUgnot,
		initialDepositAusd,
		baseBountyAusd,
		maxBountyAusd,
		maxSweepAusd,
		packedObs,
	)

	sl := &SponsoredLease{
		LeaseID:            leaseID,
		ProgramID:          programID,
		Tenant:             tenant,
		TargetRealmPath:    targetRealmPath,
		InitialDepositAusd: initialDepositAusd,
		Active:             true,
	}
	sponsoredLeases.Set(strconv.FormatUint(leaseID, 10), sl)
	leaseIDs = append(leaseIDs, leaseID)

	chain.Emit(
		"SponsoredLeaseOpened",
		"program_id", strconv.FormatUint(programID, 10),
		"lease_id", strconv.FormatUint(leaseID, 10),
		"tenant", tenant.String(),
		"deposit_ausd", strconv.FormatUint(initialDepositAusd, 10),
	)
	return leaseID
}

// RouteProtocolRevenue pulls aUSD protocol revenue, collects the 5% B2B platform fee,
// and splits net proceeds 60% TopUpRentAusd / 40% DAO grant recoupment (100% top-up once recouped).
func RouteProtocolRevenue(cur realm, leaseID, amountAusd uint64) (topUpAusd, recoupedAusd, platformFeeAusd uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if amountAusd == 0 {
		panic(types.ErrInvalidAmount)
	}
	sl := mustGetSponsoredLease(leaseID)
	if !sl.Active {
		panic(ErrSponsoredInactive)
	}
	prog := mustGetProgram(sl.ProgramID)

	caller := cur.Previous().Address()
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(amountAusd))

	if platformFeeBps > 0 {
		platformFeeAusd, _ = fp.MulDivDown(amountAusd, platformFeeBps, fp.BpsScale)
	}
	netRev := fp.SatSubU64(amountAusd, platformFeeAusd)
	if platformFeeAusd > 0 {
		treasuryFeeAusd += platformFeeAusd
		totalPlatformFees += platformFeeAusd
	}

	remainingToRecoup := fp.SatSubU64(sl.InitialDepositAusd, sl.RecoupedAusd)
	if remainingToRecoup == 0 {
		topUpAusd = netRev
		recoupedAusd = 0
	} else {
		rawTopUp, _ := fp.MulDivDown(netRev, topUpSplitBps, fp.BpsScale)
		rawRecoup := fp.SatSubU64(netRev, rawTopUp)
		if rawRecoup > remainingToRecoup {
			recoupedAusd = remainingToRecoup
			topUpAusd = netRev - recoupedAusd
		} else {
			recoupedAusd = rawRecoup
			topUpAusd = netRev - recoupedAusd
		}
	}

	if recoupedAusd > 0 {
		prog.BudgetAusd += recoupedAusd
		sl.RecoupedAusd += recoupedAusd
		totalRecoupedToDaos += recoupedAusd
	}

	if topUpAusd > 0 {
		vaultAddr := storage_vault_v1.Address()
		grc20reg.Approve(0, cur, ausd.RegistryKey, vaultAddr, mustInt64(topUpAusd))
		storage_vault_v1.TopUpRentAusd(cross(cur), leaseID, topUpAusd)
		sl.TotalTopUpAusd += topUpAusd
	}

	sl.CumulativeRevenueAusd += amountAusd
	sl.CreditTier = tierForRevenue(sl.CumulativeRevenueAusd)
	totalRevenueRouted += amountAusd

	chain.Emit(
		"ProtocolRevenueRouted",
		"lease_id", strconv.FormatUint(leaseID, 10),
		"gross_ausd", strconv.FormatUint(amountAusd, 10),
		"platform_fee_ausd", strconv.FormatUint(platformFeeAusd, 10),
		"topup_ausd", strconv.FormatUint(topUpAusd, 10),
		"recouped_ausd", strconv.FormatUint(recoupedAusd, 10),
		"credit_tier", strconv.FormatUint(uint64(sl.CreditTier), 10),
	)
	return topUpAusd, recoupedAusd, platformFeeAusd
}

// CloseSponsoredLease closes the vault lease (or reconciles an already-closed refund sent to selfAddr)
// and returns 100% of remaining escrowed aUSD back to the DAO program budget at 0% fee.
func CloseSponsoredLease(cur realm, leaseID uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)

	sl := mustGetSponsoredLease(leaseID)
	if !sl.Active {
		panic(ErrSponsoredInactive)
	}
	prog := mustGetProgram(sl.ProgramID)
	caller := cur.Previous().Address()
	if caller != prog.Sponsor && caller != sl.Tenant && caller != admin {
		panic(types.ErrUnauthorized)
	}

	var refund uint64
	if storage_vault_v1.IsLeaseActive(leaseID) {
		refund = storage_vault_v1.CloseLease(cross(cur), leaseID)
	} else {
		untracked := fp.SatSubU64(safeAusdBalance(selfAddr), totalProgramBudgets()+treasuryFeeAusd)
		maxRecoverable := sl.InitialDepositAusd + sl.TotalTopUpAusd
		refund = fp.MinU64(untracked, maxRecoverable)
	}

	sl.Active = false
	sl.TotalRefundedAusd = refund
	prog.AllocatedAusd = fp.SatSubU64(prog.AllocatedAusd, sl.InitialDepositAusd)
	if refund > 0 {
		prog.BudgetAusd += refund
	}

	chain.Emit(
		"SponsoredLeaseClosed",
		"program_id", strconv.FormatUint(prog.ProgramID, 10),
		"lease_id", strconv.FormatUint(leaseID, 10),
		"refund_ausd", strconv.FormatUint(refund, 10),
	)
	return refund
}

// ---------------------------------------------------------------- Invariants & Observability

func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("storage_grants invariant: non-zero reentrancyDepth")
	}
	required := totalProgramBudgets() + treasuryFeeAusd
	bal := safeAusdBalance(selfAddr)
	if bal < required {
		return errors.New("storage_grants invariant: ausd balance < total budgets + treasury fees")
	}
	return nil
}

func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func ExportGrantsJSON() string {
	var pb strings.Builder
	pb.WriteByte('[')
	for i, id := range programIDs {
		if i > 0 {
			pb.WriteByte(',')
		}
		p := programs.Get(strconv.FormatUint(id, 10)).(*GrantProgram)
		pb.WriteString(`{"program_id":` + strconv.FormatUint(p.ProgramID, 10) +
			`,"name":"` + p.Name + `"` +
			`,"sponsor":"` + p.Sponsor.String() + `"` +
			`,"budget_ausd":` + strconv.FormatUint(p.BudgetAusd, 10) +
			`,"allocated_ausd":` + strconv.FormatUint(p.AllocatedAusd, 10) +
			`,"max_lease_ugnot":` + strconv.FormatUint(p.MaxLeaseUgnot, 10) +
			`,"max_deposit_ausd":` + strconv.FormatUint(p.MaxDepositAusd, 10) +
			`,"active":` + strconv.FormatBool(p.Active) + `}`)
	}
	pb.WriteByte(']')

	var lb strings.Builder
	lb.WriteByte('[')
	for i, id := range leaseIDs {
		if i > 0 {
			lb.WriteByte(',')
		}
		sl := sponsoredLeases.Get(strconv.FormatUint(id, 10)).(*SponsoredLease)
		lb.WriteString(`{"lease_id":` + strconv.FormatUint(sl.LeaseID, 10) +
			`,"program_id":` + strconv.FormatUint(sl.ProgramID, 10) +
			`,"tenant":"` + sl.Tenant.String() + `"` +
			`,"target_realm":"` + sl.TargetRealmPath + `"` +
			`,"initial_deposit_ausd":` + strconv.FormatUint(sl.InitialDepositAusd, 10) +
			`,"recouped_ausd":` + strconv.FormatUint(sl.RecoupedAusd, 10) +
			`,"total_topup_ausd":` + strconv.FormatUint(sl.TotalTopUpAusd, 10) +
			`,"cumulative_revenue_ausd":` + strconv.FormatUint(sl.CumulativeRevenueAusd, 10) +
			`,"credit_tier":` + strconv.FormatUint(uint64(sl.CreditTier), 10) +
			`,"active":` + strconv.FormatBool(sl.Active) + `}`)
	}
	lb.WriteByte(']')

	return `{"address":"` + selfAddr.String() + `"` +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"platform_fee_bps":` + strconv.FormatUint(platformFeeBps, 10) +
		`,"topup_split_bps":` + strconv.FormatUint(topUpSplitBps, 10) +
		`,"treasury_fee_ausd":` + strconv.FormatUint(treasuryFeeAusd, 10) +
		`,"total_platform_fees":` + strconv.FormatUint(totalPlatformFees, 10) +
		`,"total_funded_ausd":` + strconv.FormatUint(totalFundedAusd, 10) +
		`,"total_sponsored_ausd":` + strconv.FormatUint(totalSponsoredAusd, 10) +
		`,"total_revenue_routed":` + strconv.FormatUint(totalRevenueRouted, 10) +
		`,"total_recouped_to_daos":` + strconv.FormatUint(totalRecoupedToDaos, 10) +
		`,"programs":` + pb.String() +
		`,"sponsored_leases":` + lb.String() + `}`
}

func Render(path string) string {
	_ = path
	return "# AstroLend Storage Grants & Rev-Share Paymaster (`storage_grants_v1`)\n\n" +
		"- B2B Platform Fee: `" + strconv.FormatUint(platformFeeBps, 10) + " bps`\n" +
		"- Programs: `" + strconv.Itoa(len(programIDs)) + "`\n" +
		"- Sponsored Leases: `" + strconv.Itoa(len(leaseIDs)) + "`\n" +
		"- Revenue Routed (uaUSD): `" + strconv.FormatUint(totalRevenueRouted, 10) + "`\n" +
		"- Recouped to DAOs (uaUSD): `" + strconv.FormatUint(totalRecoupedToDaos, 10) + "`\n"
}
