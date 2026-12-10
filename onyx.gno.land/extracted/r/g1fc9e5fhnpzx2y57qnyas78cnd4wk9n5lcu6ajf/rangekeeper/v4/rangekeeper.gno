// Package rangekeeper keeps GnoSwap liquidity positions earning.
//
// A concentrated-liquidity position only earns swap fees (and GNS staking
// rewards) while the price is inside its range. When the price leaves, the
// position sits idle until its owner notices and moves it by hand.
//
// An LP deposits a GnoSwap position NFT here and sets a few rules. When the
// price has stayed outside the range for as long as the owner said, anyone (a
// "keeper") may call Rebalance. The realm takes the liquidity out, swaps just
// enough to fit a new range centred on the price, puts it back, and pays the
// keeper the tip the owner chose. The price checks use GnoSwap's own oracle,
// so a keeper cannot fake a move by pushing the price within a transaction.
//
// Keepers can only move a range. Only the owner can change the rules or
// withdraw, and the realm holds nothing but position NFTs between
// transactions: fees, rewards and leftovers go straight to the owner.
package rangekeeper

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	rm "gno.land/p/g1fc9e5fhnpzx2y57qnyas78cnd4wk9n5lcu6ajf/rangemath"
	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/r/gnoswap/router"
)

// Limits on the rules an owner can set.
const (
	MinSpreadBps   uint64 = 10    // ±0.1%
	MaxSpreadBps   uint64 = 20000 // about -86% to +639%
	MinWaitMinutes uint64 = 1
	MaxWaitMinutes uint64 = 1440 // one day
	MinSlippageBps uint64 = 5
	MaxSlippageBps uint64 = 500 // 5%
	MaxTipBps      uint64 = 50  // 0.5% of the position per move

	// recentWindow is how far back, in seconds, the "is the price calm"
	// check looks: the spot price must sit close to its one-minute average.
	recentWindow uint32 = 60

	// dust is the smallest swap worth making, in token base units.
	dust int64 = 1000

	movesKept = 20 // moves kept per position
	feedKept  = 12 // moves kept for the home page
)

// Rules are what an owner decides for one position.
type Rules struct {
	SpreadBps   uint64 // how far a new range reaches each side of the price (500 = about ±5%)
	WaitMinutes uint64 // how long the price must stay outside before a keeper may move it
	SlippageBps uint64 // the most a move's swap may lose against GnoSwap's oracle price
	TipBps      uint64 // what a keeper earns per move, as a share of the position
	Restake     bool   // keep the position staked in GnoSwap's staker
	Paused      bool   // the owner switched moves off
}

// Guard is one deposited position.
type Guard struct {
	ID       uint64
	Owner    address
	PoolKey  string
	Token0   string
	Token1   string
	Fee      uint32
	Spacing  int32
	Lower    int32
	Upper    int32
	Rules    Rules
	Staked   bool
	Active   bool
	Since    int64 // unix time of the deposit
	LastMove int64 // unix time of the last move, 0 if none
	Count    int   // moves so far
	Moves    []*Move
}

// Move records one rebalance, so the owner can see exactly what happened.
type Move struct {
	Time     int64
	Height   int64
	Keeper   address
	Side     rm.Side // where the price was: below or above the old range
	Spot     int32   // pool tick when the move started
	Average  int32   // average tick over the owner's wait window
	OldLower int32
	OldUpper int32
	NewLower int32
	NewUpper int32
	Out0     int64 // principal taken out
	Out1     int64
	Fee0     int64 // fees collected on the way out, and put back in
	Fee1     int64
	Tip0     int64 // paid to the keeper
	Tip1     int64
	Sell0    bool  // true if token0 was sold
	Sold     int64 // amount sold
	Bought   int64 // amount received
	Floor    int64 // the least the swap was allowed to return
	In0      int64 // put back into the new range
	In1      int64
	Back0    int64 // did not fit; sent to the owner
	Back1    int64
	Rewards  string // staking rewards sent to the owner, if any
	Unstaked bool   // it was in GnoSwap's staker and came out for the move
	Restaked bool   // it went back into the staker afterwards
}

type feedItem struct {
	ID   uint64
	Move *Move
}

var (
	guards     = avl.NewTree() // padded position id -> *Guard
	feed       []feedItem      // latest moves, newest last
	totalMoves int

	selfPath string  // this realm's package path
	selfAddr address // this realm's address

	// sandboxPath is the try-it realm deployed next to this one on the Onyx
	// testnet, where it hands out demo positions. Empty on other chains.
	sandboxPath string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	selfAddr = cur.Address()
	if runtime.ChainID() == "onyx-1" {
		sandboxPath = selfPath + "/sandbox"
	}
}

