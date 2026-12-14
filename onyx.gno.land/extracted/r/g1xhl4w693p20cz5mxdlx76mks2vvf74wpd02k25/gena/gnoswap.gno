package gena

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"

	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"
)

// Calls into GnoSwap and the token registry. GnoSwap sees this realm as the
// owner of every deposited position.
//
// This realm also holds bonds, often in the same tokens. So amounts always come
// from what a call returned or from a balance difference, never from the whole
// balance, and allowances are exact and cleared after use.

const noDeadline int64 = 1 << 40 // everything happens in one transaction

var (
	poolAddr   = chain.PackageAddress("gno.land/r/gnoswap/pool")
	routerAddr = chain.PackageAddress("gno.land/r/gnoswap/router")
)

func tokenID(id uint64) grc721.TokenID { return grc721.TokenID(key(id)) }

func ownerOf(id uint64) address {
	a, err := gnft.OwnerOf(tokenID(id))
	check(err)
	return a
}

func poolKeyOf(id uint64) string {
	k, err := position.GetPositionPoolKey(id)
	check(err)
	return k
}

func ticksOf(id uint64) (int32, int32) {
	lower, upper, err := position.GetPositionTicks(id)
	check(err)
	return lower, upper
}

func liquidityOf(id uint64) string {
	l, err := position.GetPositionLiquidity(id)
	check(err)
	return l
}

func splitPoolKey(k string) (string, string, uint32) {
	p := strings.Split(k, ":")
	if len(p) != 3 {
		panic("bad pool key")
	}
	fee, err := strconv.ParseUint(p[2], 10, 32)
	check(err)
	return p[0], p[1], uint32(fee)
}

func takeNFT(cur realm, from address, id uint64) {
	check(gnft.TransferFrom(cross(cur), from, cur.Address(), tokenID(id)))
}

func giveNFT(cur realm, to address, id uint64) {
	check(gnft.TransferFrom(cross(cur), cur.Address(), to, tokenID(id)))
}

func takeOut(cur realm, id uint64, liq string) (int64, int64, int64, int64) {
	if liq == "0" {
		return 0, 0, 0, 0
	}
	_, _, f0, f1, a0, a1, _ := position.DecreaseLiquidity(cross(cur), id, liq, "0", "0", noDeadline)
	return atoi(f0), atoi(f1), atoi(a0), atoi(a1)
}

// placeShadow puts a sliver of the tokens back in the vault's current range,
// reusing the vault's shadow position if it has one.
func placeShadow(cur realm, v *Vault, have0, have1 int64) (string, int64, int64) {
	x0, x1 := sliver(have0), sliver(have1)
	if v.shadowID != 0 {
		return reposition(cur, v, v.shadowID, v.Lower, v.Upper, x0, x1)
	}
	allow(cur, v, x0, x1)
	id, liq, u0, u1 := position.Mint(cross(cur), v.Token0, v.Token1, v.Fee, v.Lower, v.Upper,
		i64(x0), i64(x1), "0", "0", noDeadline, cur.Address(), "")
	allow(cur, v, 0, 0)
	v.shadowID = id
	return liq, atoi(u0), atoi(u1)
}

func sliver(have int64) int64 {
	if n := have / shadowDivide; n >= shadowMin {
		return n
	}
	return min64(shadowMin, have)
}

func reposition(cur realm, v *Vault, id uint64, lower, upper int32, x0, x1 int64) (string, int64, int64) {
	allow(cur, v, x0, x1)
	_, liq, _, _, u0, u1 := position.Reposition(cross(cur), id, lower, upper,
		i64(x0), i64(x1), "0", "0", noDeadline)
	allow(cur, v, 0, 0)
	return liq, atoi(u0), atoi(u1)
}

// allow sets exactly what the pool may take when liquidity is added.
func allow(cur realm, v *Vault, x0, x1 int64) {
	grc20reg.Approve(0, cur, v.Token0, poolAddr, x0)
	grc20reg.Approve(0, cur, v.Token1, poolAddr, x1)
}

func swap(cur realm, v *Vault, sell0 bool, amountIn, minOut int64) int64 {
	in, out := v.Token0, v.Token1
	if !sell0 {
		in, out = out, in
	}
	in0, out0 := balance(in), balance(out)
	grc20reg.Approve(0, cur, in, routerAddr, amountIn)
	router.ExactInSingleSwapRoute(cross(cur), in, out, i64(amountIn),
		in+":"+out+":"+strconv.FormatUint(uint64(v.Fee), 10), i64(minOut), "0", noDeadline, "")
	grc20reg.Approve(0, cur, in, routerAddr, 0)
	if in0-balance(in) != amountIn {
		panic("refused: swap was not filled in full")
	}
	return balance(out) - out0
}

func balance(token string) int64 { return grc20reg.MustGet(token).BalanceOf(selfAddr) }

func pull(cur realm, token string, from address, amount int64) {
	grc20reg.TransferFrom(0, cur, token, from, cur.Address(), amount)
}

func send(cur realm, token string, to address, amount int64) {
	if amount > 0 {
		grc20reg.Transfer(0, cur, token, to, amount)
	}
}

func atoi(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	check(err)
	return abs64(n)
}
