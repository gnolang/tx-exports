package gimbal

import (
	"chain"
	"strings"
	"time"

	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	pl "gno.land/r/gnoswap/pool"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	wugnotKey = "gno.land/r/gnoland/wugnot.wugnot"
	gnsKey    = "gno.land/r/gnoswap/gns.GNS"
	poolFee   = uint32(3000)
	// A strategy switch is announced this long before it applies, so depositors can withdraw first.
	policyDelay = int64(86400)
	// oracleSlots must exceed the pool's observation writes in one TWAP window.
	oracleSlots = uint16(16)
	deployer    = address("g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct")
)

// VaultEntry binds an isolated pure-Go VaultState to its GnoSwap pool and GRC20 share token.
type VaultEntry struct {
	id            uint64
	name          string
	token0        string
	token1        string
	fee           uint32
	poolKey       string
	idle0         int64
	idle1         int64
	totalFees0    int64
	totalFees1    int64
	rebalances    int
	policy        string // strategy name as stored at registration
	pendingPolicy string
	pendingAt     int64
	state         *gimbal.VaultState
	token         *grc20.Token
	ledger        *grc20.PrivateLedger
}

var (
	admin       address
	treasury    address
	realmAddr   address
	realmPath   string
	locked      bool
	nextTokenID seqid.ID
	vaults      []*VaultEntry
	policies    []policyEntry
)

// A strategy's name and description are read once, at registration, and only these copies are shown.
type policyEntry struct {
	name, desc string
	policy     gimbal.RangePolicy
}

func init(cur realm) {
	admin = deployer
	treasury = deployer
	realmAddr = cur.Address()
	realmPath = cur.PkgPath()

	// gnoland-1's GNOT/GNS pool keeps one price observation, so its 5-minute
	// TWAP cannot be read for 5 minutes after any tick move or in-range
	// liquidity change, and Deposit/Compound/Rebalance would revert. Growing
	// the buffer is permissionless; every realm reading this pool benefits.
	if poolKey := pl.GetPoolPath(wugnotKey, gnsKey, poolFee); pl.ExistsPoolPath(poolKey) {
		pl.IncreaseObservationCardinalityNext(cross(cur), wugnotKey, gnsKey, poolFee, oracleSlots)
	}

	for _, p := range []gimbal.RangePolicy{gimbal.TightFeePolicy{}, gimbal.WidePassivePolicy{}, gimbal.AsymmetricTrendPolicy{}, gimbal.NarrowBandPolicy{}} {
		policies = append(policies, policyEntry{p.Name(), p.Description(), p})
	}

	initDefaultVault("WUGNOT/GNS Tight", "GIMBAL-T", "gimbal-tight", "tight-fee", 300, 60, cur)
	initDefaultVault("WUGNOT/GNS Wide", "GIMBAL-W", "gimbal-wide", "wide-passive", 1800, 300, cur)
	initDefaultVault("WUGNOT/GNS Narrow", "GIMBAL-N", "gimbal-narrow", "narrow-band", 120, 60, cur)
}

func initDefaultVault(name, symbol, slug, policyName string, halfWidth int32, cooldown int64, rlm realm) {
	poolKey := pl.GetPoolPath(wugnotKey, gnsKey, poolFee)
	center := int32(13800)
	if spot, err := pl.GetSlot0Tick(poolKey); err == nil {
		center = gimbal.AlignTickFloor(spot, 60)
	}
	lower, upper := center-halfWidth, center+halfWidth

	pol := mustFindPolicy(policyName)
	cfg := gimbal.VaultConfig{
		Manager:        admin.String(),
		Treasury:       treasury.String(),
		TickSpacing:    60,
		MaxDeviation:   120,
		Window:         300,
		PoolFeePips:    poolFee,
		RouterFeeBps:   routerFee(),
		MaxSlippageBps: 150,
		Cooldown:       cooldown,
	}
	st, err := gimbal.NewVault(cfg, pol.policy, lower, upper)
	if err != nil {
		panic("gimbal init: " + err.Error())
	}
	tok, led := grc20.NewToken("Gimbal "+name, symbol, 6, nextTokenID.Next(), rlm)
	grc20reg.Register(cross(rlm), tok, slug)
	vaults = append(vaults, &VaultEntry{
		id:      uint64(len(vaults)),
		name:    name,
		token0:  wugnotKey,
		token1:  gnsKey,
		fee:     poolFee,
		poolKey: poolKey,
		policy:  pol.name,
		state:   st,
		token:   tok,
		ledger:  led,
	})
}

