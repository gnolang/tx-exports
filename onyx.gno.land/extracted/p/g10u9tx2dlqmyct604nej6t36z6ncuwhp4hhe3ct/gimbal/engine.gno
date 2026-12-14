package gimbal

import "errors"

// The realm binds account strings to authenticated addresses and runs each
// public operation in one non-reentrant transaction. Adapter errors after
// the first write panic so the VM rolls back token, position and vault writes.
type DexAdapter interface {
	GetSlot0() (U256, int32, error)
	Observe(window uint32) ([]int64, error)
	Balances() (int64, int64) // Actual vault balances, including donations.
	Pull(from string, x, y int64) error
	Pay(to string, x, y int64) error
	Swap(zeroForOne bool, input, minOut int64) (int64, int64, error)
	Mint(lower, upper int32, x, y int64) (Fill, error)
	IncreaseLiquidity(id uint64, x, y int64) (Fill, error)
	DecreaseLiquidity(id uint64, liq U256) (Removal, error)
	CollectFee(id uint64) (int64, int64, error)
	Reposition(id uint64, lower, upper int32, x, y int64) (Fill, error)
}

// Liquidity and Used amounts are incremental, including for IncreaseLiquidity.
type Fill struct {
	ID uint64
	Liquidity U256
	Used0, Used1 int64
}

// Principal excludes fees. Both components have already reached the vault.
type Removal struct { Principal0, Principal1, Fee0, Fee1 int64 }

type VaultConfig struct {
	Manager, Treasury string
	TickSpacing, MaxDeviation int32
	Window, PoolFeePips, RouterFeeBps, MaxSlippageBps uint32
	Cooldown int64
}
type RebalanceRecord struct {
	Time int64
	ID uint64
	Spot, Twap, Lower, Upper int32
}

const HistoryLimit = 16

type VaultState struct {
	Config VaultConfig
	Policy RangePolicy
	Lower, Upper int32
	PositionID uint64
	Liquidity U256
	TotalSupply, LastRebalance int64
	History []RebalanceRecord
	balances map[string]int64
}

