// Package vault_v1 implements AstroLend's Layer 3 Curated Yield Vault (alAUSD)
// with MAX_MARKETS_PER_VAULT=5, Asymmetric Timelock governance, zero-migration
// multi-core reallocation (core_v1 -> core_v2), and Management+Performance fees.
package vault_v2

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrooracle/types_v2"
	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/math"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nym-astro000/astrooracle/por_v2"
	"gno.land/r/nym-astro000/astrolend_beta/core_v1"
	"gno.land/r/nym-astro000/astrolend_beta/oracle_adapter"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DeadSharesRecipientPath  = "gno.land/r/nym-astro000/astrolend_beta/dead_shares"
	DeadSharesFloor          = uint64(1_000)
	maxInt64                 = uint64(1<<63 - 1)
)

var (
	Token       *grc20.Token
	ledger      *grc20.PrivateLedger
	userTeller  grc20.Teller
	RegistryKey string

	selfAddr          address
	owner             address
	pendingOwner      address
	curator           address
	allocator         address
	guardian          address
	feeRecipient      address
	platformRecipient address
	platformSplitBps  uint64

	loanTokenKey string
	paused       bool
	timelockSec  int64

	mgmtFeeBps             uint64
	perfFeeBps             uint64
	lastTotalAssets        uint64
	highWaterSharePriceWad types_v2.U128
	lastFeeTime            int64
	idleAssets             uint64
	reentrancyDepth        int
	bootstrapSealed        bool

	pendingGuardian        address
	pendingGuardianValidAt int64
	pendingTimelock        types.PendingUint64
	pendingMgmtFee         types.PendingUint64
	pendingPerfFee         types.PendingUint64
	pendingCaps            avl.Tree // mKey -> *types.PendingCap

	cores         avl.Tree // coreID -> interfaces.LendingCore
	marketConfigs avl.Tree // mKey -> *types.VaultMarketConfig
	supplyQueue   []string // mKeys (<= 5)
	withdrawQueue []string // mKeys (<= 5, no duplicates)
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	owner = deployer
	curator = deployer
	allocator = deployer
	guardian = deployer
	feeRecipient = deployer
	platformRecipient = deployer
	platformSplitBps = 0 // 0 for Astro Flagship Vault; 2000 (20%) for B2B partner vaults
	loanTokenKey = ausd.RegistryKey
	timelockSec = types.DefaultTimelockSec
	lastFeeTime = time.Now().Unix()
	highWaterSharePriceWad = fp.U128From64(fp.WAD)

	Token, ledger = grc20.NewToken("AstroLend Prime aUSD", "alAUSD", 9, seqid.ID(0), cur)
	userTeller = ledger.CallerTeller()
	RegistryKey = grc20reg.Register(cross(cur), Token, "")

	cores.Set("core_v1", core_v1.CoreAdapter())
}

// ---------------------------------------------------------------- GRC-20 Share Interface

func GetName() string                              { return Token.GetName() }
func GetSymbol() string                            { return Token.GetSymbol() }
func GetDecimals() int                             { return Token.GetDecimals() }
func TotalSupply() int64                           { return Token.TotalSupply() }
func BalanceOf(a address) int64                    { return Token.BalanceOf(a) }
func Allowance(o, s address) int64                 { return Token.Allowance(o, s) }
func Transfer(cur realm, to address, amt int64)    { checkErr(userTeller.Transfer(0, cur, to, amt)) }
func Approve(cur realm, sp address, amt int64)     { checkErr(userTeller.Approve(0, cur, sp, amt)) }
func TransferFrom(cur realm, f, t address, a int64) { checkErr(userTeller.TransferFrom(0, cur, f, t, a)) }

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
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

func inWithdrawQueue(k string) bool {
	for _, w := range withdrawQueue {
		if w == k {
			return true
		}
	}
	return false
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func assertOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic(types.ErrUnauthorized)
	}
}

func assertCurator(cur realm) {
	c := cur.Previous().Address()
	if c != owner && c != curator {
		panic(types.ErrUnauthorized)
	}
}

func assertAllocator(cur realm) {
	c := cur.Previous().Address()
	if c != owner && c != curator && c != allocator {
		panic(types.ErrUnauthorized)
	}
}

func assertGuardianOrAllocator(cur realm) {
	c := cur.Previous().Address()
	if c != owner && c != curator && c != allocator && c != guardian {
		panic(types.ErrUnauthorized)
	}
}

func assertOwnerOrGuardian(cur realm) {
	c := cur.Previous().Address()
	if c != owner && c != guardian {
		panic(types.ErrUnauthorized)
	}
}

func Owner() address             { return owner }
func PendingOwner() address      { return pendingOwner }
func Address() address           { return selfAddr }
func TimelockSec() int64         { return timelockSec }
func IdleAssets() uint64         { return idleAssets }
func SetPaused(cur realm, p bool) {
	if !p {
		assertOwner(cur)
	} else {
		assertOwnerOrGuardian(cur)
	}
	paused = p
}

