package rangekeeper

// Thin wrappers over the GnoSwap calls Range Keeper makes. Every call that
// moves tokens or NFTs acts as this realm: GnoSwap sees this realm as the
// position's owner while it is deposited.

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"

	u256 "gno.land/p/gnoswap/uint256/v1"

	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/gnoswap/staker"
	"gno.land/r/nt/grc20reg/v0"
)

const gnsKey = "gno.land/r/gnoswap/gns.GNS"

var (
	poolAddr   = chain.PackageAddress("gno.land/r/gnoswap/pool")   // pulls tokens when liquidity is added
	routerAddr = chain.PackageAddress("gno.land/r/gnoswap/router") // pulls tokens when swapping
	stakerAddr = chain.PackageAddress("gno.land/r/gnoswap/staker") // holds staked position NFTs
)

func tokenID(id uint64) grc721.TokenID {
	return grc721.TokenID(strconv.FormatUint(id, 10))
}

func ownerOf(id uint64) address {
	owner, err := gnft.OwnerOf(tokenID(id))
	if err != nil {
		panic(ufmt.Sprintf("position %d: %s", id, err.Error()))
	}
	return owner
}

func poolKeyOf(id uint64) string {
	k, err := position.GetPositionPoolKey(id)
	if err != nil {
		panic(err)
	}
	return k
}

func ticksOf(id uint64) (int32, int32) {
	lower, upper, err := position.GetPositionTicks(id)
	if err != nil {
		panic(err)
	}
	return lower, upper
}

func liquidityOf(id uint64) string {
	liq, err := position.GetPositionLiquidity(id)
	if err != nil {
		panic(err)
	}
	return liq
}

// poolLiquidity is the liquidity active at the pool's current price, or nil
// if it cannot be read (the swap plan then ignores price impact).
func poolLiquidity(poolKey string) *u256.Uint {
	liq, err := pool.GetLiquidity(poolKey)
	if err != nil {
		return nil
	}
	v, err := u256.FromDecimal(liq)
	if err != nil {
		return nil
	}
	return v
}

func spacingOf(poolKey string) int32 {
	s, err := pool.GetTickSpacing(poolKey)
	if err != nil {
		panic(err)
	}
	return s
}

// splitPoolKey reads "token0:token1:fee".
func splitPoolKey(poolKey string) (string, string, uint32) {
	parts := strings.Split(poolKey, ":")
	if len(parts) != 3 {
		panic("bad pool key: " + poolKey)
	}
	fee, err := strconv.ParseUint(parts[2], 10, 32)
	if err != nil {
		panic("bad pool fee: " + poolKey)
	}
	return parts[0], parts[1], uint32(fee)
}

// takeNFT moves a position NFT from its owner to this realm. The owner must
// have approved this realm in gnft for this position.
func takeNFT(cur realm, from address, id uint64) {
	if err := gnft.TransferFrom(cross(cur), from, cur.Address(), tokenID(id)); err != nil {
		panic(err)
	}
}

// giveNFT sends a position NFT this realm holds to its owner.
func giveNFT(cur realm, to address, id uint64) {
	if err := gnft.TransferFrom(cross(cur), cur.Address(), to, tokenID(id)); err != nil {
		panic(err)
	}
}

// stake puts a position this realm holds into GnoSwap's staker.
func stake(cur realm, id uint64) {
	// A position left with an exit checkpoint must settle it before it can
	// be staked again. Settling is open to anyone and pays its recorded owner.
	if staker.HasUnstakedPosition(id) {
		staker.CollectReward(cross(cur), id)
	}
	if err := gnft.Approve(cross(cur), stakerAddr, tokenID(id)); err != nil {
		panic(err)
	}
	staker.StakeToken(cross(cur), id, "")
}

// unstake takes a position out of GnoSwap's staker and sends the rewards it
// earned to the owner. It returns them as text, for the history.
func unstake(cur realm, g *Guard) string {
	staker.UnStakeToken(cross(cur), g.ID)
	_, _, external, _ := staker.CollectReward(cross(cur), g.ID)

	// The realm holds no tokens between transactions, so whatever it holds of
	// a reward token now is the reward.
	paid := ""
	keys := []string{gnsKey}
	for k := range external {
		if k != gnsKey {
			keys = append(keys, k)
		}
	}
	for _, k := range keys {
		amount := balanceOf(k, cur.Address())
		if amount <= 0 {
			continue
		}
		send(cur, k, g.Owner, amount)
		if paid != "" {
			paid += ", "
		}
		paid += fmtAmount(k, amount)
	}
	return paid
}

// takeOut removes all of a position's liquidity. GnoSwap collects its fees
// first; both land in this realm.
func takeOut(cur realm, id uint64, liquidity string, deadline int64) (fee0, fee1, out0, out1 int64) {
	if liquidity == "0" {
		return 0, 0, 0, 0
	}
	_, _, f0, f1, a0, a1, _ := position.DecreaseLiquidity(cross(cur), id, liquidity, "0", "0", deadline)
	return atoi(f0), atoi(f1), atoi(a0), atoi(a1)
}

// swap sells amountIn of one pool token for the other through GnoSwap's
// router, in the position's own pool, refusing less than floor.
func swap(cur realm, g *Guard, sell0 bool, amountIn, floor int64, deadline int64) (int64, int64) {
	in, out := g.Token0, g.Token1
	if !sell0 {
		in, out = g.Token1, g.Token0
	}
	route := in + ":" + out + ":" + strconv.FormatUint(uint64(g.Fee), 10)
	approve(cur, in, routerAddr, amountIn)
	soldStr, boughtStr := router.ExactInSingleSwapRoute(cross(cur),
		in, out,
		strconv.FormatInt(amountIn, 10),
		route,
		strconv.FormatInt(floor, 10),
		"0", // no price limit: the floor already bounds the result
		deadline,
		"",
	)
	approve(cur, in, routerAddr, 0)
	return absInt(atoi(soldStr)), absInt(atoi(boughtStr))
}

// putBack adds the tokens to the position again on its new range.
func putBack(cur realm, g *Guard, lower, upper int32, amount0, amount1 int64, deadline int64) (int64, int64) {
	approve(cur, g.Token0, poolAddr, amount0)
	approve(cur, g.Token1, poolAddr, amount1)
	_, _, _, _, used0, used1 := position.Reposition(cross(cur), g.ID,
		lower, upper,
		strconv.FormatInt(amount0, 10),
		strconv.FormatInt(amount1, 10),
		"0", "0", // same transaction as the checks: the price cannot move in between
		deadline,
	)
	approve(cur, g.Token0, poolAddr, 0)
	approve(cur, g.Token1, poolAddr, 0)
	return atoi(used0), atoi(used1)
}

func balanceOf(tokenKey string, addr address) int64 {
	return grc20reg.MustGet(tokenKey).BalanceOf(addr)
}

func approve(cur realm, tokenKey string, spender address, amount int64) {
	grc20reg.Approve(0, cur, tokenKey, spender, amount)
}

func send(cur realm, tokenKey string, to address, amount int64) {
	if amount <= 0 {
		return
	}
	grc20reg.Transfer(0, cur, tokenKey, to, amount)
}

func atoi(s string) int64 {
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic("bad amount from GnoSwap: " + s)
	}
	return v
}

func absInt(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}