func validBand(l, h, s int32) bool {
	return s > 0 && l >= MinTick && h <= MaxTick && l < h && l%s == 0 && h%s == 0
}
func NewVault(c VaultConfig, p RangePolicy, lower, upper int32) (*VaultState, error) {
	if c.Manager == "" || c.Treasury == "" || p == nil || !validBand(lower, upper, c.TickSpacing) ||
		c.Window == 0 || c.Cooldown < 0 || c.MaxDeviation < 0 ||
		!validFees(c.PoolFeePips, c.RouterFeeBps) || c.MaxSlippageBps >= 10000 {
		return nil, errors.New("invalid vault configuration")
	}
	return &VaultState{
		Config: c, Policy: p, Lower: lower, Upper: upper, balances: make(map[string]int64),
	}, nil
}
func (v *VaultState) SharesOf(who string) int64 { return v.balances[who] }
func (v *VaultState) SyncShares(who string, bal int64) {
	if who == "" || bal < 0 {
		panic("invalid share sync")
	}
	v.balances[who] = bal
}
func (v *VaultState) TransferShares(from, to string, amount int64) error {
	if from == "" || to == "" || amount <= 0 || v.balances[from] < amount {
		return errShares
	}
	v.balances[from] -= amount
	v.balances[to] = sum(v.balances[to], amount)
	return nil
}
func (v *VaultState) SetPolicy(caller string, p RangePolicy) error {
	if caller != v.Config.Manager || p == nil { return errors.New("invalid policy change") }
	v.Policy = p
	return nil
}
func must(e error) {
	if e != nil { panic(e.Error()) }
}
func sum(x, y int64) int64 {
	if x < 0 || y < 0 || x > maxI64-y { panic("invalid token amount") }
	return x+y
}
func bounds(l, h int32) (U256, U256) {
	a, e := TickToSqrtPriceX96(l)
	must(e)
	b, e := TickToSqrtPriceX96(h)
	must(e)
	return a, b
}
func (v *VaultState) oracle(d DexAdapter) (U256, int32, int32, error) {
	p, s, e := d.GetSlot0()
	if e != nil { return U256{}, 0, 0, e }
	if !priceOK(p) || s < MinTick || s > MaxTick { return U256{}, 0, 0, errRange }
	c, e := d.Observe(v.Config.Window)
	if e != nil { return U256{}, 0, 0, e }
	t, e := ComputeTwapTick(c, v.Config.Window)
	if e == nil && (t < MinTick || t > MaxTick) { e = errRange }
	if e == nil { e = CheckRebalanceSafety(s, t, v.Config.MaxDeviation, 0, 0, 0) }
	return p, s, t, e
}
func (v *VaultState) split(d DexAdapter, keeper string, x, y int64) {
	if x < 0 || y < 0 { panic("negative collected fee") }
	tx, ty := proRata(x, 7, 100), proRata(y, 7, 100)
	kx, ky := proRata(x, 3, 100), proRata(y, 3, 100)
	if tx != 0 || ty != 0 { must(d.Pay(v.Config.Treasury, tx, ty)) }
	if kx != 0 || ky != 0 { must(d.Pay(keeper, kx, ky)) }
	// The vault keeps the LP portion and division dust.
}
func (v *VaultState) harvest(d DexAdapter, keeper string) {
	if v.PositionID == 0 || v.Liquidity.IsZero() { return }
	x, y, e := d.CollectFee(v.PositionID)
	must(e)
	v.split(d, keeper, x, y)
}
func (v *VaultState) nav(d DexAdapter, p U256, exclude0, exclude1 int64) U256 {
	x, y := d.Balances()
	if x < exclude0 || y < exclude1 { panic("unfunded deposit") }
	a, b := bounds(v.Lower, v.Upper)
	u, w, e := AmountsForLiquidity(p, a, b, v.Liquidity)
	must(e)
	n, e := ValueInToken0(sum(x-exclude0, u), sum(y-exclude1, w), p)
	must(e)
	return n
}
func (v *VaultState) trade(d DexAdapter, x, y int64, p U256, t, l, h int32) (int64, int64) {
	a, b := bounds(l, h)
	c := v.Config
	dir, n, _, e := OptimalRebalanceSwap(x, y, p, a, b, c.PoolFeePips, c.RouterFeeBps)
	must(e)
	if n == 0 { return x, y }
	min, e := MinSwapOutFromTwap(n, dir, t, c.PoolFeePips, c.RouterFeeBps, c.MaxSlippageBps)
	must(e)
	if min < 1 { min = 1 }
	inUsed, out, e := d.Swap(dir, n, min)
	must(e)
	if inUsed < 0 || inUsed > n || out < min { panic("swap execution out of bounds") }
	if dir { return x-inUsed, sum(y, out) }
	return sum(x, out), y-inUsed
}
func (v *VaultState) invest(d DexAdapter, l, h int32, x, y int64, move bool) {
	var f Fill
	var e error
	if move {
		f, e = d.Reposition(v.PositionID, l, h, x, y)
	} else if v.PositionID == 0 {
		f, e = d.Mint(l, h, x, y)
	} else {
		f, e = d.IncreaseLiquidity(v.PositionID, x, y)
	}
	must(e)
	if f.ID == 0 || (v.PositionID != 0 && f.ID != v.PositionID) || f.Liquidity.IsZero() ||
		f.Used0 < 0 || f.Used1 < 0 || f.Used0 > x || f.Used1 > y || (f.Used0 == 0 && f.Used1 == 0) {
		panic("invalid position fill")
	}
	v.PositionID, v.Lower, v.Upper = f.ID, l, h
	v.Liquidity = v.Liquidity.MustAdd(f.Liquidity)
}

// minShares is the depositor's execution limit. The depositor bears zap fees
// and mint rounding. Existing holders own fees accrued before issuance.
func (v *VaultState) Deposit(d DexAdapter, who string, x, y, minShares int64) (int64, error) {
	if who == "" || x < 0 || y < 0 || (x == 0 && y == 0) || minShares < 0 { return 0, errRange }
	p, _, t, e := v.oracle(d)
	if e != nil { return 0, e }
	must(d.Pull(who, x, y))
	x, y = v.trade(d, x, y, p, t, v.Lower, v.Upper)
	p, _, _, e = v.oracle(d)
	must(e)
	v.harvest(d, who)

	before := v.nav(d, p, x, y)
	v.invest(d, v.Lower, v.Upper, x, y, false)
	after := v.nav(d, p, 0, 0)
	if after.Lte(before) { panic("deposit added no value") }
	n, dead, e := CalcMintShares(after.MustSub(before), before, v.TotalSupply)
	must(e)
	if n < minShares { panic("deposit below minimum shares") }
	v.TotalSupply = sum(v.TotalSupply, sum(n, dead))
	v.balances[who] = sum(v.balances[who], n)
	return n, nil
}