// Deposit puts a GnoSwap position you own under Range Keeper's care.
//
// First let this realm take the position NFT: call Approve on
// gno.land/r/gnoswap/gnft with this realm's address and the position ID. A
// staked position must be unstaked first; set restake to stake it again
// from here.
//
// spreadBps: how far a new range reaches each side of the price, in basis
// points (500 = about ±5%). waitMinutes: how long the price must stay outside
// your range before a keeper may move it. slippageBps: the most a move may
// lose against GnoSwap's oracle price. tipBps: what a keeper earns per move,
// as a share of the position (5 = 0.05%).
func Deposit(cur realm, positionId uint64, spreadBps, waitMinutes, slippageBps, tipBps uint64, restake bool) {
	caller := cur.Previous().Address()
	rules := newRules(spreadBps, waitMinutes, slippageBps, tipBps, restake)

	g := getGuard(positionId)
	if g != nil && g.Active {
		panic(ufmt.Sprintf("position %d is already deposited", positionId))
	}
	owner := ownerOf(positionId)
	if owner == stakerAddr {
		panic(ufmt.Sprintf("position %d is staked: unstake it in GnoSwap first, then deposit with restake on", positionId))
	}
	if owner != caller {
		panic(ufmt.Sprintf("only the owner of position %d (%s) can deposit it", positionId, owner.String()))
	}
	if liquidityOf(positionId) == "0" {
		panic(ufmt.Sprintf("position %d has no liquidity", positionId))
	}
	poolKey := poolKeyOf(positionId)
	token0, token1, fee := splitPoolKey(poolKey)
	lower, upper := ticksOf(positionId)

	takeNFT(cur, caller, positionId)

	if g == nil {
		g = &Guard{ID: positionId}
	}
	g.Owner = caller
	g.PoolKey = poolKey
	g.Token0 = token0
	g.Token1 = token1
	g.Fee = fee
	g.Spacing = spacingOf(poolKey)
	g.Lower = lower
	g.Upper = upper
	g.Rules = rules
	g.Active = true
	g.Staked = false
	g.Since = time.Now().Unix()
	if rules.Restake {
		stake(cur, positionId)
		g.Staked = true
	}
	guards.Set(key(positionId), g)

	chain.Emit("Deposit",
		"positionId", strconv.FormatUint(positionId, 10),
		"owner", caller.String(),
		"pool", poolKey,
		"restake", strconv.FormatBool(rules.Restake),
	)
}

// Withdraw gives the position NFT back to its owner, unstaking it first if
// needed (staking rewards go to the owner too). Only the owner can call it.
func Withdraw(cur realm, positionId uint64) {
	g := mustGuard(positionId)
	assertOwner(cur, g)

	rewards := ""
	if g.Staked {
		rewards = unstake(cur, g)
		g.Staked = false
	}
	giveNFT(cur, g.Owner, positionId)
	g.Active = false

	chain.Emit("Withdraw",
		"positionId", strconv.FormatUint(positionId, 10),
		"owner", g.Owner.String(),
		"rewards", rewards,
	)
}

// SetRules changes a position's rules. Only the owner can call it. Turning
// restake on stakes the position now; turning it off unstakes it now.
func SetRules(cur realm, positionId uint64, spreadBps, waitMinutes, slippageBps, tipBps uint64, restake bool) {
	g := mustGuard(positionId)
	assertOwner(cur, g)

	rules := newRules(spreadBps, waitMinutes, slippageBps, tipBps, restake)
	rules.Paused = g.Rules.Paused
	if restake && !g.Staked {
		stake(cur, positionId)
		g.Staked = true
	}
	if !restake && g.Staked {
		unstake(cur, g)
		g.Staked = false
	}
	g.Rules = rules

	chain.Emit("SetRules",
		"positionId", strconv.FormatUint(positionId, 10),
		"spreadBps", strconv.FormatUint(spreadBps, 10),
		"waitMinutes", strconv.FormatUint(waitMinutes, 10),
		"slippageBps", strconv.FormatUint(slippageBps, 10),
		"tipBps", strconv.FormatUint(tipBps, 10),
		"restake", strconv.FormatBool(restake),
	)
}

// Pause stops keepers from moving a position until Resume. Only the owner
// can call it.
func Pause(cur realm, positionId uint64) {
	g := mustGuard(positionId)
	assertOwner(cur, g)
	g.Rules.Paused = true
	chain.Emit("Pause", "positionId", strconv.FormatUint(positionId, 10))
}