func enterCall() {
	if locked {
		panic("gimbal: reentrancy guard")
	}
	locked = true
}

func exitCall() {
	locked = false
}

func mustVault(vaultID uint64) *VaultEntry {
	if int(vaultID) >= len(vaults) {
		panic(ufmt.Sprintf("gimbal: unknown vault %d", vaultID))
	}
	return vaults[vaultID]
}

func mustFindPolicy(name string) policyEntry {
	target := strings.TrimSpace(name)
	for _, p := range policies {
		if p.name == target {
			return p
		}
	}
	panic("gimbal: unknown policy " + target)
}

func policyDesc(name string) string {
	for _, p := range policies {
		if p.name == name {
			return p.desc
		}
	}
	return ""
}

func effectiveDeadline(deadline int64) int64 {
	now := time.Now().Unix()
	if deadline > 0 {
		if now > deadline {
			panic("gimbal: deadline expired")
		}
		return deadline
	}
	return now + 600
}

func validPolicyName(name string) bool {
	if len(name) == 0 || len(name) > 48 {
		return false
	}
	for _, r := range name {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_'
		if !ok {
			return false
		}
	}
	return true
}

// RegisterPolicy lets external builders or realms plug a custom readable-Go RangePolicy.
func RegisterPolicy(cur realm, policy gimbal.RangePolicy) {
	if policy == nil {
		panic("gimbal: invalid policy")
	}
	name, desc := strings.TrimSpace(policy.Name()), policy.Description()
	if !validPolicyName(name) || len(desc) > 160 {
		panic("gimbal: invalid policy metadata")
	}
	if len(policies) >= 64 {
		panic("gimbal: policy registry full")
	}
	for _, p := range policies {
		if p.name == name {
			panic("gimbal: policy already registered: " + name)
		}
	}
	policies = append(policies, policyEntry{name, desc, policy})
	chain.Emit("RegisterPolicy", "name", name, "caller", cur.Previous().Address().String())
}

// CreateVault deploys a new auto-rebalancing vault for any registered GnoSwap pool.
func CreateVault(
	cur realm,
	name string,
	symbol string,
	token0 string,
	token1 string,
	fee uint32,
	policyName string,
	maxTwapDev int32,
	cooldownSec int64,
	maxSlippageBps uint32,
) uint64 {
	enterCall()
	defer exitCall()

	// Caps, so a vault can't be created with its price guards switched off.
	if maxTwapDev <= 0 || maxTwapDev > 200 || cooldownSec < 60 || maxSlippageBps > 300 {
		panic("gimbal: invalid vault risk config")
	}
	t0, t1 := token0, token1
	if t1 < t0 {
		t0, t1 = t1, t0
	}
	if grc20reg.Get(t0) == nil || grc20reg.Get(t1) == nil {
		panic("gimbal: unregistered token in pair")
	}
	poolKey := pl.GetPoolPath(t0, t1, fee)
	if !pl.ExistsPoolPath(poolKey) {
		panic("gimbal: pool does not exist: " + poolKey)
	}
	spacing, err := pl.GetTickSpacing(poolKey)
	if err != nil {
		panic(err)
	}
	spotTick, err := pl.GetSlot0Tick(poolKey)
	if err != nil {
		panic(err)
	}

	pol := mustFindPolicy(policyName)
	lo, hi, ok := pol.policy.ComputeRange(spotTick, spotTick, spacing, 0, 0)
	if !ok || lo >= hi || lo < gimbal.MinTick || hi > gimbal.MaxTick || lo%spacing != 0 || hi%spacing != 0 {
		center := gimbal.AlignTickFloor(spotTick, spacing)
		lo = center - spacing*5
		hi = center + spacing*5
	}
	cfg := gimbal.VaultConfig{
		Manager:        cur.Previous().Address().String(),
		Treasury:       treasury.String(),
		TickSpacing:    spacing,
		MaxDeviation:   maxTwapDev,
		Window:         300,
		PoolFeePips:    fee,
		RouterFeeBps:   routerFee(),
		MaxSlippageBps: maxSlippageBps,
		Cooldown:       cooldownSec,
	}
	st, err := gimbal.NewVault(cfg, pol.policy, lo, hi)
	if err != nil {
		panic(err)
	}
	tok, led := grc20.NewToken("Gimbal "+name, symbol, 6, nextTokenID.Next(), cur)
	id := uint64(len(vaults))
	grc20reg.Register(cross(cur), tok, ufmt.Sprintf("gimbal-vault-%d", id))
	vaults = append(vaults, &VaultEntry{
		id:      id,
		name:    name,
		token0:  t0,
		token1:  t1,
		fee:     fee,
		poolKey: poolKey,
		policy:  pol.name,
		state:   st,
		token:   tok,
		ledger:  led,
	})
	chain.Emit("CreateVault", "vaultID", ufmt.Sprintf("%d", id), "poolKey", poolKey, "policy", pol.name)
	return id
}

