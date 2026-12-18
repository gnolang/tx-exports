// Package amm is the ZAMM singleton of Gaze.
//
// It owns the pool registry, holds pool inventory of market shares, mints and
// burns LP positions, and runs the constant product swaps of package
// p/gaze/amm. Every pool that belongs to a prediction market also carries the
// fee policy that the market realm registers here, which replaces the EVM hook
// callback with a pool local policy record.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// and ZAMM (https://github.com/zammdefi/ZAMM), Copyright (c) 2025 z0r0z, both
// used under the MIT License; the notices are in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package amm

import (
	"chain"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"strings"
	"time"

	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/feehook"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/ledger"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

var pools *avl.Tree // poolId -> *amm.Pool

func init() {
	pools = avl.NewTree()
}

// thisAddr returns the address of this realm, which holds pool inventory.
func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

// nowUnix returns the block time. Every state change of a pool reads the time
// and the height of the chain here and never takes them from its caller,
// because the price accumulator, the block-open probability, the volatility
// history, and the close halt depend on them.
func nowUnix() int64 {
	return time.Now().Unix()
}

// currentHeight returns the block height, which limits the volatility history
// to one snapshot per block and marks the first update of a block, where the
// pool records its block-open probability.
func currentHeight() int64 {
	return runtime.ChainHeight()
}

// Canonical orders the pair so that id0 sorts before id1.
func Canonical(a, b, feeId string) (string, string, string) {
	if a < b {
		return a, b, feeId
	}
	return b, a, feeId
}

// PoolIdOf returns the identity of a pool, which also names its LP token
// (LpId). It is the hash of the package path of this realm and the two ids and
// the fee tier, each with its length, so no other pool and no id that another
// realm mints into the share ledger has the same identity.
func PoolIdOf(id0, id1, feeId string) string {
	return ledger.DeriveId(shares.AmmPath, "POOL", id0, id1, feeId)
}

// PoolKey returns the canonical ids and the pool id for an unordered pair.
func PoolKey(a, b, feeId string) (string, string, string, string) {
	id0, id1, fee := Canonical(a, b, feeId)
	return id0, id1, fee, PoolIdOf(id0, id1, fee)
}

// LpId returns the ledger id of a pool LP token.
func LpId(poolId string) string {
	return "lp:" + poolId
}

// Exists reports whether a pool has been created.
func Exists(poolId string) bool {
	return pools.Has(poolId)
}

// GetPool returns a copy of a stored pool or panics. A method of a package type
// runs with the storage of the realm that owns its receiver, so a caller that
// held the stored pool could change it through the pool methods. Only this
// realm changes its pools.
func GetPool(poolId string) *amm.Pool {
	return getPool(poolId).Clone()
}

// getPool returns the stored pool or panics.
func getPool(poolId string) *amm.Pool {
	v := pools.Get(poolId)
	if v == nil {
		errors.Fail(errors.NotFound, "pool not found")
	}
	return v.(*amm.Pool)
}

func getOrCreatePool(id0, id1, feeId string) *amm.Pool {
	poolId := PoolIdOf(id0, id1, feeId)
	if v := pools.Get(poolId); v != nil {
		return v.(*amm.Pool)
	}
	p := amm.NewPool(id0, id1, feeId)
	p.Id = poolId
	pools.Set(poolId, p)
	return p
}

// OpenMarket registers a prediction market pool with its fee policy. It is
// called by the market realm when a market is created or when liquidity is
// first added for a market. Only the lifecycle realms may call it, and the
// launch fee window starts at the block time.
func OpenMarket(
	cur realm, a, b, feeId string, marketId string, close int64, yesIsToken0 bool, cfg feehook.Config,
) string {
	requireRegistrar()
	id0, id1, fee, poolId := PoolKey(a, b, feeId)
	p := getOrCreatePool(id0, id1, fee)
	if p.Hook.Active {
		if p.Hook.MarketId != marketId || p.Hook.YesIsToken0 != yesIsToken0 {
			errors.Fail(errors.State, "pool already belongs to a different market")
		}
		return poolId
	}
	p.Hook.Active = true
	p.Hook.MarketId = marketId
	p.Hook.YesIsToken0 = yesIsToken0
	p.Hook.Start = nowUnix()
	p.Hook.Config = cfg
	p.Hook.State = feehook.MarketState{Close: close, Resolved: false}
	// A pool without a market prices token0 as YES. A market whose YES is
	// token1 turns the price around, so the vault window of a pool that
	// already holds liquidity starts again (VAULT-SPEC D7).
	if !yesIsToken0 {
		p.RestartWindow(nowUnix())
	}
	emitPoolSnapshot(p)
	return poolId
}

// SyncMarket updates the lifecycle data a fee policy depends on. Only the
// lifecycle realms may call it.
func SyncMarket(cur realm, poolId string, close int64, resolved bool) {
	requireRegistrar()
	if !pools.Has(poolId) {
		return
	}
	p := getPool(poolId)
	p.Hook.State.Close = close
	p.Hook.State.Resolved = resolved
	emitPoolSnapshot(p)
}

// requireRegistrar restricts a lifecycle or policy change to the realms that
// own the market lifecycle of a pool.
func requireRegistrar() {
	prev := unsafe.PreviousRealm().PkgPath()
	if prev != shares.PammPath && prev != shares.AmmPath {
		errors.Fail(errors.Unauthorized, "caller may not change the pool lifecycle or policy")
	}
}

// SetPolicy replaces the fee policy of a pool.
func SetPolicy(cur realm, poolId string, cfg feehook.Config) {
	requireRegistrar()
	p := getPool(poolId)
	p.Hook.Config = cfg
}

// SetBootstrapStart rebases the launch fee window of a pool.
func SetBootstrapStart(cur realm, poolId string, start int64) {
	requireRegistrar()
	p := getPool(poolId)
	p.Hook.Start = start
	chain.Emit("BootstrapStartAdjusted", "poolId", poolId, "start", math.FormatI64(start))
}

// HasHook reports whether the pool carries a prediction market policy.
func HasHook(poolId string) bool {
	if !pools.Has(poolId) {
		return false
	}
	return getPool(poolId).Hook.Active
}

// CurrentFeeBps returns the live fee of a pool, or feehook.Halted.
func CurrentFeeBps(poolId string, now int64) int64 {
	if !pools.Has(poolId) {
		return feehook.Halted
	}
	p := getPool(poolId)
	if !p.Hook.Active {
		errors.Fail(errors.State, "pool has no fee policy")
	}
	return p.CurrentFeeBps(now)
}

// SpotPriceBps returns the pool probability of token0 in basis points.
func SpotPriceBps(poolId string) int64 {
	return getPool(poolId).SpotPriceBps()
}

// Reserves returns the current reserves of a pool.
func Reserves(poolId string) (*uint256.Uint, *uint256.Uint) {
	p := getPool(poolId)
	return p.Reserve0.Clone(), p.Reserve1.Clone()
}

// LpSupply returns the LP supply of a pool.
func LpSupply(poolId string) *uint256.Uint {
	return getPool(poolId).Supply.Clone()
}

// QuoteExactIn returns the output of a swap without executing it. The fee comes
// from the pool policy when one is registered.
func QuoteExactIn(poolId string, amountIn *uint256.Uint, zeroForOne bool, now int64) *uint256.Uint {
	p := getPool(poolId)
	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
		if fee > math.BPS {
			return uint256.Zero()
		}
	}
	return p.AmountOut(amountIn, zeroForOne, fee)
}

