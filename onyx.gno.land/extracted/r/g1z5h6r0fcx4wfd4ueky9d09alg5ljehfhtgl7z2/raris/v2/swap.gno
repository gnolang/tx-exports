package raris

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/r/gnoswap/common"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/router"
)

const wrappedGNOT = "gno.land/r/gnoland/wugnot.wugnot"

var swapRouter = chain.PackageAddress("gno.land/r/gnoswap/router")

// RegisterSwapStrategy binds an opportunity to an existing single-hop GnoSwap
// pool. The token and fee tier cannot be changed after registration.
func RegisterSwapStrategy(cur realm, id, title string, yieldBPS int64, token string, fee uint32) {
	operator := noCoins(cur)
	if len(token) > 140 || !strings.HasPrefix(token, "gno.land/r/") ||
		strings.ContainsAny(token, ":, \t\r\n") || token == wrappedGNOT || fee == 0 {
		panic("invalid swap token or fee tier")
	}
	token0, token1 := wrappedGNOT, token
	if token0 > token1 {
		token0, token1 = token1, token0
	}
	path := pool.GetPoolPath(token0, token1, fee)
	if !pool.ExistsPoolPath(path) {
		panic("GnoSwap pool does not exist")
	}
	s := registerStrategy(operator, id, title, yieldBPS)
	s.swapToken = token
	s.poolPath = path
	s.poolFee = number(int64(fee))
	chain.Emit("SwapStrategyRegistered", "strategy", id, "operator", string(operator), "pool", path)
}

// DepositWrapped pulls wGNOT using the wallet's allowance to this realm.
func DepositWrapped(cur realm, amount int64) {
	owner := noCoins(cur)
	v := getVault(owner)
	if !validMoney(amount) || amount > moneyMax-v.wrapped {
		panic("invalid wrapped balance deposit")
	}
	before := common.BalanceOf(wrappedGNOT, cur.Address())
	common.SafeGRC20TransferFrom(0, cur, wrappedGNOT, owner, cur.Address(), amount)
	if common.BalanceOf(wrappedGNOT, cur.Address())-before != amount {
		panic("wrapped deposit did not settle")
	}
	v.wrapped += amount
	chain.Emit("WrappedDeposited", "owner", string(owner), "amount", number(amount))
}

func WithdrawWrapped(cur realm, amount int64) {
	owner := noCoins(cur)
	v := getVault(owner)
	if !validMoney(amount) || amount > v.wrapped {
		panic("insufficient wrapped balance")
	}
	v.wrapped -= amount
	common.SafeGRC20Transfer(0, cur, wrappedGNOT, owner, amount)
	chain.Emit("WrappedWithdrawn", "owner", string(owner), "amount", number(amount))
}

func WithdrawSwapAsset(cur realm, id string, units int64) {
	owner := noCoins(cur)
	v := getVault(owner)
	s := getStrategy(id)
	if s.swapToken == "" || !validMoney(units) || units > v.positions[id] {
		panic("insufficient swap position")
	}
	v.positions[id] -= units
	common.SafeGRC20Transfer(0, cur, s.swapToken, owner, units)
	chain.Emit("SwapAssetWithdrawn", "owner", string(owner), "strategy", id, "units", number(units))
}

func poolBalances(s *strategy) (int64, int64) {
	// The pool path is canonical. The wrapped reserve can be on either side.
	a, b, err := pool.GetBalances(s.poolPath)
	if err != nil {
		return 0, 0
	}
	if strings.HasPrefix(s.poolPath, wrappedGNOT+":") {
		return a, b
	}
	return b, a
}

