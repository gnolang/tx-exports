package gimbal

import (
	"chain"
	"strconv"

	"gno.land/p/g10u9tx2dlqmyct604nej6t36z6ncuwhp4hhe3ct/gimbal"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	pl "gno.land/r/gnoswap/pool"
	pos "gno.land/r/gnoswap/position"
	rt "gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"
)

const maxAllowance int64 = 1<<62 - 1

type gnoSwapAdapter struct {
	rlm      realm
	entry    *VaultEntry
	deadline int64
}

func newGnoSwapAdapter(entry *VaultEntry, deadline int64, rlm realm) *gnoSwapAdapter {
	return &gnoSwapAdapter{rlm: rlm, entry: entry, deadline: deadline}
}

func tokenTeller(tokenKey string, rlm realm) grc20.Teller {
	tok := grc20reg.Get(tokenKey)
	if tok == nil {
		panic("gimbal: token not registered in grc20reg: " + tokenKey)
	}
	return tok.RealmTeller(0, rlm)
}

func tokenOf(tokenKey string) *grc20.Token {
	tok := grc20reg.Get(tokenKey)
	if tok == nil {
		panic("gimbal: token not registered in grc20reg: " + tokenKey)
	}
	return tok
}

func ensureAllowance(tokenKey string, owner, spender address, needed int64, rlm realm) {
	if needed <= 0 {
		return
	}
	tok := tokenOf(tokenKey)
	if tok.Allowance(owner, spender) >= needed {
		return
	}
	if err := tok.RealmTeller(0, rlm).Approve(0, rlm, spender, maxAllowance); err != nil {
		panic("gimbal: approve failed: " + err.Error())
	}
}

func (a *gnoSwapAdapter) GetSlot0() (gimbal.U256, int32, error) {
	sqrtStr, err := pl.GetSlot0SqrtPriceX96(a.entry.poolKey)
	if err != nil {
		return gimbal.U256{}, 0, err
	}
	tick, err := pl.GetSlot0Tick(a.entry.poolKey)
	if err != nil {
		return gimbal.U256{}, 0, err
	}
	p, err := gimbal.ParseU256(sqrtStr)
	if err != nil {
		return gimbal.U256{}, 0, err
	}
	return p, tick, nil
}

func (a *gnoSwapAdapter) Observe(window uint32) ([]int64, error) {
	cums, _, err := pl.Observe(a.entry.poolKey, []uint32{window, 0})
	if err != nil {
		return nil, err
	}
	return cums, nil
}

func (a *gnoSwapAdapter) Balances() (int64, int64) {
	return a.entry.idle0, a.entry.idle1
}

func (a *gnoSwapAdapter) Pull(from string, x, y int64) error {
	rlm := a.rlm
	realmAddr := rlm.Address()
	sender := address(from)
	if x > 0 {
		if err := tokenTeller(a.entry.token0, rlm).TransferFrom(0, rlm, sender, realmAddr, x); err != nil {
			return err
		}
		a.entry.idle0 += x
	}
	if y > 0 {
		if err := tokenTeller(a.entry.token1, rlm).TransferFrom(0, rlm, sender, realmAddr, y); err != nil {
			return err
		}
		a.entry.idle1 += y
	}
	return nil
}

func (a *gnoSwapAdapter) Pay(to string, x, y int64) error {
	rlm := a.rlm
	recipient := address(to)
	if x > 0 {
		if a.entry.idle0 < x {
			panic("gimbal: insufficient vault idle0 for payout")
		}
		a.entry.idle0 -= x
		if err := tokenTeller(a.entry.token0, rlm).Transfer(0, rlm, recipient, x); err != nil {
			return err
		}
	}
	if y > 0 {
		if a.entry.idle1 < y {
			panic("gimbal: insufficient vault idle1 for payout")
		}
		a.entry.idle1 -= y
		if err := tokenTeller(a.entry.token1, rlm).Transfer(0, rlm, recipient, y); err != nil {
			return err
		}
	}
	return nil
}

// GnoSwap can change its router fee, so it is read at each call that may swap.
func routerFee() uint32 { return uint32(rt.GetSwapFee()) }

func (a *gnoSwapAdapter) Swap(zeroForOne bool, input, minOut int64) (int64, int64, error) {
	rlm := a.rlm
	realmAddr := rlm.Address()
	routerAddr := chain.PackageAddress("gno.land/r/gnoswap/router")

	tokenIn, tokenOut := a.entry.token0, a.entry.token1
	if !zeroForOne {
		tokenIn, tokenOut = a.entry.token1, a.entry.token0
	}
	ensureAllowance(tokenIn, realmAddr, routerAddr, input, rlm)
	routeArr := ufmt.Sprintf("%s:%s:%d", tokenIn, tokenOut, a.entry.fee)

	inUsedStr, outStr := rt.ExactInSingleSwapRoute(
		cross(rlm),
		tokenIn,
		tokenOut,
		strconv.FormatInt(input, 10),
		routeArr,
		strconv.FormatInt(minOut, 10),
		"0",
		a.deadline,
		"",
	)
	inUsed, err := strconv.ParseInt(inUsedStr, 10, 64)
	if err != nil {
		return 0, 0, err
	}
	outAmt, err := strconv.ParseInt(outStr, 10, 64)
	if err != nil {
		return 0, 0, err
	}
	if inUsed < 0 || inUsed > input {
		panic("gimbal: swap used out of bounds")
	}
	if zeroForOne {
		if a.entry.idle0 < inUsed {
			panic("gimbal: insufficient idle0 for swap")
		}
		a.entry.idle0 -= inUsed
		a.entry.idle1 += outAmt
	} else {
		if a.entry.idle1 < inUsed {
			panic("gimbal: insufficient idle1 for swap")
		}
		a.entry.idle1 -= inUsed
		a.entry.idle0 += outAmt
	}
	return inUsed, outAmt, nil
}