// QuoteExactOut returns the input a swap needs for an exact output, without
// executing it. The fee comes from the pool policy when one is registered.
func QuoteExactOut(poolId string, amountOut *uint256.Uint, zeroForOne bool, now int64) *uint256.Uint {
	p := getPool(poolId)
	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
		if fee > math.BPS {
			return uint256.Zero()
		}
	}
	return p.AmountIn(amountOut, zeroForOne, fee)
}

// authorizePayer checks that the caller may act for the supplied account. A
// user realm may only act for itself. The deployment realms may act for a
// position they are servicing, because they pass the verified holder.
func authorizePayer(payer address) {
	prev := unsafe.PreviousRealm()
	if prev.IsUser() {
		if prev.Address() != payer {
			errors.Fail(errors.Unauthorized, "caller may not act for this account")
		}
		return
	}
	path := prev.PkgPath()
	if path != shares.PammPath && path != shares.RouterPath && path != shares.AmmPath &&
		path != shares.GaspPath && path != shares.PmRouterPath && path != shares.OrderbookPath {
		errors.Fail(errors.Unauthorized, "unauthorized payer realm")
	}
}

// requireReceiver checks the destination of a direct user call before anything
// moves. A MsgCall passes it as a string that nothing checks, so a destination
// other than the caller must be a canonical address (errors.RequireAddress). A
// deployment realm passes its own address or a destination it checked, as it
// passes the verified holder to authorizePayer.
func requireReceiver(to address) {
	prev := unsafe.PreviousRealm()
	if prev.IsUser() && to != prev.Address() {
		errors.RequireAddress("receiver", to)
	}
}