// Deposit pulls token0/token1 via TransferFrom, optimizes ratio if single-sided,
// adds liquidity to GnoSwap, and mints composable GRC20 vault shares.
func Deposit(cur realm, vaultID uint64, amt0Desired, amt1Desired, minShares, deadline int64) int64 {
	enterCall()
	defer exitCall()

	e := mustVault(vaultID)
	caller := cur.Previous().Address()
	dl := effectiveDeadline(deadline)
	prevSupply := e.state.TotalSupply
	e.state.Config.RouterFeeBps = routerFee()
	ad := newGnoSwapAdapter(e, dl, cur)

	minted, err := e.state.Deposit(ad, caller.String(), amt0Desired, amt1Desired, minShares)
	if err != nil {
		panic("gimbal deposit: " + err.Error())
	}
	if prevSupply == 0 {
		if err := e.ledger.Mint(cur.Address(), gimbal.DeadShares); err != nil {
			panic(err)
		}
	}
	if err := e.ledger.Mint(caller, minted); err != nil {
		panic(err)
	}
	chain.Emit(
		"Deposit",
		"vaultID", ufmt.Sprintf("%d", vaultID),
		"caller", caller.String(),
		"shares", ufmt.Sprintf("%d", minted),
		"posID", ufmt.Sprintf("%d", e.state.PositionID),
	)
	return minted
}

// Withdraw burns vault shares and returns proportional position principal, fees, and idle balance.
func Withdraw(cur realm, vaultID uint64, shares, min0, min1, deadline int64) (int64, int64) {
	enterCall()
	defer exitCall()

	e := mustVault(vaultID)
	caller := cur.Previous().Address()
	dl := effectiveDeadline(deadline)
	ad := newGnoSwapAdapter(e, dl, cur)

	e.state.SyncShares(caller.String(), e.token.BalanceOf(caller))
	out0, out1, err := e.state.Withdraw(ad, caller.String(), shares, min0, min1)
	if err != nil {
		panic("gimbal withdraw: " + err.Error())
	}
	if err := e.ledger.Burn(caller, shares); err != nil {
		panic(err)
	}
	chain.Emit(
		"Withdraw",
		"vaultID", ufmt.Sprintf("%d", vaultID),
		"caller", caller.String(),
		"shares", ufmt.Sprintf("%d", shares),
		"out0", ufmt.Sprintf("%d", out0),
		"out1", ufmt.Sprintf("%d", out1),
	)
	return out0, out1
}

// Compound harvests GnoSwap fees, pays 3% to keeper & 7% to treasury, and compounds 90% in-range.
func Compound(cur realm, vaultID uint64, deadline int64) {
	enterCall()
	defer exitCall()

	e := mustVault(vaultID)
	keeper := cur.Previous().Address()
	dl := effectiveDeadline(deadline)
	e.state.Config.RouterFeeBps = routerFee()
	ad := newGnoSwapAdapter(e, dl, cur)

	if err := e.state.Compound(ad, keeper.String()); err != nil {
		panic("gimbal compound: " + err.Error())
	}
	chain.Emit("Compound", "vaultID", ufmt.Sprintf("%d", vaultID), "keeper", keeper.String(), "liquidity", e.state.Liquidity.String())
}