func (a *gnoSwapAdapter) Mint(lower, upper int32, x, y int64) (gimbal.Fill, error) {
	rlm := a.rlm
	realmAddr := rlm.Address()
	poolAddr := chain.PackageAddress("gno.land/r/gnoswap/pool")
	ensureAllowance(a.entry.token0, realmAddr, poolAddr, x, rlm)
	ensureAllowance(a.entry.token1, realmAddr, poolAddr, y, rlm)

	posID, liqStr, used0Str, used1Str := pos.Mint(
		cross(rlm),
		a.entry.token0,
		a.entry.token1,
		a.entry.fee,
		lower,
		upper,
		strconv.FormatInt(x, 10),
		strconv.FormatInt(y, 10),
		"0",
		"0",
		a.deadline,
		realmAddr,
		"",
	)
	return a.recordFill(posID, liqStr, used0Str, used1Str)
}

func (a *gnoSwapAdapter) IncreaseLiquidity(id uint64, x, y int64) (gimbal.Fill, error) {
	rlm := a.rlm
	realmAddr := rlm.Address()
	poolAddr := chain.PackageAddress("gno.land/r/gnoswap/pool")
	ensureAllowance(a.entry.token0, realmAddr, poolAddr, x, rlm)
	ensureAllowance(a.entry.token1, realmAddr, poolAddr, y, rlm)

	posID, liqStr, used0Str, used1Str, _ := pos.IncreaseLiquidity(
		cross(rlm),
		id,
		strconv.FormatInt(x, 10),
		strconv.FormatInt(y, 10),
		"0",
		"0",
		a.deadline,
	)
	return a.recordFill(posID, liqStr, used0Str, used1Str)
}

func (a *gnoSwapAdapter) DecreaseLiquidity(id uint64, liq gimbal.U256) (gimbal.Removal, error) {
	rlm := a.rlm
	_, _, fee0Str, fee1Str, amt0Str, amt1Str, _ := pos.DecreaseLiquidity(
		cross(rlm),
		id,
		liq.String(),
		"0",
		"0",
		a.deadline,
	)
	fee0, err := strconv.ParseInt(fee0Str, 10, 64)
	if err != nil {
		return gimbal.Removal{}, err
	}
	fee1, err := strconv.ParseInt(fee1Str, 10, 64)
	if err != nil {
		return gimbal.Removal{}, err
	}
	amt0, err := strconv.ParseInt(amt0Str, 10, 64)
	if err != nil {
		return gimbal.Removal{}, err
	}
	amt1, err := strconv.ParseInt(amt1Str, 10, 64)
	if err != nil {
		return gimbal.Removal{}, err
	}
	a.entry.idle0 += amt0 + fee0
	a.entry.idle1 += amt1 + fee1
	a.entry.totalFees0 += fee0
	a.entry.totalFees1 += fee1
	return gimbal.Removal{
		Principal0: amt0,
		Principal1: amt1,
		Fee0:       fee0,
		Fee1:       fee1,
	}, nil
}

func (a *gnoSwapAdapter) CollectFee(id uint64) (int64, int64, error) {
	rlm := a.rlm
	_, net0Str, net1Str, _, _, _ := pos.CollectFee(cross(rlm), id)
	net0, err := strconv.ParseInt(net0Str, 10, 64)
	if err != nil {
		return 0, 0, err
	}
	net1, err := strconv.ParseInt(net1Str, 10, 64)
	if err != nil {
		return 0, 0, err
	}
	a.entry.idle0 += net0
	a.entry.idle1 += net1
	a.entry.totalFees0 += net0
	a.entry.totalFees1 += net1
	return net0, net1, nil
}

func (a *gnoSwapAdapter) Reposition(id uint64, lower, upper int32, x, y int64) (gimbal.Fill, error) {
	rlm := a.rlm
	realmAddr := rlm.Address()
	poolAddr := chain.PackageAddress("gno.land/r/gnoswap/pool")
	ensureAllowance(a.entry.token0, realmAddr, poolAddr, x, rlm)
	ensureAllowance(a.entry.token1, realmAddr, poolAddr, y, rlm)

	posID, liqStr, _, _, used0Str, used1Str := pos.Reposition(
		cross(rlm),
		id,
		lower,
		upper,
		strconv.FormatInt(x, 10),
		strconv.FormatInt(y, 10),
		"0",
		"0",
		a.deadline,
	)
	return a.recordFill(posID, liqStr, used0Str, used1Str)
}

func (a *gnoSwapAdapter) recordFill(posID uint64, liqStr, used0Str, used1Str string) (gimbal.Fill, error) {
	liq, err := gimbal.ParseU256(liqStr)
	if err != nil {
		return gimbal.Fill{}, err
	}
	used0, err := strconv.ParseInt(used0Str, 10, 64)
	if err != nil {
		return gimbal.Fill{}, err
	}
	used1, err := strconv.ParseInt(used1Str, 10, 64)
	if err != nil {
		return gimbal.Fill{}, err
	}
	a.entry.idle0 -= used0
	a.entry.idle1 -= used1
	return gimbal.Fill{
		ID:        posID,
		Liquidity: liq,
		Used0:     used0,
		Used1:     used1,
	}, nil
}