// SwapQuote simulates a full fill without an allowance or any movement of funds.
// Buys request an exact asset amount and sells spend an exact asset amount.
func SwapQuote(id, side string, units int64) (int64, error) {
	s := getStrategy(id)
	if !s.enabled || s.swapToken == "" || !validMoney(units) {
		panic("invalid swap market or amount")
	}
	switch side {
	case "buy":
		in, out, err := router.DrySwapRoute(wrappedGNOT, s.swapToken, number(units), "EXACT_OUT",
			swapRoute(s, wrappedGNOT, s.swapToken), "100", number(moneyMax))
		if err != nil {
			return 0, err
		}
		if swapAmount(out) != units {
			panic("quote would partially fill")
		}
		return swapAmount(in), nil
	case "sell":
		in, out, err := router.DrySwapRoute(s.swapToken, wrappedGNOT, number(units), "EXACT_IN",
			swapRoute(s, s.swapToken, wrappedGNOT), "100", "1")
		if err != nil {
			return 0, err
		}
		if swapAmount(in) != units {
			panic("quote would partially fill")
		}
		return swapAmount(out), nil
	}
	panic("side must be buy or sell")
}

func swapRoute(s *strategy, input, output string) string {
	return input + ":" + output + ":" + s.poolFee
}

func swapAmount(value string) int64 {
	amount, err := strconv.ParseInt(value, 10, 64)
	if err != nil || !validMoney(amount) {
		panic("invalid GnoSwap settlement amount")
	}
	return amount
}

func swapBuyCeiling(v *vault, o *order, at int64) int64 {
	ceiling := minimum(o.limit, v.wrapped, dailyHeadroom(v, at), v.limits.allocation-v.allocated[o.strategy])
	if !o.approved {
		ceiling = minimum(ceiling, v.limits.approval)
	}
	return ceiling
}

func fillSwap(_ int, rlm realm, v *vault, o *order, s *strategy, at int64) {
	if !s.enabled {
		panic("strategy is disabled")
	}
	beforeWrapped := common.BalanceOf(wrappedGNOT, rlm.Address())
	beforeAsset := common.BalanceOf(s.swapToken, rlm.Address())
	if o.side == "buy" {
		confirmBuy(v, o, at)
		if o.units > moneyMax-v.positions[o.strategy] {
			panic("position balance limit")
		}
		maximum := swapBuyCeiling(v, o, at)
		if maximum <= 0 {
			panic("wrapped balance, spending limit, or approval required")
		}
		common.SafeGRC20Approve(0, rlm, wrappedGNOT, swapRouter, maximum)
		input, output := router.ExactOutSwapRoute(cross(rlm), wrappedGNOT, s.swapToken, number(o.units),
			swapRoute(s, wrappedGNOT, s.swapToken), "100", number(maximum), o.expires, "")
		common.SafeGRC20Approve(0, rlm, wrappedGNOT, swapRouter, 0)
		cost := swapAmount(input)
		if cost > maximum || swapAmount(output) != o.units ||
			beforeWrapped-common.BalanceOf(wrappedGNOT, rlm.Address()) != cost ||
			common.BalanceOf(s.swapToken, rlm.Address())-beforeAsset != o.units {
			panic("GnoSwap buy did not reconcile")
		}
		chargeDay(v, cost, at)
		v.wrapped -= cost
		v.allocated[o.strategy] += cost
		v.positions[o.strategy] += o.units
		o.settled = cost
		return
	}
	if o.units > v.positions[o.strategy] {
		panic("insufficient swap position")
	}
	common.SafeGRC20Approve(0, rlm, s.swapToken, swapRouter, o.units)
	input, output := router.ExactInSwapRoute(cross(rlm), s.swapToken, wrappedGNOT, number(o.units),
		swapRoute(s, s.swapToken, wrappedGNOT), "100", number(o.limit), o.expires, "")
	common.SafeGRC20Approve(0, rlm, s.swapToken, swapRouter, 0)
	proceeds := swapAmount(output)
	if swapAmount(input) != o.units || proceeds < o.limit || proceeds > moneyMax-v.wrapped ||
		beforeAsset-common.BalanceOf(s.swapToken, rlm.Address()) != o.units ||
		common.BalanceOf(wrappedGNOT, rlm.Address())-beforeWrapped != proceeds {
		panic("GnoSwap sell did not reconcile")
	}
	v.positions[o.strategy] -= o.units
	v.wrapped += proceeds
	o.settled = proceeds
}