// Rebalance verifies TWAP safety and range trigger, withdraws liquidity, runs OptimalRebalanceSwap,
// pays 3% keeper / 7% treasury from harvested fees, and calls position.Reposition() in-place.
func Rebalance(cur realm, vaultID uint64, deadline int64) (int32, int32, string) {
	enterCall()
	defer exitCall()

	e := mustVault(vaultID)
	keeper := cur.Previous().Address()
	dl := effectiveDeadline(deadline)
	e.state.Config.RouterFeeBps = routerFee()
	ad := newGnoSwapAdapter(e, dl, cur)

	if err := e.state.Rebalance(ad, keeper.String(), time.Now().Unix()); err != nil {
		panic("gimbal rebalance: " + err.Error())
	}
	e.rebalances++
	chain.Emit(
		"Rebalance",
		"vaultID", ufmt.Sprintf("%d", vaultID),
		"keeper", keeper.String(),
		"posID", ufmt.Sprintf("%d", e.state.PositionID),
		"lower", ufmt.Sprintf("%d", e.state.Lower),
		"upper", ufmt.Sprintf("%d", e.state.Upper),
		"liquidity", e.state.Liquidity.String(),
	)
	return e.state.Lower, e.state.Upper, e.state.Liquidity.String()
}

// SetVaultPolicy switches a vault's strategy in two calls by its manager: the first announces the
// switch, the same call again at least policyDelay seconds later applies it.
func SetVaultPolicy(cur realm, vaultID uint64, policyName string) {
	enterCall()
	defer exitCall()
	e := mustVault(vaultID)
	caller := cur.Previous().Address().String()
	if caller != e.state.Config.Manager {
		panic("gimbal: only the vault manager can switch strategy")
	}
	pol := mustFindPolicy(policyName)
	now := time.Now().Unix()
	if e.pendingPolicy != pol.name {
		e.pendingPolicy, e.pendingAt = pol.name, now+policyDelay
		chain.Emit("AnnounceVaultPolicy", "vaultID", ufmt.Sprintf("%d", vaultID), "policy", pol.name, "at", ufmt.Sprintf("%d", e.pendingAt))
		return
	}
	if now < e.pendingAt {
		panic(ufmt.Sprintf("gimbal: strategy switch applies from %d", e.pendingAt))
	}
	if err := e.state.SetPolicy(caller, pol.policy); err != nil {
		panic("gimbal set policy: " + err.Error())
	}
	e.policy, e.pendingPolicy, e.pendingAt = pol.name, "", 0
	chain.Emit("SetVaultPolicy", "vaultID", ufmt.Sprintf("%d", vaultID), "policy", pol.name)
}

// Composable GRC20 surface for primary Vault 0 (GIMBAL-T), plus per-vault helpers.

func Name() string                           { return mustVault(0).token.GetName() }
func Symbol() string                         { return mustVault(0).token.GetSymbol() }
func Decimals() int                          { return mustVault(0).token.GetDecimals() }
func TotalSupply() int64                     { return mustVault(0).token.TotalSupply() }
func BalanceOf(owner address) int64          { return mustVault(0).token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return mustVault(0).token.Allowance(owner, spender) }

func Transfer(cur realm, to address, amount int64) {
	TransferVaultShares(cur, 0, to, amount)
}

func Approve(cur realm, spender address, amount int64) {
	e := mustVault(0)
	if err := e.ledger.Approve(cur.Previous().Address(), spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, owner, to address, amount int64) {
	enterCall()
	defer exitCall()
	e := mustVault(0)
	spender := cur.Previous().Address()
	if err := e.ledger.TransferFrom(owner, spender, to, amount); err != nil {
		panic(err)
	}
	e.state.SyncShares(owner.String(), e.token.BalanceOf(owner))
	e.state.SyncShares(to.String(), e.token.BalanceOf(to))
}

func BalanceOfVault(vaultID uint64, owner address) int64 {
	return mustVault(vaultID).token.BalanceOf(owner)
}

func TransferVaultShares(cur realm, vaultID uint64, to address, amount int64) {
	enterCall()
	defer exitCall()
	e := mustVault(vaultID)
	from := cur.Previous().Address()
	if err := e.ledger.Transfer(from, to, amount); err != nil {
		panic(err)
	}
	e.state.SyncShares(from.String(), e.token.BalanceOf(from))
	e.state.SyncShares(to.String(), e.token.BalanceOf(to))
}