func (v *VaultState) Compound(d DexAdapter, keeper string) error {
	if keeper == "" || v.PositionID == 0 { return errors.New("invalid compound") }
	p, _, t, e := v.oracle(d)
	if e != nil { return e }
	v.harvest(d, keeper)
	x, y := d.Balances()
	if x == 0 && y == 0 { return nil }
	x, y = v.trade(d, x, y, p, t, v.Lower, v.Upper)
	p, _, _, e = v.oracle(d)
	must(e)
	a, b := bounds(v.Lower, v.Upper)
	l, e := LiquidityForAmounts(p, a, b, x, y)
	must(e)
	if !l.IsZero() { v.invest(d, v.Lower, v.Upper, x, y, false) }
	return nil
}

func (v *VaultState) Rebalance(d DexAdapter, keeper string, now int64) error {
	if keeper == "" || v.PositionID == 0 { return errors.New("invalid rebalance") }
	p, s, t, e := v.oracle(d)
	if e != nil { return e }
	e = CheckRebalanceSafety(s, t, v.Config.MaxDeviation, v.LastRebalance, now, v.Config.Cooldown)
	if e != nil { return e }
	// The 5-minute average must call for the move and sit inside the new range, so a brief push of the spot price can't force one.
	if _, _, move := v.Policy.ComputeRange(t, t, v.Config.TickSpacing, v.Lower, v.Upper); !move { return errors.New("policy holds current range") }
	l, h, change := v.Policy.ComputeRange(s, t, v.Config.TickSpacing, v.Lower, v.Upper)
	if !change { return errors.New("policy holds current range") }
	if !validBand(l, h, v.Config.TickSpacing) || t < l || t >= h { return errRange }
	// A range so far off the average that it would trigger again could be moved every cooldown by pushing the price.
	if _, _, again := v.Policy.ComputeRange(t, t, v.Config.TickSpacing, l, h); again { return errors.New("new range is too far from the 5-minute average") }

	if !v.Liquidity.IsZero() {
		r, e := d.DecreaseLiquidity(v.PositionID, v.Liquidity)
		must(e)
		v.Liquidity = U256{}
		v.split(d, keeper, r.Fee0, r.Fee1)
	} else {
		v.harvest(d, keeper)
	}
	x, y := d.Balances()
	if x == 0 && y == 0 { return errors.New("empty vault") }
	x, y = v.trade(d, x, y, p, t, l, h)
	_, _, _, e = v.oracle(d)
	must(e)
	v.invest(d, l, h, x, y, true)
	v.LastRebalance = now
	if len(v.History) == HistoryLimit {
		copy(v.History, v.History[1:])
		v.History = v.History[:HistoryLimit-1]
	}
	v.History = append(v.History, RebalanceRecord{now, v.PositionID, s, t, l, h})
	return nil
}

// The owner receives the actual partial burn plus a floor-rounded fraction
// of idle assets. Withdrawal also works when the oracle is unavailable.
func (v *VaultState) Withdraw(d DexAdapter, who string, n, min0, min1 int64) (int64, int64, error) {
	if who == "" || n <= 0 || n > v.balances[who] || min0 < 0 || min1 < 0 {
		return 0, 0, errShares
	}
	v.harvest(d, who)
	l, e := MulDiv(v.Liquidity, U256FromInt64(n), U256FromInt64(v.TotalSupply))
	must(e)
	var r Removal
	if !l.IsZero() {
		r, e = d.DecreaseLiquidity(v.PositionID, l)
		must(e)
		v.split(d, who, r.Fee0, r.Fee1)
		v.Liquidity = v.Liquidity.MustSub(l)
	}

	x, y := d.Balances()
	if r.Principal0 < 0 || r.Principal1 < 0 || x < r.Principal0 || y < r.Principal1 {
		panic("invalid burn proceeds")
	}
	x, y, e = CalcWithdrawAmounts(n, v.TotalSupply, x-r.Principal0, y-r.Principal1)
	must(e)
	x, y = sum(x, r.Principal0), sum(y, r.Principal1)
	if (x == 0 && y == 0) || x < min0 || y < min1 { panic("withdrawal below minimum") }
	v.TotalSupply -= n
	v.balances[who] -= n
	must(d.Pay(who, x, y))
	return x, y, nil
}
