// Package core_v1 implements AstroLend's immutable isolated-market lending core.
//
// Architectural & security guarantees:
//   - Zero EVM proxies; zero compile-time imports of IRMs, Oracles, or Vaults.
//   - Pluggable IRM, PriceOracle, and AssetAdapter modules registered via Gno interfaces.
//   - Strictly isolated per-MarketID debt, collateral, caps, InsuranceReserve, and bad-debt socialization.
//   - Physical escrow accounting checked on every TransferFrom and verified by CheckInvariants().
//   - Active AVL deletion when user positions return to zero (GnoVM storage deposit reclamation).
//   - Non-reentrant lock around all mutating calls and FlashLoan callbacks.
package core_v1

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/interfaces"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultFlashLoanFeeBps   = uint64(5)     // 0.05%
	MinBorrowAssets          = uint64(1_000) // minimum remaining borrow assets to block dust share-inflation
	maxInt64                 = uint64(1<<63 - 1)
)

type marketRecord struct {
	Params types.MarketParams
	State  types.MarketState
}

var (
	selfAddr          address
	admin             address
	pendingAdmin      address
	guardian          address
	feeRecipient      address
	flashLoanFeeBps   uint64
	reentrancyDepth   int
	flashLoanActive   bool
	flashLoanAssetKey string

	authorizedModules avl.Tree // address -> bool (realms allowed to register IRM/Oracle/Adapter)
	ugnotForwarders   avl.Tree // address -> bool (realms allowed to forward physical ugnot via balance-delta)
	enabledLLTVs      avl.Tree // uint64 string -> bool
	irms              avl.Tree // irmID -> interfaces.IRM
	oracles           avl.Tree // oracleID -> interfaces.PriceOracle
	assetAdapters     avl.Tree // adapterID -> interfaces.AssetAdapter

	markets   avl.Tree // string(marketID) -> *marketRecord
	marketIDs []string // deterministic enumeration order

	positions      avl.Tree // marketID + ":" + user.String() -> *types.Position
	authorizations avl.Tree // owner.String() + ":" + operator.String() -> bool

	// Physical escrow counters by canonical key ("ugnot" or "grc20:<tokenKey>")
	expectedEscrow  avl.Tree // key -> uint64
	flashFeeBuckets avl.Tree // key -> uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	guardian = deployer
	feeRecipient = deployer
	flashLoanFeeBps = DefaultFlashLoanFeeBps
}

// Address returns the core_v1 realm address.
func Address() address { return selfAddr }

// Admin returns the current protocol admin address.
func Admin() address { return admin }

// PendingAdmin returns the pending candidate admin address.
func PendingAdmin() address { return pendingAdmin }

// Guardian returns the current guardian address.
func Guardian() address { return guardian }

// FeeRecipient returns the protocol fee recipient address.
func FeeRecipient() address { return feeRecipient }

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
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

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func assertAdminOrGuardian(cur realm) {
	caller := cur.Previous().Address()
	if caller != admin && caller != guardian {
		panic(types.ErrUnauthorized)
	}
}