func rejectUnexpectedSend(cur realm) {
	if len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func CancelPendingOwner(cur realm) {
	assertOwner(cur)
	pendingOwner = address("")
}

func ProposeOwner(cur realm, candidate address) {
	assertOwner(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingOwner = candidate
	chain.Emit("VaultOwnerProposed", "owner", owner.String(), "candidate", candidate.String())
}

func AcceptOwner(cur realm) {
	if !pendingOwner.IsValid() || cur.Previous().Address() != pendingOwner {
		panic(types.ErrUnauthorized)
	}
	old := owner
	owner = pendingOwner
	pendingOwner = address("")
	chain.Emit("VaultOwnerAccepted", "old", old.String(), "new", owner.String())
}

func mKey(coreID string, marketID types.MarketID) string {
	return coreID + ":" + string(marketID)
}

func getCore(coreID string) interfaces.LendingCore {
	v := cores.Get(coreID)
	if v == nil {
		panic(types.ErrMarketNotFound)
	}
	return v.(interfaces.LendingCore)
}

func getCfg(k string) *types.VaultMarketConfig {
	v := marketConfigs.Get(k)
	if v == nil {
		return nil
	}
	return v.(*types.VaultMarketConfig)
}

// ---------------------------------------------------------------- Role & Core Management

func SetRoles(cur realm, newCurator, newAllocator, newGuardian, newFeeRec, newPlatRec address, platSplitBps uint64) {
	assertOwner(cur)
	if !newCurator.IsValid() || !newAllocator.IsValid() || !newGuardian.IsValid() || !newFeeRec.IsValid() || !newPlatRec.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	if platSplitBps > types.MaxPlatformSplit {
		panic(types.ErrInvalidConfig)
	}
	// MED-05: Once vault holds depositors, guardian replacement MUST go through timelock.
	if bootstrapSealed && newGuardian != guardian {
		panic(types.ErrTimelockNotElapsed)
	}
	curator = newCurator
	allocator = newAllocator
	guardian = newGuardian
	feeRecipient = newFeeRec
	platformRecipient = newPlatRec
	platformSplitBps = platSplitBps
}

func ProposeGuardian(cur realm, newGuardian address) {
	assertOwner(cur)
	if !newGuardian.IsValid() || newGuardian == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingGuardian = newGuardian
	pendingGuardianValidAt = time.Now().Unix() + timelockSec
	chain.Emit("VaultGuardianProposed", "candidate", newGuardian.String(), "valid_at", strconv.FormatInt(pendingGuardianValidAt, 10))
}

func AcceptGuardian(cur realm) {
	assertOwner(cur)
	if !pendingGuardian.IsValid() {
		panic(types.ErrNoPendingChange)
	}
	if time.Now().Unix() < pendingGuardianValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	guardian = pendingGuardian
	pendingGuardian = address("")
	pendingGuardianValidAt = 0
	chain.Emit("VaultGuardianAccepted", "guardian", guardian.String())
}

func RevokePendingGuardian(cur realm) {
	assertOwnerOrGuardian(cur)
	pendingGuardian = address("")
	pendingGuardianValidAt = 0
}

func RegisterCore(cur realm, coreID string, core interfaces.LendingCore) {
	assertOwner(cur)
	if coreID == "" || core == nil || cores.Has(coreID) {
		panic(types.ErrInvalidConfig)
	}
	cores.Set(coreID, core)
	chain.Emit("VaultCoreRegistered", "core_id", coreID, "core_addr", core.Address().String())
}

// ---------------------------------------------------------------- Asymmetric Timelock Governance

// SubmitTimelock: raising timelock applies IMMEDIATELY; lowering waits current timelockSec.
func SubmitTimelock(cur realm, newTimelockSec int64) {
	assertOwner(cur)
	if newTimelockSec < types.MinTimelockSec || newTimelockSec > types.MaxTimelockSec {
		panic(types.ErrInvalidConfig)
	}
	if newTimelockSec >= timelockSec {
		timelockSec = newTimelockSec
		pendingTimelock = types.PendingUint64{}
		chain.Emit("TimelockIncreased", "sec", strconv.FormatInt(newTimelockSec, 10))
		return
	}
	now := time.Now().Unix()
	pendingTimelock = types.PendingUint64{
		Value:   uint64(newTimelockSec),
		ValidAt: now + timelockSec,
		Pending: true,
	}
	chain.Emit("TimelockSubmitted", "sec", strconv.FormatInt(newTimelockSec, 10), "valid_at", strconv.FormatInt(pendingTimelock.ValidAt, 10))
}

func AcceptTimelock(cur realm) {
	assertOwner(cur)
	if !pendingTimelock.Pending {
		panic(types.ErrNoPendingChange)
	}
	if time.Now().Unix() < pendingTimelock.ValidAt {
		panic(types.ErrTimelockNotElapsed)
	}
	timelockSec = int64(pendingTimelock.Value)
	pendingTimelock = types.PendingUint64{}
	chain.Emit("TimelockAccepted", "sec", strconv.FormatInt(timelockSec, 10))
}

func RevokePendingTimelock(cur realm) {
	assertOwnerOrGuardian(cur)
	pendingTimelock = types.PendingUint64{}
}

// SubmitCap: lowering cap applies IMMEDIATELY (curator or guardian); raising cap / enabling new market waits timelockSec (curator/owner).
func SubmitCap(cur realm, coreID, marketID string, newCapAssets uint64) {
	core := getCore(coreID)
	mp, _, ok := core.GetMarket(types.MarketID(marketID))
	if !ok || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != loanTokenKey {
		panic(types.ErrMarketNotFound)
	}

	k := mKey(coreID, types.MarketID(marketID))
	cfg := getCfg(k)
	if cfg != nil && newCapAssets <= cfg.CapAssets {
		// MED-05: Guardian may immediately reduce/zero caps on distressed markets.
		c := cur.Previous().Address()
		if c != owner && c != curator && c != guardian {
			panic(types.ErrUnauthorized)
		}
		// Risk reduction takes effect immediately!
		cfg.CapAssets = newCapAssets
		if newCapAssets == 0 {
			cfg.RemovableAt = time.Now().Unix()
		}
		pendingCaps.Remove(k)
		chain.Emit("MarketCapReducedImmediate", "key", k, "cap", strconv.FormatUint(newCapAssets, 10))
		return
	}
	assertCurator(cur)
	if cfg == nil && len(withdrawQueue) >= types.MaxVaultMarkets {
		panic(types.ErrMaxMarketsExceeded)
	}

	validAt := time.Now().Unix() + timelockSec
	pendingCaps.Set(k, &types.PendingCap{
		CoreID:   coreID,
		MarketID: types.MarketID(marketID),
		Cap:      newCapAssets,
		ValidAt:  validAt,
	})
	chain.Emit("MarketCapSubmitted", "key", k, "cap", strconv.FormatUint(newCapAssets, 10), "valid_at", strconv.FormatInt(validAt, 10))
}

func AcceptCap(cur realm, coreID, marketID string) {
	assertCurator(cur)
	k := mKey(coreID, types.MarketID(marketID))
	raw := pendingCaps.Get(k)
	if raw == nil {
		panic(types.ErrNoPendingChange)
	}
	pc := raw.(*types.PendingCap)
	if time.Now().Unix() < pc.ValidAt {
		panic(types.ErrTimelockNotElapsed)
	}

	cfg := getCfg(k)
	if cfg == nil {
		if len(withdrawQueue) >= types.MaxVaultMarkets {
			panic(types.ErrMaxMarketsExceeded)
		}
		cfg = &types.VaultMarketConfig{
			CoreID:    pc.CoreID,
			MarketID:  pc.MarketID,
			CapAssets: pc.Cap,
			Enabled:   true,
		}
		marketConfigs.Set(k, cfg)
		supplyQueue = append(supplyQueue, k)
		withdrawQueue = append(withdrawQueue, k)
	} else {
		cfg.CapAssets = pc.Cap
		cfg.Enabled = true
	}
	pendingCaps.Remove(k)
	chain.Emit("MarketCapAccepted", "key", k, "cap", strconv.FormatUint(pc.Cap, 10))
}

func RevokePendingCap(cur realm, coreID, marketID string) {
	assertOwnerOrGuardian(cur)
	pendingCaps.Remove(mKey(coreID, types.MarketID(marketID)))
}

// SubmitFees: lowering fee is immediate; raising fee waits timelockSec.
func SubmitFees(cur realm, newMgmtBps, newPerfBps uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertOwner(cur)
	if newMgmtBps > types.MaxVaultMgmtBps || newPerfBps > types.MaxVaultPerfBps {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	accrueVaultFeesInternal(now)
	if newMgmtBps <= mgmtFeeBps {
		mgmtFeeBps = newMgmtBps
		pendingMgmtFee = types.PendingUint64{}
	} else {
		pendingMgmtFee = types.PendingUint64{Value: newMgmtBps, ValidAt: now + timelockSec, Pending: true}
	}
	if newPerfBps <= perfFeeBps {
		perfFeeBps = newPerfBps
		pendingPerfFee = types.PendingUint64{}
	} else {
		pendingPerfFee = types.PendingUint64{Value: newPerfBps, ValidAt: now + timelockSec, Pending: true}
	}
}

func AcceptFees(cur realm) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertOwner(cur)
	now := time.Now().Unix()
	accrueVaultFeesInternal(now)
	did := false
	if pendingMgmtFee.Pending {
		if now < pendingMgmtFee.ValidAt {
			panic(types.ErrTimelockNotElapsed)
		}
		mgmtFeeBps = pendingMgmtFee.Value
		pendingMgmtFee = types.PendingUint64{}
		did = true
	}
	if pendingPerfFee.Pending {
		if now < pendingPerfFee.ValidAt {
			panic(types.ErrTimelockNotElapsed)
		}
		perfFeeBps = pendingPerfFee.Value
		pendingPerfFee = types.PendingUint64{}
		did = true
	}
	if !did {
		panic(types.ErrNoPendingChange)
	}
}

func RevokePendingFees(cur realm) {
	assertOwnerOrGuardian(cur)
	pendingMgmtFee = types.PendingUint64{}
	pendingPerfFee = types.PendingUint64{}
}

func SetQueues(cur realm, newSupplyQueue, newWithdrawQueue []string) {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAllocator(cur)
	if len(newSupplyQueue) > types.MaxVaultMarkets || len(newWithdrawQueue) > types.MaxVaultMarkets {
		panic(types.ErrMaxMarketsExceeded)
	}
	seenW := make(map[string]bool)
	for _, k := range newWithdrawQueue {
		if seenW[k] {
			panic(types.ErrDuplicateMarket)
		}
		if getCfg(k) == nil {
			panic(types.ErrMarketNotFound)
		}
		seenW[k] = true
	}
	// Every market with CapAssets > 0, pending cap, or positive allocation must remain reachable in withdrawQueue.
	// Markets removed from withdrawQueue are purged from marketConfigs so funds cannot bypass withdrawQueue.
	var toRemove []string
	now := time.Now().Unix()
	for _, k := range withdrawQueue {
		if !seenW[k] {
			cfg := getCfg(k)
			if cfg != nil {
				c := getCore(cfg.CoreID)
				pos := c.GetPosition(cfg.MarketID, selfAddr)
				if pos.SupplyShares > 0 || c.ExpectedSupplyAssets(cfg.MarketID, selfAddr, now) > 0 || cfg.CapAssets > 0 || pendingCaps.Has(k) {
					panic(types.ErrInvalidConfig)
				}
				toRemove = append(toRemove, k)
			}
		}
	}
	seenS := make(map[string]bool)
	for _, k := range newSupplyQueue {
		if seenS[k] || !seenW[k] || getCfg(k) == nil {
			panic(types.ErrInvalidConfig)
		}
		seenS[k] = true
	}
	for _, k := range toRemove {
		marketConfigs.Remove(k)
	}
	supplyQueue = newSupplyQueue
	withdrawQueue = newWithdrawQueue
}

// SetQueuesCSV provides a flat comma-separated wrapper over SetQueues for gnokey maketx call CLI use.
func SetQueuesCSV(cur realm, supplyCSV, withdrawCSV string) {
	sQueue := splitCSVKeys(supplyCSV)
	wQueue := splitCSVKeys(withdrawCSV)
	SetQueues(cur, sQueue, wQueue)
}

func splitCSVKeys(csv string) []string {
	var out []string
	for _, part := range strings.Split(csv, ",") {
		k := strings.TrimSpace(part)
		if k != "" {
			out = append(out, k)
		}
	}
	return out
}

// BootstrapMarketCap allows configuring an initial vault market cap with 0s delay
// strictly while Token.TotalSupply() == 0 (no external depositors exist yet).
// Once any vault shares are minted, this entry point is permanently locked.
func BootstrapMarketCap(cur realm, coreID, marketID string, capAssets uint64) {
	assertCurator(cur)
	if bootstrapSealed || Token.TotalSupply() != 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	core := getCore(coreID)
	mp, _, ok := core.GetMarket(types.MarketID(marketID))
	if !ok || mp.LoanKind != types.AssetGRC20 || mp.LoanTokenKey != loanTokenKey {
		panic(types.ErrMarketNotFound)
	}

	k := mKey(coreID, types.MarketID(marketID))
	cfg := getCfg(k)
	if cfg == nil {
		if len(withdrawQueue) >= types.MaxVaultMarkets {
			panic(types.ErrMaxMarketsExceeded)
		}
		cfg = &types.VaultMarketConfig{
			CoreID:    coreID,
			MarketID:  types.MarketID(marketID),
			CapAssets: capAssets,
			Enabled:   true,
		}
		marketConfigs.Set(k, cfg)
		supplyQueue = append(supplyQueue, k)
		withdrawQueue = append(withdrawQueue, k)
	} else {
		cfg.CapAssets = capAssets
		cfg.Enabled = true
	}
	pendingCaps.Remove(k)
	chain.Emit("VaultMarketBootstrapped", "key", k, "cap", strconv.FormatUint(capAssets, 10))
}

// BootstrapFees allows configuring initial management/performance fees with 0s delay
// strictly while Token.TotalSupply() == 0. Permanently locked after first deposit.
func BootstrapFees(cur realm, newMgmtBps, newPerfBps uint64) {
	assertOwner(cur)
	if bootstrapSealed || Token.TotalSupply() != 0 {
		panic(types.ErrTimelockNotElapsed)
	}
	if newMgmtBps > types.MaxVaultMgmtBps || newPerfBps > types.MaxVaultPerfBps {
		panic(types.ErrInvalidConfig)
	}
	mgmtFeeBps = newMgmtBps
	perfFeeBps = newPerfBps
	pendingMgmtFee = types.PendingUint64{}
	pendingPerfFee = types.PendingUint64{}
	chain.Emit("VaultFeesBootstrapped", "mgmt_bps", strconv.FormatUint(newMgmtBps, 10), "perf_bps", strconv.FormatUint(newPerfBps, 10))
}

// ---------------------------------------------------------------- Allocation & Vault Actions

func TotalAssetsAt(nowUnix int64) uint64 {
	total := idleAssets
	for _, k := range withdrawQueue {
		cfg := getCfg(k)
		if cfg == nil {
			continue
		}
		c := getCore(cfg.CoreID)
		exp := c.ExpectedSupplyAssets(cfg.MarketID, selfAddr, nowUnix)
		nextTot, ok := fp.AddU64(total, exp)
		if !ok {
			return fp.MaxUint64
		}
		total = nextTot
	}
	return total
}

func sharePriceWadU128(assets, shares uint64) (types_v2.U128, bool) {
	vAssets, okA := fp.AddU64(assets, fp.VirtualAssets)
	vShares, okS := fp.AddU64(shares, fp.VirtualShares)
	if !okA || !okS || vShares == 0 {
		return types_v2.U128{}, false
	}
	return fp.MulDivU128x64Down(types_v2.Mul64(fp.WAD, fp.VirtualShares), vAssets, vShares)
}

func accrueVaultFeesInternal(nowUnix int64) uint64 {
	totNow := TotalAssetsAt(nowUnix)
	if nowUnix <= lastFeeTime {
		return totNow
	}
	totSh := uint64(Token.TotalSupply())
	if totSh == 0 {
		if sp, okSP := sharePriceWadU128(totNow, 0); okSP && totNow == 0 {
			highWaterSharePriceWad = sp
		} else if totNow == 0 {
			highWaterSharePriceWad = fp.U128From64(fp.WAD)
		}
		lastTotalAssets = totNow
		lastFeeTime = nowUnix
		return totNow
	}
	dt := uint64(nowUnix - lastFeeTime)
	if highWaterSharePriceWad.IsZero() {
		highWaterSharePriceWad = fp.U128From64(fp.WAD)
	}

	var mgmt uint64
	if totNow > 0 && dt > 0 && mgmtFeeBps > 0 {
		mProd := types_v2.Mul64(totNow, mgmtFeeBps)
		if m, ok := fp.MulDivU128x64ToU64Floor(mProd, dt, fp.BpsScale*fp.SecPerYear); ok {
			mgmt = m
		}
	}

	var perf uint64
	curSharePriceWad, okSP := sharePriceWadU128(totNow, totSh)
	if totSh > 0 && perfFeeBps > 0 && okSP && curSharePriceWad.Cmp(highWaterSharePriceWad) > 0 {
		gainPerShare, _ := curSharePriceWad.Sub(highWaterSharePriceWad)
		if step1, ok1 := fp.MulDivU128x64Down(gainPerShare, totSh, fp.WAD); ok1 {
			if grossGain, okG := fp.MulDivU128x64ToU64Floor(step1, 1, fp.VirtualShares); okG && grossGain > mgmt {
				netGain := grossGain - mgmt
				if p, okP := fp.MulDivDown(netGain, perfFeeBps, fp.BpsScale); okP {
					perf = p
				}
			}
		}
	}

	feeTot, okFee := fp.AddU64(mgmt, perf)
	if okFee && feeTot > 0 && feeTot < totNow {
		feeShares, ok := math.ToSharesDown(feeTot, totNow-feeTot, totSh)
		if ok && feeShares > 0 {
			platSh, _ := fp.MulDivDown(feeShares, platformSplitBps, fp.BpsScale)
			curSh := feeShares - platSh
			if curSh > 0 {
				checkErr(ledger.Mint(feeRecipient, mustInt64(curSh)))
			}
			if platSh > 0 {
				checkErr(ledger.Mint(platformRecipient, mustInt64(platSh)))
			}
		}
	}

	postSh := uint64(Token.TotalSupply())
	if postSh > 0 {
		if postSP, okPost := sharePriceWadU128(totNow, postSh); okPost && postSP.Cmp(highWaterSharePriceWad) > 0 {
			highWaterSharePriceWad = postSP
		}
	}
	lastTotalAssets = totNow
	lastFeeTime = nowUnix
	return totNow
}

func AccrueFees(_ realm) {
	enterNonReentrant()
	defer exitNonReentrant()
	accrueVaultFeesInternal(time.Now().Unix())
}

func isMarketSafeForSupply(c interfaces.LendingCore, mp types.MarketParams) bool {
	if mp.CollPoRReserveID != "" {
		if okP, _ := por_v2.AssertMintAllowed(mp.CollPoRReserveID, 0); !okP {
			return false
		}
	}
	if mp.LoanPoRReserveID != "" {
		if okP, _ := por_v2.AssertMintAllowed(mp.LoanPoRReserveID, 0); !okP {
			return false
		}
	}
	if mp.OracleID == "" {
		return true
	}
	// MED-02: Query the market's actual registered oracle (via core_v1 OracleSafeModeChecker)
	// so sALP/ALP/stGNOT adapters are never skipped.
	if osc, ok := c.(interfaces.OracleSafeModeChecker); ok {
		if mp.LoanFeedID != "" && osc.IsOracleSafeMode(mp.OracleID, mp.LoanFeedID) {
			return false
		}
		if mp.CollFeedID != "" && osc.IsOracleSafeMode(mp.OracleID, mp.CollFeedID) {
			return false
		}
		return true
	}
	ora := oracle_adapter.OracleHandle()
	if mp.LoanFeedID != "" && ora.IsSafeMode(mp.LoanFeedID) {
		return false
	}
	if mp.OracleID == "astro_oracle_v2" && mp.CollFeedID != "" && ora.IsSafeMode(mp.CollFeedID) {
		return false
	}
	return true
}

func supplyIdleToQueue(cur realm) {
	if idleAssets == 0 {
		return
	}
	now := time.Now().Unix()
	tok := grc20reg.MustGet(loanTokenKey)
	for _, k := range supplyQueue {
		if idleAssets == 0 {
			break
		}
		cfg := getCfg(k)
		if cfg == nil || !cfg.Enabled || cfg.CapAssets == 0 || !inWithdrawQueue(k) {
			continue
		}
		c := getCore(cfg.CoreID)
		c.AccrueInterest(cross(cur), string(cfg.MarketID))
		mp, st, ok := c.GetMarket(cfg.MarketID)
		if !ok || st.SupplyPaused || !isMarketSafeForSupply(c, mp) {
			continue
		}
		curAlloc := c.ExpectedSupplyAssets(cfg.MarketID, selfAddr, now)
		if curAlloc >= cfg.CapAssets {
			continue
		}
		toSupply := fp.MinU64(idleAssets, cfg.CapAssets-curAlloc)
		if st.SupplyCapAssets > 0 && st.SupplyCapAssets < fp.MaxUint64 {
			if st.TotalSupplyAssets >= st.SupplyCapAssets {
				continue
			}
			toSupply = fp.MinU64(toSupply, st.SupplyCapAssets-st.TotalSupplyAssets)
		}
		if toSupply == 0 {
			continue
		}
		// Approve core and supply
		grc20reg.Approve(0, cur, loanTokenKey, c.Address(), mustInt64(toSupply))
		pre := tok.BalanceOf(selfAddr)
		supplied, _ := c.Supply(cross(cur), string(cfg.MarketID), toSupply, 0, selfAddr)
		post := tok.BalanceOf(selfAddr)
		if post > pre || uint64(pre-post) != supplied {
			panic(types.ErrInvariantBroken)
		}
		idleAssets -= supplied
	}
}

func withdrawFromQueue(cur realm, needed uint64) {
	if needed <= idleAssets {
		return
	}
	rem := needed - idleAssets
	now := time.Now().Unix()
	tok := grc20reg.MustGet(loanTokenKey)

	for _, k := range withdrawQueue {
		if rem == 0 {
			break
		}
		cfg := getCfg(k)
		if cfg == nil {
			continue
		}
		c := getCore(cfg.CoreID)
		c.AccrueInterest(cross(cur), string(cfg.MarketID))
		_, st, ok := c.GetMarket(cfg.MarketID)
		if !ok {
			continue
		}
		availMkt := fp.SatSubU64(st.TotalSupplyAssets, st.TotalBorrowAssets)
		if availMkt == 0 {
			continue
		}
		myAssets := c.ExpectedSupplyAssets(cfg.MarketID, selfAddr, now)
		take := fp.MinU64(rem, fp.MinU64(myAssets, availMkt))
		if take == 0 {
			continue
		}
		pre := tok.BalanceOf(selfAddr)
		var pulled uint64
		if take == myAssets && st.TotalBorrowAssets == 0 && myAssets <= availMkt {
			pos := c.GetPosition(cfg.MarketID, selfAddr)
			if pos.SupplyShares > 0 {
				pulled, _ = c.Withdraw(cross(cur), string(cfg.MarketID), 0, pos.SupplyShares, selfAddr, selfAddr)
			}
		} else {
			pulled, _ = c.Withdraw(cross(cur), string(cfg.MarketID), take, 0, selfAddr, selfAddr)
		}
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != pulled {
			panic(types.ErrInvariantBroken)
		}
		idleAssets += pulled
		rem = fp.SatSubU64(rem, pulled)
	}
	if idleAssets < needed {
		panic(types.ErrInsufficientLiq)
	}
}

func Deposit(cur realm, assets, minShares uint64, receiver address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if assets == 0 || !receiver.IsValid() {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	totNow := accrueVaultFeesInternal(now)

	preSh := uint64(Token.TotalSupply())
	wasEmpty := preSh == 0
	shares, ok := math.ToSharesDown(assets, totNow, preSh)
	if !ok || shares == 0 {
		panic(types.ErrZeroShares)
	}
	userShares := shares
	if wasEmpty {
		if shares <= DeadSharesFloor {
			panic(types.ErrZeroShares)
		}
		userShares = shares - DeadSharesFloor
	}
	if userShares < minShares {
		panic(types.ErrSlippageExceeded)
	}

	caller := cur.Previous().Address()
	tok := grc20reg.MustGet(loanTokenKey)
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, loanTokenKey, caller, selfAddr, mustInt64(assets))
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != assets {
		panic(types.ErrInvalidAmount)
	}

	idleAssets += assets
	lastTotalAssets += assets
	bootstrapSealed = true
	if wasEmpty {
		checkErr(ledger.Mint(chain.PackageAddress(DeadSharesRecipientPath), mustInt64(DeadSharesFloor)))
	}
	checkErr(ledger.Mint(receiver, mustInt64(userShares)))
	if wasEmpty {
		// VAULT-C3: anchor HWM strictly to post-deposit share price (prevents pre-deposit donation fee theft).
		if initSP, okSP := sharePriceWadU128(totNow+assets, uint64(Token.TotalSupply())); okSP {
			highWaterSharePriceWad = initSP
		}
		lastFeeTime = now
	}

	supplyIdleToQueue(cur)

	chain.Emit("VaultDeposit", "caller", caller.String(), "receiver", receiver.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(userShares, 10))
	return userShares
}

func Withdraw(cur realm, assets, shares uint64, ownerAddr, receiver address) (uint64, uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	if (assets == 0) == (shares == 0) {
		panic(types.ErrInvalidAmount)
	}
	if !ownerAddr.IsValid() || !receiver.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	totNow := accrueVaultFeesInternal(now)
	totSh := uint64(Token.TotalSupply())

	if assets > 0 {
		var ok bool
		shares, ok = math.ToSharesUp(assets, totNow, totSh)
		if !ok || shares == 0 {
			panic(types.ErrZeroShares)
		}
		// VAULT-H1: enforce pro-rata floor when sharePrice < 1.0 to prevent zombie-share bricking.
		if totSh > 0 {
			if prShares, okP := fp.MulDivUp(assets, totSh, totNow); okP && prShares > shares {
				shares = prShares
			}
		}
	} else {
		var ok bool
		if shares == totSh {
			assets, ok = totNow, totNow > 0
		} else {
			assets, ok = math.ToAssetsDown(shares, totNow, totSh)
			if ok && totSh > 0 {
				if prAssets, okP := fp.MulDivDown(shares, totNow, totSh); okP && prAssets < assets {
					assets = prAssets
				}
			}
		}
		if !ok || assets == 0 {
			panic(types.ErrZeroAssets)
		}
	}

	caller := cur.Previous().Address()
	if caller != ownerAddr {
		checkErr(ledger.SpendAllowance(ownerAddr, caller, mustInt64(shares)))
	}
	checkErr(ledger.Burn(ownerAddr, mustInt64(shares)))

	withdrawFromQueue(cur, assets)
	idleAssets -= assets
	lastTotalAssets = fp.SatSubU64(lastTotalAssets, assets)

	grc20reg.Transfer(0, cur, loanTokenKey, receiver, mustInt64(assets))
	chain.Emit("VaultWithdraw", "owner", ownerAddr.String(), "receiver", receiver.String(), "assets", strconv.FormatUint(assets, 10), "shares", strconv.FormatUint(shares, 10))
	return assets, shares
}

// Reallocate shifts liquidity across markets and/or cores (enabling zero-migration core_v1 -> core_v2 upgrades).
func Reallocate(cur realm, fromCoreID, fromMarketID, toCoreID, toMarketID string, assets uint64) {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	assertAllocator(cur)
	if assets == 0 {
		panic(types.ErrInvalidAmount)
	}
	now := time.Now().Unix()
	accrueVaultFeesInternal(now)

	fromKey := mKey(fromCoreID, types.MarketID(fromMarketID))
	toKey := mKey(toCoreID, types.MarketID(toMarketID))
	fromCfg := getCfg(fromKey)
	toCfg := getCfg(toKey)
	if fromCfg == nil || toCfg == nil || !toCfg.Enabled || toCfg.CapAssets == 0 || !inWithdrawQueue(toKey) {
		panic(types.ErrMarketNotFound)
	}

	fromCore := getCore(fromCoreID)
	toCore := getCore(toCoreID)
	fromCore.AccrueInterest(cross(cur), fromMarketID)
	toCore.AccrueInterest(cross(cur), toMarketID)
	toMp, toSt, okToM := toCore.GetMarket(toCfg.MarketID)
	if !okToM || toSt.SupplyPaused || !isMarketSafeForSupply(toCore, toMp) {
		panic(types.ErrOracleSafeMode)
	}

	curTo := toCore.ExpectedSupplyAssets(toCfg.MarketID, selfAddr, now)
	nextTo, okAdd := fp.AddU64(curTo, assets)
	if !okAdd || nextTo > toCfg.CapAssets {
		panic(types.ErrSupplyCapExceeded)
	}

	tok := grc20reg.MustGet(loanTokenKey)
	pre := tok.BalanceOf(selfAddr)
	pulled, _ := fromCore.Withdraw(cross(cur), fromMarketID, assets, 0, selfAddr, selfAddr)
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != pulled {
		panic(types.ErrInvariantBroken)
	}

	grc20reg.Approve(0, cur, loanTokenKey, toCore.Address(), mustInt64(pulled))
	pre2 := tok.BalanceOf(selfAddr)
	supplied, _ := toCore.Supply(cross(cur), toMarketID, pulled, 0, selfAddr)
	post2 := tok.BalanceOf(selfAddr)
	if post2 > pre2 || uint64(pre2-post2) != supplied {
		panic(types.ErrInvariantBroken)
	}
	if pulled > supplied {
		grc20reg.Approve(0, cur, loanTokenKey, toCore.Address(), 0)
		idleAssets += (pulled - supplied)
	}
	chain.Emit("VaultReallocated", "from", fromCoreID+":"+fromMarketID, "to", toCoreID+":"+toMarketID, "assets", strconv.FormatUint(supplied, 10))
}

// EmergencyDeallocate is a 0-delay risk-reduction pull back to vault idle reserves.
// Passing assets == 0 cleanly zeroes CapAssets and removes a 100%-utilized market from supplyQueue (MED-05).
func EmergencyDeallocate(cur realm, coreID, marketID string, assets uint64) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	rejectUnexpectedSend(cur)
	assertGuardianOrAllocator(cur)
	k := mKey(coreID, types.MarketID(marketID))
	cfg := getCfg(k)
	if cfg == nil {
		panic(types.ErrMarketNotFound)
	}
	now := time.Now().Unix()
	accrueVaultFeesInternal(now)

	var pulled uint64
	if assets > 0 {
		c := getCore(coreID)
		tok := grc20reg.MustGet(loanTokenKey)
		pre := tok.BalanceOf(selfAddr)
		pulled, _ = c.Withdraw(cross(cur), marketID, assets, 0, selfAddr, selfAddr)
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != pulled {
			panic(types.ErrInvariantBroken)
		}
		idleAssets += pulled
	}
	cfg.CapAssets = 0
	cfg.RemovableAt = now
	pendingCaps.Remove(k)
	nextSQ := make([]string, 0, len(supplyQueue))
	for _, item := range supplyQueue {
		if item != k {
			nextSQ = append(nextSQ, item)
		}
	}
	supplyQueue = nextSQ
	chain.Emit("VaultEmergencyDeallocated", "key", k, "assets", strconv.FormatUint(pulled, 10))
	return pulled
}

// ---------------------------------------------------------------- Invariants & Queries

func CheckInvariants() error {
	if reentrancyDepth != 0 {
		return errors.New("vault_v2 invariant: non-zero reentrancyDepth")
	}
	if len(supplyQueue) > types.MaxVaultMarkets || len(withdrawQueue) > types.MaxVaultMarkets {
		return errors.New("vault_v2 invariant: queue exceeds MAX_MARKETS_PER_VAULT (5)")
	}
	seen := make(map[string]bool)
	for _, k := range withdrawQueue {
		if seen[k] {
			return errors.New("vault_v2 invariant: duplicate withdrawQueue entry")
		}
		seen[k] = true
	}
	for _, k := range supplyQueue {
		if !seen[k] {
			return errors.New("vault_v2 invariant: supplyQueue market missing from withdrawQueue")
		}
	}
	tok := grc20reg.Get(loanTokenKey)
	if tok == nil || tok.BalanceOf(selfAddr) < mustInt64(idleAssets) {
		return errors.New("vault_v2 invariant: physical idle token balance < idleAssets")
	}
	return nil
}

// CheckInvariantsJSON exposes CheckInvariants as JSON for off-chain solvency monitors.
func CheckInvariantsJSON() string {
	if err := CheckInvariants(); err != nil {
		return `{"ok":false,"error":` + strconv.Quote(err.Error()) + `}`
	}
	return `{"ok":true,"error":""}`
}

func formatStringSliceJSON(items []string) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, s := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.Quote(s))
	}
	b.WriteByte(']')
	return b.String()
}

