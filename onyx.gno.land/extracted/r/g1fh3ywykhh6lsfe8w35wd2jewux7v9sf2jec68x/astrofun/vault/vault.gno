// Package vault custodies Believer Yield revenue for Astro Fun launches
// and tracks per-lock O(1) accumulator positions ("Sniper Tax -> Believer Yield").
//
// Solvency & Always-Exit invariants:
//   - DepositYield verifies physical QuoteAsset backing in cur.Address() >= owed + amount.
//   - ClaimYield and ClosePosition follow strict CEI and can NEVER be paused.
package vault

import (
	"chain"
	"chain/runtime"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/conviction"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/registry"
)

type launchPool struct {
	LaunchID string
	QuoteKey string
	Acc      *conviction.YieldAccumulator
}

type LockPosition struct {
	PosID        string
	LaunchID     string
	LockID       string
	QuoteKey     string
	Owner        address
	Amount       int64
	Tier         conviction.Tier
	UnlockHeight int64
	Pos          conviction.Position
}

var (
	inited      bool
	selfAddr    address
	pools       avl.Tree // launchID -> *launchPool
	positions   avl.Tree // posID -> *LockPosition
	quoteAssets avl.Tree // quoteKey -> astroiface.QuoteAsset
	owedByQuote avl.Tree // quoteKey -> int64
	posSeq      int64
)

func Init(cur realm) {
	if inited {
		panic("vault: already initialized")
	}
	if !cur.Previous().IsUserCall() || !registry.IsAdmin(cur.Previous().Address()) {
		panic("vault: admin EOA only")
	}
	selfAddr = cur.Address()
	pools = avl.Tree{}
	positions = avl.Tree{}
	quoteAssets = avl.Tree{}
	owedByQuote = avl.Tree{}
	posSeq = 0
	inited = true
	chain.Emit("VaultInit", "admin", cur.Previous().Address().String())
}

func requireInit() {
	if !inited {
		panic("vault: call Init first")
	}
}

func requireAdminOrWiring(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() && registry.IsAdmin(cur.Previous().Address()) {
		return
	}
	wiringPkg := expectedModulePkg("wiring", "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/onyx_wiring")
	wugnotPkg := expectedModulePkg("wugnot_adapter", "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/adapters/wugnot_adapter")
	if !cur.Previous().IsUserCall() && (cur.Previous().PkgPath() == wiringPkg || cur.Previous().PkgPath() == wugnotPkg) {
		return
	}
	panic("vault: not admin or wiring")
}

func expectedModulePkg(name, fallback string) string {
	if registry.Inited() {
		if p := registry.GetModule(name); p != "" {
			return p
		}
	}
	return fallback
}

func requireDepositor(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() {
		panic("vault: authorized realm caller only")
	}
	callerPkg := cur.Previous().PkgPath()
	padPkg := expectedModulePkg("pad", "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad")
	perpPkg := expectedModulePkg("perp_gate", "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/perp_gate")
	if callerPkg != padPkg && callerPkg != perpPkg {
		panic("vault: unauthorized depositor realm " + callerPkg)
	}
}

func requirePadCaller(cur realm) {
	requireInit()
	if cur.Previous().IsUserCall() {
		panic("vault: pad realm only")
	}
	padPkg := expectedModulePkg("pad", "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/pad")
	if cur.Previous().PkgPath() != padPkg {
		panic("vault: unauthorized pad caller " + cur.Previous().PkgPath())
	}
}

// RegisterQuoteAsset binds a canonical QuoteAsset adapter (admin EOA or wiring realm).
func RegisterQuoteAsset(cur realm, asset astroiface.QuoteAsset) {
	requireAdminOrWiring(cur)
	if asset == nil || strings.TrimSpace(asset.Key()) == "" {
		panic("vault: invalid quote asset")
	}
	key := asset.Key()
	quoteAssets.Set(key, asset)
	chain.Emit("VaultRegisterQuoteAsset", "quoteKey", key)
}