// AddLiquidity pulls the payer shares into the pool and mints LP tokens.
func AddLiquidity(
	cur realm, payer address, a, b, feeId string, amount0Desired, amount1Desired, amount0Min, amount1Min int64, to address,
) (*uint256.Uint, *uint256.Uint, *uint256.Uint) {
	desired0 := math.Amount("amount0Desired", amount0Desired)
	desired1 := math.Amount("amount1Desired", amount1Desired)
	min0 := math.Amount("amount0Min", amount0Min)
	min1 := math.Amount("amount1Min", amount1Min)
	authorizePayer(payer)
	requireReceiver(to)
	id0, id1, fee, poolId := PoolKey(a, b, feeId)
	p := getOrCreatePool(id0, id1, fee)
	caller := payer
	self := thisAddr()

	// Pull a conservative upper bound, then return the unused remainder.
	shares.Move(cross(cur), caller, self, id0, desired0)
	shares.Move(cross(cur), caller, self, id1, desired1)

	used0, used1, liquidity := p.AddLiquidity(desired0, desired1, min0, min1, nowUnix(), currentHeight())

	// Return the difference between the offered and the used amounts.
	excess0 := math.Sub(desired0, used0)
	excess1 := math.Sub(desired1, used1)
	if !excess0.IsZero() {
		shares.Move(cross(cur), self, caller, id0, excess0)
	}
	if !excess1.IsZero() {
		shares.Move(cross(cur), self, caller, id1, excess1)
	}

	shares.Mint(cross(cur), to, LpId(poolId), liquidity)
	emitPoolSnapshot(p)
	return used0, used1, liquidity
}

// RemoveLiquidity burns LP tokens and returns the underlying shares.
func RemoveLiquidity(
	cur realm, payer address, poolId string, liquidity, amount0Min, amount1Min int64, to address,
) (*uint256.Uint, *uint256.Uint) {
	lp := math.Amount("liquidity", liquidity)
	min0 := math.Amount("amount0Min", amount0Min)
	min1 := math.Amount("amount1Min", amount1Min)
	authorizePayer(payer)
	requireReceiver(to)
	p := getPool(poolId)
	caller := payer
	self := thisAddr()

	shares.Move(cross(cur), caller, self, LpId(poolId), lp)
	shares.Burn(cross(cur), self, LpId(poolId), lp)

	a0, a1 := p.RemoveLiquidity(lp, min0, min1, nowUnix(), currentHeight())
	if !a0.IsZero() {
		shares.Move(cross(cur), self, to, p.Id0, a0)
	}
	if !a1.IsZero() {
		shares.Move(cross(cur), self, to, p.Id1, a1)
	}
	emitPoolSnapshot(p)
	return a0, a1
}

// SwapExactIn executes a swap against the pool.
func SwapExactIn(
	cur realm, payer address, poolId string, amountIn, amountOutMin int64, zeroForOne bool, to address,
) *uint256.Uint {
	input := math.Amount("amountIn", amountIn)
	minOut := math.Amount("amountOutMin", amountOutMin)
	authorizePayer(payer)
	requireReceiver(to)
	p := getPool(poolId)
	caller := payer
	self := thisAddr()
	now := nowUnix()
	height := currentHeight()

	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
		if fee > math.BPS {
			errors.Fail(errors.Halted, "market is halted")
		}
	}
	inId := p.Id1
	outId := p.Id0
	if zeroForOne {
		inId = p.Id0
		outId = p.Id1
	}
	// The price impact ceiling applies to the leg before any inventory moves,
	// which is where the source hook reverts an oversized swap.
	p.EnforcePriceImpact(input, zeroForOne, fee)
	shares.Move(cross(cur), caller, self, inId, input)
	amountOut := p.SwapExactIn(input, minOut, zeroForOne, fee, now, height)
	if !amountOut.IsZero() {
		if shares.BalanceOf(self, outId).Lt(amountOut) {
			errors.Fail(errors.Liquidity, "pool inventory below output")
		}
		shares.Move(cross(cur), self, to, outId, amountOut)
	}
	if p.Hook.Active {
		p.RecordSnapshot(now, height)
	}
	emitPoolSnapshot(p)
	return amountOut
}