// Resume lets keepers move a paused position again. Only the owner can call
// it.
func Resume(cur realm, positionId uint64) {
	g := mustGuard(positionId)
	assertOwner(cur, g)
	g.Rules.Paused = false
	chain.Emit("Resume", "positionId", strconv.FormatUint(positionId, 10))
}

// Rebalance moves a position's range back around the price. Anyone can call
// it, but it only works when the owner's rules allow a move right now (see
// Status). The caller earns the owner's tip.
func Rebalance(cur realm, positionId uint64) {
	keeper := cur.Previous().Address()
	g := mustGuard(positionId)
	now := time.Now().Unix()
	st := check(g, now)
	if !st.Ready {
		panic("not ready to move: " + st.Reason)
	}
	deadline := now + 300

	m := &Move{
		Time:     now,
		Height:   runtime.ChainHeight(),
		Keeper:   keeper,
		Side:     st.Side,
		Spot:     st.Spot,
		Average:  st.Average,
		OldLower: g.Lower,
		OldUpper: g.Upper,
	}

	// 1. Leave the staker. Rewards earned so far go to the owner.
	if g.Staked {
		m.Rewards = unstake(cur, g)
		m.Unstaked = true
		g.Staked = false
	}

	// 2. Take everything out. GnoSwap collects the fees first.
	m.Fee0, m.Fee1, m.Out0, m.Out1 = takeOut(cur, positionId, liquidityOf(positionId), deadline)
	have0 := balanceOf(g.Token0, selfAddr)
	have1 := balanceOf(g.Token1, selfAddr)

	// 3. Pay the keeper, unless the owner is moving their own position.
	if keeper != g.Owner && g.Rules.TipBps > 0 {
		m.Tip0 = shareOf(have0, g.Rules.TipBps)
		m.Tip1 = shareOf(have1, g.Rules.TipBps)
		send(cur, g.Token0, keeper, m.Tip0)
		send(cur, g.Token1, keeper, m.Tip1)
		have0 -= m.Tip0
		have1 -= m.Tip1
	}

	// 4. The new range: centred on the price, as wide as the owner asked.
	lower, upper, err := rm.Centered(st.Spot, int32(2*g.Rules.SpreadBps), g.Spacing)
	if err != nil {
		panic(err)
	}

	// 5. Swap so the tokens fit the new range, sized for the price impact of
	// the swap itself (the position's own liquidity is out of the pool now).
	// The least we accept is priced from the oracle's one-minute average, not
	// the spot price.
	feePPM := uint64(g.Fee) + router.GetSwapFee()*100
	plan := rm.PlanSwap(st.SqrtSpot, lower, upper,
		u256.NewUintFromInt64(have0), u256.NewUintFromInt64(have1), feePPM, poolLiquidity(g.PoolKey))
	if plan.AmountIn.Gte(u256.NewUintFromInt64(dust)) {
		sqrtRecent := gnsmath.TickMathGetSqrtRatioAtTick(st.Recent)
		floor := rm.MinOut(plan.ZeroForOne, plan.AmountIn, sqrtRecent, feePPM, g.Rules.SlippageBps)
		m.Sell0 = plan.ZeroForOne
		m.Floor = floor.Int64()
		m.Sold, m.Bought = swap(cur, g, plan.ZeroForOne, plan.AmountIn.Int64(), m.Floor, deadline)
		have0 = balanceOf(g.Token0, selfAddr)
		have1 = balanceOf(g.Token1, selfAddr)
	}

	// 6. Put it back in the new range.
	m.In0, m.In1 = putBack(cur, g, lower, upper, have0, have1, deadline)
	m.NewLower = lower
	m.NewUpper = upper
	g.Lower = lower
	g.Upper = upper

	// 7. Whatever did not fit goes to the owner, so this realm keeps nothing.
	m.Back0 = balanceOf(g.Token0, selfAddr)
	m.Back1 = balanceOf(g.Token1, selfAddr)
	send(cur, g.Token0, g.Owner, m.Back0)
	send(cur, g.Token1, g.Owner, m.Back1)

	// 8. Back into the staker if the owner wants it.
	if g.Rules.Restake {
		stake(cur, positionId)
		g.Staked = true
		m.Restaked = true
	}

	g.LastMove = now
	g.Count++
	g.Moves = appendMove(g.Moves, m)
	feed = appendFeed(feed, feedItem{ID: positionId, Move: m})
	totalMoves++

	chain.Emit("Rebalance",
		"positionId", strconv.FormatUint(positionId, 10),
		"keeper", keeper.String(),
		"side", m.Side.String(),
		"spotTick", itoa32(m.Spot),
		"averageTick", itoa32(m.Average),
		"oldLower", itoa32(m.OldLower),
		"oldUpper", itoa32(m.OldUpper),
		"newLower", itoa32(lower),
		"newUpper", itoa32(upper),
		"sold", strconv.FormatInt(m.Sold, 10),
		"bought", strconv.FormatInt(m.Bought, 10),
		"tip0", strconv.FormatInt(m.Tip0, 10),
		"tip1", strconv.FormatInt(m.Tip1, 10),
	)
}