func getQuoteAsset(quoteKey string) astroiface.QuoteAsset {
	v, ok := quoteAssets.Get(quoteKey)
	if !ok || v == nil {
		panic("vault: unknown quote asset " + quoteKey)
	}
	a, ok := v.(astroiface.QuoteAsset)
	if !ok || a == nil {
		panic("vault: invalid quote asset entry")
	}
	return a
}

func getOwed(quoteKey string) int64 {
	v, ok := owedByQuote.Get(quoteKey)
	if !ok {
		return 0
	}
	n, _ := v.(int64)
	return n
}

func getOrCreatePool(launchID, quoteKey string) *launchPool {
	if launchID == "" || quoteKey == "" {
		panic("vault: empty launchID or quoteKey")
	}
	if v, ok := pools.Get(launchID); ok {
		lp := v.(*launchPool)
		if lp.QuoteKey != quoteKey {
			panic("vault: quoteKey mismatch for launch")
		}
		return lp
	}
	lp := &launchPool{
		LaunchID: launchID,
		QuoteKey: quoteKey,
		Acc:      conviction.NewYieldAccumulator(),
	}
	pools.Set(launchID, lp)
	return lp
}

// DepositYield credits yield revenue for a launch after verifying physical token backing in vault escrow.
func DepositYield(cur realm, launchID, quoteKey string, amount int64) {
	requireDepositor(cur)
	if amount < 0 {
		panic("vault: negative yield deposit")
	}
	if amount == 0 {
		return
	}
	asset := getQuoteAsset(quoteKey)
	curOwed := getOwed(quoteKey)
	nextOwed, ok := overflow.Add64(curOwed, amount)
	if !ok {
		panic("vault: escrow overflow")
	}
	// Fail-closed: caller must have already transferred real QuoteAsset tokens to vault's address.
	if asset.BalanceOf(cur.Address()) < nextOwed {
		panic("vault: underfunded yield deposit")
	}
	lp := getOrCreatePool(launchID, quoteKey)
	lp.Acc.Deposit(amount)
	owedByQuote.Set(quoteKey, nextOwed)
	chain.Emit("YieldDeposited", "launchID", launchID, "quoteKey", quoteKey, "amount", strconv.FormatInt(amount, 10))
}

// RegisterLockPosition registers a newly locked buyer's weighted position in the launch pool.
func RegisterLockPosition(
	cur realm,
	launchID, lockID, quoteKey string,
	owner address,
	amount int64,
	tier conviction.Tier,
	unlockHeight int64,
) string {
	requirePadCaller(cur)
	if !owner.IsValid() || amount <= 0 {
		panic("vault: invalid lock position owner or amount")
	}
	if lockID == "" {
		panic("vault: empty lockID")
	}
	if unlockHeight <= runtime.ChainHeight() {
		panic("vault: unlockHeight must be in the future")
	}
	_ = getQuoteAsset(quoteKey)
	lp := getOrCreatePool(launchID, quoteKey)
	w := conviction.LockWeight(amount, tier)
	pos := lp.Acc.AddPosition(w)

	posSeq++
	posID := "vpos_" + strconv.FormatInt(posSeq, 10)
	positions.Set(posID, &LockPosition{
		PosID:        posID,
		LaunchID:     launchID,
		LockID:       lockID,
		QuoteKey:     quoteKey,
		Owner:        owner,
		Amount:       amount,
		Tier:         tier,
		UnlockHeight: unlockHeight,
		Pos:          pos,
	})
	chain.Emit("LockPositionRegistered", "posID", posID, "launchID", launchID, "owner", owner.String(), "weight", strconv.FormatInt(w, 10))
	return posID
}