// SwapExactOut executes a swap for an exact output.
func SwapExactOut(
	cur realm, payer address, poolId string, amountOut, amountInMax int64, zeroForOne bool, to address,
) *uint256.Uint {
	output := math.Amount("amountOut", amountOut)
	maxIn := math.Amount("amountInMax", amountInMax)
	authorizePayer(payer)
	requireReceiver(to)
	p := getPool(poolId)
	caller := payer
	self := thisAddr()
	now := nowUnix()
	height := currentHeight()

	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
		if fee > math.BPS {
			errors.Fail(errors.Halted, "market is halted")
		}
	}
	inId := p.Id1
	outId := p.Id0
	if zeroForOne {
		inId = p.Id0
		outId = p.Id1
	}
	// The input is only known after the pool computes it, so the pool runs first
	// and the caller is charged afterwards. The impact ceiling is checked against
	// that input before anything moves.
	requiredIn := p.AmountIn(output, zeroForOne, fee)
	if !requiredIn.IsZero() {
		p.EnforcePriceImpact(requiredIn, zeroForOne, fee)
	}
	amountIn := p.SwapExactOut(output, maxIn, zeroForOne, fee, now, height)
	shares.Move(cross(cur), caller, self, inId, amountIn)
	if shares.BalanceOf(self, outId).Lt(output) {
		errors.Fail(errors.Liquidity, "pool inventory below output")
	}
	shares.Move(cross(cur), self, to, outId, output)
	if p.Hook.Active {
		p.RecordSnapshot(now, height)
	}
	emitPoolSnapshot(p)
	return amountIn
}

// CumulativeAt returns the YES accumulator of a pool at the block time: the YES
// probability with 10^18 precision times the seconds it held, added up. It
// includes the elapsed time since the last pool update without changing the
// stored reserves or accumulator. It takes no time from its caller: a time
// before the last update has no value, and the router reads the accumulator only
// at the block time and at the close (CumulativeAtClose).
func CumulativeAt(poolId string) *uint256.Uint {
	return getPool(poolId).CumulativeAt(nowUnix())
}

// CumulativeAtClose returns a pool's YES accumulator at its market close, for a
// market that has closed. It stays exact when liquidity moves after the close:
// the first update after the close keeps the value.
func CumulativeAtClose(poolId string) *uint256.Uint {
	return getPool(poolId).CumulativeAtClose()
}

// BlockOpenYesBps returns a pool's YES probability before the first update of
// the current block, in basis points: the price at the end of the previous
// block. No trade in the block changes it, so a caller cannot move it within its
// own transaction.
func BlockOpenYesBps(poolId string) int64 {
	return getPool(poolId).BlockOpenYesBps(currentHeight())
}

// VaultWindow returns a pool's vault window at the block time (VAULT-SPEC
// D7): the highest YES probability in basis points rounded up, the lowest
// rounded down, and the smallest reserve on either side over the last
// amm.WindowSeconds, the current reserves and every update of the current
// block included. ready is false, with 10,000, 0 and zero depth, until the
// pool has held reserves on both sides under its market's orientation for that
// long. The depth is a new value that shares nothing with the pool.
func VaultWindow(poolId string) (yesHighBps, yesLowBps int64, depth *uint256.Uint, ready bool) {
	return getPool(poolId).VaultWindow(nowUnix())
}

// TimestampLast exposes the last pool update time.
func TimestampLast(poolId string) int64 {
	return getPool(poolId).BlockTimestampLast
}

// PoolCount returns the number of pools.
func PoolCount() int {
	return pools.Size()
}

// PoolState returns the reserves, the probability, the live fee, and the LP
// supply of a pool in one call. It is the getPoolState view of the source hook.
func PoolState(poolId string, now int64) (
	*uint256.Uint, *uint256.Uint, int64, int64, *uint256.Uint) {
	p := getPool(poolId)
	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
	}
	return p.Reserve0.Clone(), p.Reserve1.Clone(), p.SpotPriceBps(), fee, p.Supply.Clone()
}