func mustInt64(v uint64) int64 {
	if v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func escrowKey(kind types.AssetKind, tokenKey string) string {
	switch kind {
	case types.AssetNativeUgnot:
		return "ugnot"
	case types.AssetGRC20:
		return "grc20:" + tokenKey
	default:
		return "adp:" + tokenKey
	}
}

func getTreeU64(tree *avl.Tree, key string) uint64 {
	v := tree.Get(key)
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func addExpectedEscrow(key string, delta uint64) {
	if delta == 0 {
		return
	}
	curVal := getTreeU64(&expectedEscrow, key)
	next, ok := fp.AddU64(curVal, delta)
	if !ok {
		panic(types.ErrInvalidAmount)
	}
	expectedEscrow.Set(key, next)
}

func subExpectedEscrow(key string, delta uint64) {
	if delta == 0 {
		return
	}
	curVal := getTreeU64(&expectedEscrow, key)
	if delta > curVal {
		panic(types.ErrInvariantBroken)
	}
	rem := curVal - delta
	if rem == 0 {
		expectedEscrow.Remove(key)
		return
	}
	expectedEscrow.Set(key, rem)
}

func posKey(marketID string, user address) string {
	return marketID + ":" + user.String()
}

func mustGetMarket(marketID string) *marketRecord {
	v := markets.Get(marketID)
	if v == nil {
		panic(types.ErrMarketNotFound)
	}
	return v.(*marketRecord)
}

func getPosition(marketID string, user address) types.Position {
	v := positions.Get(posKey(marketID, user))
	if v == nil {
		return types.Position{}
	}
	p := v.(*types.Position)
	return *p
}

func savePosition(marketID string, user address, pos types.Position) {
	k := posKey(marketID, user)
	if pos.IsZero() {
		positions.Remove(k) // Active Delete: reclaim GnoVM storage deposit
		return
	}
	copyPos := pos
	positions.Set(k, &copyPos)
}

func mustGetIRM(irmID string) interfaces.IRM {
	v := irms.Get(irmID)
	if v == nil {
		panic(types.ErrUnlistedModule)
	}
	return v.(interfaces.IRM)
}

func mustGetOracle(oracleID string) interfaces.PriceOracle {
	v := oracles.Get(oracleID)
	if v == nil {
		panic(types.ErrUnlistedModule)
	}
	return v.(interfaces.PriceOracle)
}

func mustGetAssetAdapter(adapterID string) interfaces.AssetAdapter {
	v := assetAdapters.Get(adapterID)
	if v == nil {
		panic(types.ErrUnlistedModule)
	}
	return v.(interfaces.AssetAdapter)
}

func isAuthorized(owner, caller address) bool {
	if caller == owner {
		return true
	}
	v := authorizations.Get(owner.String() + ":" + caller.String())
	return v != nil && v.(bool)
}

// ---------------------------------------------------------------- Custody Helpers

func pullAsset(cur realm, kind types.AssetKind, assetKey string, from address, amount uint64, auxData string) {
	if amount == 0 {
		panic(types.ErrInvalidAmount)
	}
	switch kind {
	case types.AssetNativeUgnot:
		amt64 := mustInt64(amount)
		ro := banker.NewReadonlyBanker()
		bal := uint64(ro.GetCoins(selfAddr).AmountOf("ugnot"))
		curExpected := getTreeU64(&expectedEscrow, "ugnot")

		if cur.Previous().IsUserCall() {
			origSend := unsafe.OriginSend()
			if len(origSend) != 1 || origSend[0].Denom != "ugnot" {
				panic(types.ErrInvalidAmount)
			}
			sent := origSend[0].Amount
			if sent < amt64 {
				panic(types.ErrInvalidAmount)
			}
			reqSent, ok := fp.AddU64(curExpected, uint64(sent))
			if !ok || bal < reqSent {
				panic(types.ErrInvalidAmount)
			}
			addExpectedEscrow("ugnot", amount)
			if sent > amt64 {
				b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
				b.SendCoins(selfAddr, from, chain.Coins{{Denom: "ugnot", Amount: sent - amt64}})
			}
		} else {
			caller := cur.Previous().Address()
			vFwd := ugnotForwarders.Get(caller.String())
			if vFwd == nil || !vFwd.(bool) {
				panic(types.ErrUnauthorized)
			}
			req, ok := fp.AddU64(curExpected, amount)
			if !ok || bal < req {
				panic(types.ErrInvalidAmount)
			}
			addExpectedEscrow("ugnot", amount)
		}

	case types.AssetGRC20:
		amt64 := mustInt64(amount)
		tok := grc20reg.MustGet(assetKey)
		pre := tok.BalanceOf(selfAddr)
		grc20reg.TransferFrom(0, cur, assetKey, from, selfAddr, amt64)
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != amount {
			panic(types.ErrInvalidAmount)
		}
		addExpectedEscrow(escrowKey(kind, assetKey), amount)

	case types.AssetCustomAdapter:
		adp := mustGetAssetAdapter(assetKey)
		if err := adp.ValidateTransferable(from, amount); err != nil {
			panic(err)
		}
		pre := adp.BalanceOf(selfAddr)
		if err := adp.TransferIn(cross(cur), from, amount, auxData); err != nil {
			panic(err)
		}
		post := adp.BalanceOf(selfAddr)
		if post < pre || post-pre != amount {
			panic(types.ErrInvalidAmount)
		}
		addExpectedEscrow(escrowKey(kind, assetKey), amount)

	default:
		panic(types.ErrInvalidConfig)
	}
}

func pushAsset(cur realm, kind types.AssetKind, assetKey string, to address, amount uint64, auxData string) {
	if amount == 0 {
		return
	}
	if !to.IsValid() {
		panic(types.ErrInvalidConfig)
	}
	if to == selfAddr {
		if !flashLoanActive || kind != types.AssetGRC20 || escrowKey(kind, assetKey) != flashLoanAssetKey {
			panic(types.ErrInvalidConfig)
		}
		subExpectedEscrow(escrowKey(kind, assetKey), amount)
		return
	}
	switch kind {
	case types.AssetNativeUgnot:
		subExpectedEscrow("ugnot", amount)
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: mustInt64(amount)}})

	case types.AssetGRC20:
		subExpectedEscrow(escrowKey(kind, assetKey), amount)
		grc20reg.Transfer(0, cur, assetKey, to, mustInt64(amount))

	case types.AssetCustomAdapter:
		adp := mustGetAssetAdapter(assetKey)
		subExpectedEscrow(escrowKey(kind, assetKey), amount)
		if err := adp.TransferOut(cross(cur), to, amount, auxData); err != nil {
			panic(err)
		}

	default:
		panic(types.ErrInvalidConfig)
	}
}

// ---------------------------------------------------------------- Governance & Whitelists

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

func SetGuardian(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	guardian = addr
	chain.Emit("GuardianSet", "guardian", addr.String())
}

func SetFeeRecipient(cur realm, addr address) {
	assertAdmin(cur)
	if !addr.IsValid() || addr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	feeRecipient = addr
	chain.Emit("FeeRecipientSet", "fee_recipient", addr.String())
}

