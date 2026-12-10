// Package sandbox lets anyone try Range Keeper on the Onyx testnet in a few
// minutes, without owning a GnoSwap position or waiting for the market.
//
// It gives out small demo positions in a demo GnoSwap pool, paid for with
// testnet tokens it holds, and it can push that pool's price outside the
// range of a position Range Keeper looks after. Range Keeper never calls or
// trusts this realm: a move after a push passes the same oracle checks as any
// other, including the wait its owner chose.
package sandbox

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangemath"
	"gno.land/p/gnoswap/gnsmath/v1"

	"gno.land/r/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangekeeper/v4"
	"gno.land/r/gnoswap/gnft"
	"gno.land/r/gnoswap/pool"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"
)

// The demo pool trades wrapped GNOT against GNS at the 1% fee tier. We opened
// it on GnoSwap's Onyx contracts for this sandbox and added its liquidity;
// anyone can trade in it or add to it. Its deep liquidity sits between ticks
// 13000 and 15000 (about 3.7 to 4.5 GNS per GNOT).
const (
	token0  = "gno.land/r/gnoland/wugnot.wugnot"
	token1  = "gno.land/r/gnoswap/gns.GNS"
	fee     = uint32(10000)
	poolKey = token0 + ":" + token1 + ":10000"

	// A push never aims outside the demo pool's deep liquidity, so the price
	// stays where a small swap moves it a little.
	deepLow  int32 = 13000
	deepHigh int32 = 15000

	giftWidth   int32 = 400        // ticks: two tick spacings, a range about 4% wide
	giftAmount0 int64 = 1_000_000  // 1 GNOT of wrapped GNOT, in ugnot
	giftAmount1 int64 = 10_000_000 // up to 10 GNS; only what the range needs is used
	giftEvery   int64 = 24 * 60 * 60

	pushMargin int32 = 20          // ticks past the range edge a push aims for
	pushMax0   int64 = 30_000_000  // the most one push may sell: 30 GNOT
	pushMax1   int64 = 120_000_000 // or 120 GNS
	pushLow0   int64 = 3_000_000   // with less than 3 GNOT, push the other way if possible
	pushLow1   int64 = 12_000_000  // with less than 12 GNS, likewise

	listKept = 12
)

type gift struct {
	ID    uint64
	Owner address
	Time  int64
}

type push struct {
	ID     uint64
	By     address
	From   int32 // pool tick before the push
	To     int32 // and after
	Sold   int64
	Sell0  bool
	Time   int64
	Height int64
}

var (
	lastGift = avl.NewTree() // address -> unix time of its last demo position
	gifts    []gift          // newest last
	pushes   []push          // newest last
	retired  bool            // set by Retire: no more gifts or pushes

	poolAddr   = chain.PackageAddress("gno.land/r/gnoswap/pool")   // pulls tokens when liquidity is added
	routerAddr = chain.PackageAddress("gno.land/r/gnoswap/router") // pulls tokens when swapping
)

// GetPosition gives you a small demo position in the demo pool (GNOT/GNS 1%),
// on a range about 4% wide around the current price, paid for with the
// sandbox's testnet tokens. One per address per day. It returns the new
// position's ID.
func GetPosition(cur realm) uint64 {
	assertOpen()
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if v := lastGift.Get(caller.String()); v != nil {
		if wait := v.(int64) + giftEvery - now; wait > 0 {
			panic(ufmt.Sprintf("one demo position per address per day: try again in %s", inWords(wait)))
		}
	}
	if balanceOf(token0, cur.Address()) < giftAmount0 || balanceOf(token1, cur.Address()) < giftAmount1 {
		panic("the sandbox has run out of demo tokens; please try again later")
	}

	spacing, err := pool.GetTickSpacing(poolKey)
	if err != nil {
		panic(err)
	}
	lower, upper, err := rm.Centered(spotTick(), giftWidth, spacing)
	if err != nil {
		panic(err)
	}

	approve(cur, token0, poolAddr, giftAmount0)
	approve(cur, token1, poolAddr, giftAmount1)
	id, _, _, _ := position.Mint(cross(cur), token0, token1, fee, lower, upper,
		strconv.FormatInt(giftAmount0, 10), strconv.FormatInt(giftAmount1, 10),
		"0", "0", now+600, caller, "")
	approve(cur, token0, poolAddr, 0)
	approve(cur, token1, poolAddr, 0)

	lastGift.Set(caller.String(), now)
	gifts = append(gifts, gift{ID: id, Owner: caller, Time: now})
	if len(gifts) > listKept {
		gifts = gifts[len(gifts)-listKept:]
	}
	chain.Emit("DemoPosition", "positionId", strconv.FormatUint(id, 10), "owner", caller.String())
	return id
}