// MarketIdOf returns the market a pool serves, or an empty string.
func MarketIdOf(poolId string) string {
	return getPool(poolId).Hook.MarketId
}

// PriceHistory returns the probability snapshots of a pool in the order they
// were recorded, oldest first.
func PriceHistory(poolId string) []feehook.Snapshot {
	p := getPool(poolId)
	out := make([]feehook.Snapshot, 0, feehook.SnapshotCount)
	for i := 0; i < feehook.SnapshotCount; i++ {
		slot := (p.Hook.History.Index + i) % feehook.SnapshotCount
		snap := p.Hook.History.Slots[slot]
		if snap.Timestamp == 0 {
			continue
		}
		out = append(out, snap)
	}
	return out
}

// Volatility returns the volatility fee a pool would charge right now.
func Volatility(poolId string, now int64) int64 {
	p := getPool(poolId)
	if !p.Hook.Active {
		return 0
	}
	return feehook.VolatilityFee(&p.Hook.History, now, p.Hook.Config)
}

// CloseWindowOf returns the close window in seconds and the market close time of
// a pool.
func CloseWindowOf(poolId string) (int64, int64) {
	p := getPool(poolId)
	return p.Hook.Config.CloseWindow, p.Hook.State.Close
}

// BootstrapStartOf returns the launch window origin of a pool.
func BootstrapStartOf(poolId string) int64 {
	return getPool(poolId).Hook.Start
}

// Render shows pool state.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Gaze AMM\n\n")
	b.WriteString("pools: " + itoa(pools.Size()) + "\n")
	if path == "" {
		pools.Iterate("", "", func(key string, value any) bool {
			p := value.(*amm.Pool)
			b.WriteString("\n## " + key + "\n")
			b.WriteString("- reserve0: " + p.Reserve0.String() + "\n")
			b.WriteString("- reserve1: " + p.Reserve1.String() + "\n")
			b.WriteString("- lp supply: " + p.Supply.String() + "\n")
			if p.Hook.Active {
				b.WriteString("- market: " + p.Hook.MarketId + "\n")
			}
			return false
		})
		return b.String()
	}
	p := getPool(path)
	b.WriteString("\npool " + path + "\n")
	b.WriteString("- id0: " + p.Id0 + "\n")
	b.WriteString("- id1: " + p.Id1 + "\n")
	b.WriteString("- reserve0: " + p.Reserve0.String() + "\n")
	b.WriteString("- reserve1: " + p.Reserve1.String() + "\n")
	b.WriteString("- lp supply: " + p.Supply.String() + "\n")
	b.WriteString("- probability bps: " + itoa(int(p.SpotPriceBps())) + "\n")
	return b.String()
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	out := ""
	for v > 0 {
		out = string(rune('0'+v%10)) + out
		v /= 10
	}
	if neg {
		return "-" + out
	}
	return out
}

// MaxPriceImpactBps returns the price impact limit configured in a pool
// policy, or zero when the pool has no policy. The pool enforces the limit only
// while the policy sets feehook.FlagPriceImpact; PriceImpactCeilingBps returns
// the ceiling that swaps must meet.
func MaxPriceImpactBps(poolId string) int64 {
	p := getPool(poolId)
	if !p.Hook.Active {
		return 0
	}
	return p.Hook.Config.MaxPriceImpactBps
}

// PriceImpactCeilingBps returns the price impact ceiling that every swap of a
// pool must meet, or zero when its swaps have none. It is the rule of the
// pool's EnforcePriceImpact: a pool without a policy, a policy without
// feehook.FlagPriceImpact, and a limit of zero or less set no ceiling.
func PriceImpactCeilingBps(poolId string) int64 {
	p := getPool(poolId)
	c := p.Hook.Config
	if !p.Hook.Active || !c.Enabled(feehook.FlagPriceImpact) || c.MaxPriceImpactBps <= 0 {
		return 0
	}
	return c.MaxPriceImpactBps
}

// PriceImpactOf returns the probability change a swap would cause, in basis
// points.
func PriceImpactOf(poolId string, amountIn *uint256.Uint, zeroForOne bool, now int64) int64 {
	p := getPool(poolId)
	fee := int64(0)
	if p.Hook.Active {
		fee = p.CurrentFeeBps(now)
		if fee > math.BPS {
			return math.BPS
		}
	}
	return p.PriceImpactBps(amountIn, zeroForOne, fee)
}