func SetFlashLoanFeeBps(cur realm, bps uint64) {
	assertAdmin(cur)
	if bps > 100 { // <= 1.00% sanity ceiling
		panic(types.ErrInvalidConfig)
	}
	flashLoanFeeBps = bps
	chain.Emit("FlashLoanFeeSet", "bps", strconv.FormatUint(bps, 10))
}

func AuthorizeModule(cur realm, moduleAddr address, allowed bool) {
	assertAdmin(cur)
	if !moduleAddr.IsValid() || moduleAddr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		authorizedModules.Remove(moduleAddr.String())
		chain.Emit("ModuleAuthorized", "module", moduleAddr.String(), "allowed", "false")
		return
	}
	authorizedModules.Set(moduleAddr.String(), true)
	chain.Emit("ModuleAuthorized", "module", moduleAddr.String(), "allowed", "true")
}

func AuthorizeUgnotForwarder(cur realm, forwarderAddr address, allowed bool) {
	assertAdmin(cur)
	if !forwarderAddr.IsValid() || forwarderAddr == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	if !allowed {
		ugnotForwarders.Remove(forwarderAddr.String())
		chain.Emit("UgnotForwarderAuthorized", "forwarder", forwarderAddr.String(), "allowed", "false")
		return
	}
	ugnotForwarders.Set(forwarderAddr.String(), true)
	chain.Emit("UgnotForwarderAuthorized", "forwarder", forwarderAddr.String(), "allowed", "true")
}

func assertAdminOrAuthorizedModule(cur realm) {
	caller := cur.Previous().Address()
	if caller == admin {
		return
	}
	if v := authorizedModules.Get(caller.String()); v != nil && v.(bool) {
		return
	}
	panic(types.ErrUnauthorized)
}

func RegisterIRM(cur realm, irmID string, irm interfaces.IRM) {
	assertAdminOrAuthorizedModule(cur)
	if irmID == "" || irm == nil || irms.Has(irmID) {
		panic(types.ErrInvalidConfig)
	}
	irms.Set(irmID, irm)
	chain.Emit("IRMRegistered", "irm_id", irmID, "caller", cur.Previous().Address().String())
}

func RegisterOracle(cur realm, oracleID string, ora interfaces.PriceOracle) {
	assertAdminOrAuthorizedModule(cur)
	if oracleID == "" || ora == nil || oracles.Has(oracleID) {
		panic(types.ErrInvalidConfig)
	}
	oracles.Set(oracleID, ora)
	chain.Emit("OracleRegistered", "oracle_id", oracleID, "caller", cur.Previous().Address().String())
}

func RegisterAssetAdapter(cur realm, adapterID string, adp interfaces.AssetAdapter) {
	assertAdminOrAuthorizedModule(cur)
	if adapterID == "" || adp == nil || assetAdapters.Has(adapterID) {
		panic(types.ErrInvalidConfig)
	}
	assetAdapters.Set(adapterID, adp)
	chain.Emit("AssetAdapterRegistered", "adapter_id", adapterID, "caller", cur.Previous().Address().String())
}

// WithdrawFlashFees withdraws accumulated GRC-20 flash loan fees from escrow to the specified recipient.
func WithdrawFlashFees(cur realm, tokenKey string, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	if tokenKey == "" || !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	key := "grc20:" + tokenKey
	amt := getTreeU64(&flashFeeBuckets, key)
	if amt == 0 {
		return 0
	}
	flashFeeBuckets.Remove(key)
	pushAsset(cur, types.AssetGRC20, tokenKey, to, amt, "")
	chain.Emit("FlashFeesWithdrawn", "token", tokenKey, "to", to.String(), "amount", strconv.FormatUint(amt, 10))
	return amt
}

// SweepSurplusUgnot sweeps unsolicited ugnot sent directly to core_v1 above tracked escrow.
func SweepSurplusUgnot(cur realm, to address) uint64 {
	enterNonReentrant()
	defer exitNonReentrant()
	assertAdmin(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	ro := banker.NewReadonlyBanker()
	bal := uint64(ro.GetCoins(selfAddr).AmountOf("ugnot"))
	need := getTreeU64(&expectedEscrow, "ugnot")
	if bal <= need {
		return 0
	}
	surplus := bal - need
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(selfAddr, to, chain.Coins{{Denom: "ugnot", Amount: mustInt64(surplus)}})
	chain.Emit("SurplusUgnotSwept", "to", to.String(), "amount", strconv.FormatUint(surplus, 10))
	return surplus
}

func EnableLLTV(cur realm, lltvBps uint64, enabled bool) {
	assertAdmin(cur)
	if lltvBps == 0 || lltvBps > types.MaxLLTVBps {
		panic(types.ErrInvalidConfig)
	}
	k := strconv.FormatUint(lltvBps, 10)
	if !enabled {
		enabledLLTVs.Remove(k)
		chain.Emit("LLTVDisabled", "lltv_bps", k)
		return
	}
	enabledLLTVs.Set(k, true)
	chain.Emit("LLTVEnabled", "lltv_bps", k)
}