// PushPrice moves the demo pool's price just outside the range of a position
// Range Keeper holds, by swapping the sandbox's own tokens. It pushes past
// the nearer edge (see pushDirection), and if the sandbox runs short before
// the price leaves the range, the whole push is undone. Range Keeper then
// sees the price outside the range, and once it has stayed out for the
// owner's wait, a keeper can move the position.
func PushPrice(cur realm, positionId uint64) string {
	assertOpen()
	owner, err := gnft.OwnerOf(grc721.TokenID(strconv.FormatUint(positionId, 10)))
	if err != nil {
		panic(ufmt.Sprintf("position %d: %s", positionId, err.Error()))
	}
	if owner != rangekeeper.Address() {
		panic("Range Keeper does not hold this position: deposit it first")
	}
	key, err := position.GetPositionPoolKey(positionId)
	if err != nil {
		panic(err)
	}
	if key != poolKey {
		panic("the sandbox only moves the demo pool's price (GNOT/GNS 1%)")
	}
	lower, upper, err := position.GetPositionTicks(positionId)
	if err != nil {
		panic(err)
	}
	from := spotTick()
	if rm.SideOf(from, lower, upper) != rm.Inside {
		panic("the price is already outside this position's range")
	}

	sell0 := pushDirection(from, lower, upper,
		balanceOf(token0, cur.Address()), balanceOf(token1, cur.Address()))
	in, out, most, target := token0, token1, pushMax0, lower-pushMargin
	if !sell0 {
		in, out, most, target = token1, token0, pushMax1, upper+pushMargin
	}
	amount := balanceOf(in, cur.Address())
	if amount > most {
		amount = most
	}
	if amount <= 0 {
		panic("the sandbox has run out of " + symbolOf(in) + "; please try again later")
	}

	// The swap stops at the target price, so only what that takes is sold.
	approve(cur, in, routerAddr, amount)
	soldStr, _ := router.ExactInSingleSwapRoute(cross(cur), in, out,
		strconv.FormatInt(amount, 10),
		in+":"+out+":"+strconv.FormatUint(uint64(fee), 10),
		"1",
		gnsmath.TickMathGetSqrtRatioAtTick(target).ToString(),
		time.Now().Unix()+600,
		"",
	)
	approve(cur, in, routerAddr, 0)

	to := spotTick()
	if rm.SideOf(to, lower, upper) == rm.Inside {
		// Undo the swap rather than spend the tokens on a push that missed.
		panic("the sandbox ran short of " + symbolOf(in) + " to push the price out of this range; please try again later")
	}
	sold, _ := strconv.ParseInt(soldStr, 10, 64)
	if sold < 0 {
		sold = -sold
	}
	pushes = append(pushes, push{
		ID: positionId, By: cur.Previous().Address(), From: from, To: to,
		Sold: sold, Sell0: sell0, Time: time.Now().Unix(), Height: chainHeight(),
	})
	if len(pushes) > listKept {
		pushes = pushes[len(pushes)-listKept:]
	}
	chain.Emit("PushPrice",
		"positionId", strconv.FormatUint(positionId, 10),
		"fromTick", strconv.Itoa(int(from)),
		"toTick", strconv.Itoa(int(to)),
	)
	return ufmt.Sprintf("moved the price from tick %d to %d, %s the range", from, to, sideWords(rm.SideOf(to, lower, upper)))
}

// Address is the sandbox's address, which holds its demo tokens. Anyone can
// top it up by sending it wrapped GNOT or GNS.
func Address() address {
	return selfAddr
}

// Retire hands the sandbox's demo tokens back to the address that published
// it (the namespace in its package path), so a newer sandbox can reuse them,
// and stops it giving out positions or pushing prices. This switch belongs to
// the test tool only: Range Keeper itself has no owner or admin of any kind.
func Retire(cur realm) {
	if cur.Previous().Address() != publisher {
		panic("only " + publisher.String() + ", who published the sandbox, can retire it")
	}
	retired = true
	for _, t := range []string{token0, token1} {
		if amount := balanceOf(t, cur.Address()); amount > 0 {
			grc20reg.Transfer(0, cur, t, publisher, amount)
		}
	}
	chain.Emit("Retired")
}

func assertOpen() {
	if retired {
		panic("this sandbox is retired; Range Keeper's home page links the current one")
	}
}

// pushDirection says which way a push goes: true to sell GNOT and lower the
// price below the range, false to sell GNS and raise it above. It aims for
// the nearer edge, which costs the least, unless that target is outside the
// pool's deep liquidity or the sandbox is short of the token it would sell
// while the other way has neither problem.
func pushDirection(from, lower, upper int32, have0, have1 int64) bool {
	down, up := lower-pushMargin, upper+pushMargin
	sell0 := from-down <= up-from
	ok := func(sell0 bool) bool {
		if sell0 {
			return down >= deepLow && have0 >= pushLow0
		}
		return up <= deepHigh && have1 >= pushLow1
	}
	if !ok(sell0) && ok(!sell0) {
		return !sell0
	}
	return sell0
}

func spotTick() int32 {
	t, err := pool.GetSlot0Tick(poolKey)
	if err != nil {
		panic(err)
	}
	return t
}

func balanceOf(tokenKey string, addr address) int64 {
	return grc20reg.MustGet(tokenKey).BalanceOf(addr)
}

func approve(cur realm, tokenKey string, spender address, amount int64) {
	grc20reg.Approve(0, cur, tokenKey, spender, amount)
}