// ClaimYield pays pending Believer Yield to the lock owner. NEVER paused.
func ClaimYield(cur realm, posID string) int64 {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("vault: EOA owner only")
	}
	v, ok := positions.Get(posID)
	if !ok {
		panic("vault: unknown position " + posID)
	}
	lpPos := v.(*LockPosition)
	caller := cur.Previous().Address()
	if caller != lpPos.Owner {
		panic("vault: not position owner")
	}
	pv, ok := pools.Get(lpPos.LaunchID)
	if !ok {
		panic("vault: missing pool")
	}
	pool := pv.(*launchPool)

	// CEI: update accumulator state & escrow accounting before transferring QuoteAsset.
	payout := pool.Acc.Claim(&lpPos.Pos)
	if payout > 0 {
		curOwed := getOwed(lpPos.QuoteKey)
		if payout > curOwed {
			panic("vault: escrow solvency invariant violated")
		}
		owedByQuote.Set(lpPos.QuoteKey, curOwed-payout)
		asset := getQuoteAsset(lpPos.QuoteKey)
		if err := asset.Transfer(caller, payout, cur); err != nil {
			panic("vault: transfer failed: " + err.Error())
		}
	}
	chain.Emit("YieldClaimed", "posID", posID, "owner", caller.String(), "amount", strconv.FormatInt(payout, 10))
	return payout
}

// ClosePosition claims any final yield and removes weight once UnlockHeight is reached. NEVER paused.
func ClosePosition(cur realm, posID string) int64 {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("vault: EOA owner only")
	}
	v, ok := positions.Get(posID)
	if !ok {
		panic("vault: unknown position " + posID)
	}
	lpPos := v.(*LockPosition)
	caller := cur.Previous().Address()
	if caller != lpPos.Owner {
		panic("vault: not position owner")
	}
	if runtime.ChainHeight() < lpPos.UnlockHeight {
		panic("vault: lock period not yet expired")
	}
	pv, ok := pools.Get(lpPos.LaunchID)
	if !ok {
		panic("vault: missing pool")
	}
	pool := pv.(*launchPool)

	payout := pool.Acc.ClosePosition(&lpPos.Pos)
	if payout > 0 {
		curOwed := getOwed(lpPos.QuoteKey)
		if payout > curOwed {
			panic("vault: escrow solvency invariant violated")
		}
		owedByQuote.Set(lpPos.QuoteKey, curOwed-payout)
		asset := getQuoteAsset(lpPos.QuoteKey)
		if err := asset.Transfer(caller, payout, cur); err != nil {
			panic("vault: transfer failed: " + err.Error())
		}
	}
	chain.Emit("PositionClosed", "posID", posID, "owner", caller.String(), "finalYield", strconv.FormatInt(payout, 10))
	return payout
}

// Address returns the vault realm's on-chain address for QuoteAsset escrow transfers.
func Address() address {
	requireInit()
	return selfAddr
}

func Inited() bool {
	return inited
}

func PendingYield(posID string) int64 {
	requireInit()
	v, ok := positions.Get(posID)
	if !ok {
		return 0
	}
	lpPos := v.(*LockPosition)
	pv, ok := pools.Get(lpPos.LaunchID)
	if !ok {
		return 0
	}
	return pv.(*launchPool).Acc.Pending(lpPos.Pos)
}

func PoolStats(launchID string) (deposited, claimed, totalWeight, carry int64) {
	requireInit()
	pv, ok := pools.Get(launchID)
	if !ok {
		return 0, 0, 0, 0
	}
	acc := pv.(*launchPool).Acc
	return acc.TotalDeposited, acc.TotalClaimed, acc.TotalWeight, acc.Carry
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Believer Yield Vault\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Believer Yield Vault\n\n"
	out += "- Pools: `" + strconv.Itoa(pools.Size()) + "`\n"
	out += "- Lock Positions: `" + strconv.Itoa(positions.Size()) + "`\n\n"
	pools.Iterate("", "", func(key string, value any) bool {
		p := value.(*launchPool)
		out += "- **" + key + "** (" + p.QuoteKey + "): deposited=`" + strconv.FormatInt(p.Acc.TotalDeposited, 10) +
			"` claimed=`" + strconv.FormatInt(p.Acc.TotalClaimed, 10) +
			"` weight=`" + strconv.FormatInt(p.Acc.TotalWeight, 10) + "`\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	selfAddr = ""
	pools = avl.Tree{}
	positions = avl.Tree{}
	quoteAssets = avl.Tree{}
	owedByQuote = avl.Tree{}
	posSeq = 0
}