// Status says, in plain words, whether a position can be moved right now
// and why.
func Status(positionId uint64) string {
	g := getGuard(positionId)
	if g == nil {
		return "not deposited"
	}
	st := check(g, time.Now().Unix())
	if st.Ready {
		return "ready: " + st.Reason
	}
	return st.Reason
}

// Ready lists the positions a keeper can move right now, comma-separated.
func Ready() string {
	now := time.Now().Unix()
	out := ""
	guards.Iterate("", "", func(_ string, v any) bool {
		g := v.(*Guard)
		if !g.Active {
			return false
		}
		if check(g, now).Ready {
			if out != "" {
				out += ","
			}
			out += strconv.FormatUint(g.ID, 10)
		}
		return false
	})
	return out
}

// MoveCount returns how many times a position has been moved here, or 0 if
// it is not deposited.
func MoveCount(positionId uint64) int {
	g := getGuard(positionId)
	if g == nil {
		return 0
	}
	return g.Count
}

// LastMove describes a position's latest move in one line, or returns ""
// if it has not been moved.
func LastMove(positionId uint64) string {
	g := getGuard(positionId)
	if g == nil || len(g.Moves) == 0 {
		return ""
	}
	m := g.Moves[len(g.Moves)-1]
	return fmtTime(m.Time) + ": " + moveSummary(g, m)
}

// Address returns this realm's address: the one to approve in gnft before
// depositing.
func Address() address {
	return selfAddr
}

func newRules(spreadBps, waitMinutes, slippageBps, tipBps uint64, restake bool) Rules {
	if spreadBps < MinSpreadBps || spreadBps > MaxSpreadBps {
		panic(ufmt.Sprintf("spreadBps must be between %d and %d", MinSpreadBps, MaxSpreadBps))
	}
	if waitMinutes < MinWaitMinutes || waitMinutes > MaxWaitMinutes {
		panic(ufmt.Sprintf("waitMinutes must be between %d and %d", MinWaitMinutes, MaxWaitMinutes))
	}
	if slippageBps < MinSlippageBps || slippageBps > MaxSlippageBps {
		panic(ufmt.Sprintf("slippageBps must be between %d and %d", MinSlippageBps, MaxSlippageBps))
	}
	if tipBps > MaxTipBps {
		panic(ufmt.Sprintf("tipBps must be at most %d", MaxTipBps))
	}
	return Rules{
		SpreadBps:   spreadBps,
		WaitMinutes: waitMinutes,
		SlippageBps: slippageBps,
		TipBps:      tipBps,
		Restake:     restake,
	}
}

func assertOwner(cur realm, g *Guard) {
	if !g.Active {
		panic(ufmt.Sprintf("position %d was withdrawn", g.ID))
	}
	if cur.Previous().Address() != g.Owner {
		panic(ufmt.Sprintf("only the owner of position %d can do this", g.ID))
	}
}

func getGuard(id uint64) *Guard {
	v := guards.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Guard)
}

func mustGuard(id uint64) *Guard {
	g := getGuard(id)
	if g == nil {
		panic(ufmt.Sprintf("position %d is not deposited here", id))
	}
	return g
}

// key pads ids so the tree iterates in numeric order.
func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func shareOf(amount int64, bps uint64) int64 {
	if amount <= 0 {
		return 0
	}
	return rm.Bps(u256.NewUintFromInt64(amount), bps).Int64()
}

func appendMove(list []*Move, m *Move) []*Move {
	list = append(list, m)
	if len(list) <= movesKept {
		return list
	}
	kept := make([]*Move, movesKept)
	copy(kept, list[len(list)-movesKept:])
	return kept
}

func appendFeed(list []feedItem, item feedItem) []feedItem {
	list = append(list, item)
	if len(list) <= feedKept {
		return list
	}
	kept := make([]feedItem, feedKept)
	copy(kept, list[len(list)-feedKept:])
	return kept
}

func itoa32(v int32) string {
	return strconv.FormatInt(int64(v), 10)
}