func formatPendingU64JSON(p types.PendingUint64) string {
	return `{"pending":` + strconv.FormatBool(p.Pending) +
		`,"value":` + strconv.FormatUint(p.Value, 10) +
		`,"valid_at":` + strconv.FormatInt(p.ValidAt, 10) + `}`
}

func ExportVaultJSON() string {
	now := time.Now().Unix()
	var allocBuf strings.Builder
	allocBuf.WriteByte('[')
	firstAlloc := true
	for _, k := range withdrawQueue {
		cfg := getCfg(k)
		if cfg == nil {
			continue
		}
		alloc := getCore(cfg.CoreID).ExpectedSupplyAssets(cfg.MarketID, selfAddr, now)
		if !firstAlloc {
			allocBuf.WriteByte(',')
		}
		firstAlloc = false
		allocBuf.WriteString(`{"key":` + strconv.Quote(k) +
			`,"core_id":` + strconv.Quote(cfg.CoreID) +
			`,"market_id":` + strconv.Quote(string(cfg.MarketID)) +
			`,"cap_assets":` + strconv.FormatUint(cfg.CapAssets, 10) +
			`,"allocated_assets":` + strconv.FormatUint(alloc, 10) +
			`,"enabled":` + strconv.FormatBool(cfg.Enabled) + `}`)
	}
	allocBuf.WriteByte(']')

	var pendCapBuf strings.Builder
	pendCapBuf.WriteByte('[')
	firstPC := true
	pendingCaps.Iterate("", "", func(key string, val any) bool {
		pc := val.(*types.PendingCap)
		if !firstPC {
			pendCapBuf.WriteByte(',')
		}
		firstPC = false
		pendCapBuf.WriteString(`{"key":` + strconv.Quote(key) +
			`,"core_id":` + strconv.Quote(pc.CoreID) +
			`,"market_id":` + strconv.Quote(string(pc.MarketID)) +
			`,"cap_assets":` + strconv.FormatUint(pc.Cap, 10) +
			`,"valid_at":` + strconv.FormatInt(pc.ValidAt, 10) + `}`)
		return false
	})
	pendCapBuf.WriteByte(']')

	return `{"name":"` + Token.GetName() +
		`","symbol":"` + Token.GetSymbol() +
		`","vault_address":"` + selfAddr.String() +
		`","registry_key":"` + RegistryKey +
		`","loan_token_key":"` + loanTokenKey +
		`","paused":` + strconv.FormatBool(paused) +
		`,"owner":"` + owner.String() +
		`","curator":"` + curator.String() +
		`","allocator":"` + allocator.String() +
		`","guardian":"` + guardian.String() +
		`","total_supply":` + strconv.FormatInt(Token.TotalSupply(), 10) +
		`,"total_assets":` + strconv.FormatUint(TotalAssetsAt(now), 10) +
		`,"idle_assets":` + strconv.FormatUint(idleAssets, 10) +
		`,"mgmt_fee_bps":` + strconv.FormatUint(mgmtFeeBps, 10) +
		`,"perf_fee_bps":` + strconv.FormatUint(perfFeeBps, 10) +
		`,"timelock_sec":` + strconv.FormatInt(timelockSec, 10) +
		`,"markets_count":` + strconv.Itoa(len(withdrawQueue)) +
		`,"supply_queue":` + formatStringSliceJSON(supplyQueue) +
		`,"withdraw_queue":` + formatStringSliceJSON(withdrawQueue) +
		`,"allocations":` + allocBuf.String() +
		`,"pending_timelock":` + formatPendingU64JSON(pendingTimelock) +
		`,"pending_mgmt_fee":` + formatPendingU64JSON(pendingMgmtFee) +
		`,"pending_perf_fee":` + formatPendingU64JSON(pendingPerfFee) +
		`,"pending_caps":` + pendCapBuf.String() + `}`
}

func Render(_ string) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# AstroLend Curated Vault (`alAUSD`)\n\n")
	b.WriteString("- Total Assets: `" + strconv.FormatUint(TotalAssetsAt(now), 10) + "`\n")
	b.WriteString("- Idle Assets: `" + strconv.FormatUint(idleAssets, 10) + "`\n")
	b.WriteString("- Timelock: `" + strconv.FormatInt(timelockSec, 10) + "s`\n\n")
	b.WriteString("| Key | Cap | Allocated |\n|---|---:|---:|\n")
	for _, k := range withdrawQueue {
		cfg := getCfg(k)
		if cfg == nil {
			continue
		}
		alloc := getCore(cfg.CoreID).ExpectedSupplyAssets(cfg.MarketID, selfAddr, now)
		b.WriteString("| `" + k + "` | " + strconv.FormatUint(cfg.CapAssets, 10) + " | " + strconv.FormatUint(alloc, 10) + " |\n")
	}
	return b.String()
}
