// Package pmrouter is the peer to peer limit order layer of Gaze.
//
// It ports PMRouter.sol. A maker escrows one side of a market at a fixed ratio
// of shares to collateral: a buy order escrows collateral and receives shares
// when a taker sells into it, and a sell order escrows shares and receives
// collateral when a taker buys from it. An order may allow partial fills, it
// expires at a deadline, and whatever the taker pays lands in a pot that the
// maker claims.
//
// In the source contract the escrow itself lives in the ZAMM order book. A Gno
// realm cannot hand custody to another realm's internal order book, so the
// escrow lives here: the realm holds the collateral and the shares, the fill
// arithmetic reproduces the ratio pricing of the ZAMM order, and the AMM is
// used directly for the swap paths.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package pmrouter

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/keccak256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	rmath "gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// Denom is the collateral denom the order layer escrows.
const Denom = "ugnot"

// Order is one escrowed limit order.
type Order struct {
	Hash             string
	Owner            address
	MarketId         string
	Index            int // position among the orders of the market, which breaks price ties
	IsYes            bool
	IsBuy            bool
	Shares           *uint256.Uint // total shares of the order
	Collateral       *uint256.Uint // total collateral of the order
	SharesFilled     *uint256.Uint
	CollateralFilled *uint256.Uint
	Deadline         int64
	PartialFill      bool
	Active           bool
	EscrowShares     *uint256.Uint // remaining escrowed shares of a sell order
	EscrowCollateral *uint256.Uint // remaining escrowed collateral of a buy order
	ClaimableShares  *uint256.Uint // shares a buy order acquired, waiting for the maker
	ClaimableColl    *uint256.Uint // collateral a sell order earned, waiting for the maker
}

// Level is one price level of the order book view.
type Level struct {
	PriceBps   int64
	Shares     *uint256.Uint
	Collateral *uint256.Uint
	Count      int
}

var (
	admin        address   // the account that sets the fee tier of a market
	orders       *avl.Tree // order hash -> *Order
	marketOrders *avl.Tree // marketId + "/" + index -> order hash
	userOrders   *avl.Tree // user + "/" + index -> order hash
	marketCount  *avl.Tree // marketId -> int
	userCount    *avl.Tree // user -> int
	feeIds       *avl.Tree // marketId -> fee id of the canonical pool
	nonces       *avl.Tree // user -> int, makes every order hash unique
	tradeTotal   *avl.Tree // marketId -> filled shares, for the market view
	books        *avl.Tree // marketId + "/" + side + "/" + direction -> live index of that book
)

func init() {
	orders = avl.NewTree()
	marketOrders = avl.NewTree()
	userOrders = avl.NewTree()
	marketCount = avl.NewTree()
	userCount = avl.NewTree()
	feeIds = avl.NewTree()
	nonces = avl.NewTree()
	tradeTotal = avl.NewTree()
	books = avl.NewTree()
	// Deployment and init are one transaction, so the origin caller is the
	// account that deployed the realm.
	admin = unsafe.OriginCaller()
	chain.Emit("AdminSet", "admin", admin.String())
}

func thisAddr() address {
	return unsafe.CurrentRealm().Address()
}

func callerAddr() address {
	return unsafe.PreviousRealm().Address()
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func zero() *uint256.Uint {
	return uint256.Zero()
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func itoa(v int) string {
	return strconv.Itoa(v)
}

func treeInt(t *avl.Tree, key string) int {
	v := t.Get(key)
	if v == nil {
		return 0
	}
	return v.(int)
}

func tokenId(marketId string, isYes bool) string {
	m := pamm.GetMarket(marketId)
	if isYes {
		return m.Id
	}
	return m.NoId
}

func requireOpen(marketId string) {
	if !pamm.TradingOpen(marketId) {
		errors.Fail(errors.State, "market is not trading")
	}
}

// Admin returns the account that registers markets and their fee tiers.
func Admin() address {
	return admin
}

// SetAdmin hands the registration of markets to a new administrator, which must
// be a canonical address.
func SetAdmin(cur realm, next address) {
	requireAdmin()
	errors.RequireAddress("admin", next)
	admin = next
	chain.Emit("AdminSet", "admin", next.String())
}

func requireAdmin() {
	if callerAddr() != admin {
		errors.Fail(errors.Unauthorized, "caller is not the admin")
	}
}

// Register enables orders on a market and records the fee tier of its pool.
// Only the administrator can change the fee tier of an existing registration.
func Register(cur realm, marketId, feeId string) {
	requireAdmin()
	register(marketId, feeId)
}

// RegisterFromRouter lets the canonical router register a new market during bootstrap.
func RegisterFromRouter(cur realm, marketId, feeId string) {
	if unsafe.PreviousRealm().PkgPath() != shares.RouterPath {
		errors.Fail(errors.Unauthorized, "caller is not the router")
	}
	if IsRegistered(marketId) {
		errors.Fail(errors.State, "market already registered")
	}
	register(marketId, feeId)
}

func register(marketId, feeId string) {
	GetMarketOrPanic(marketId)
	if feeId == "" {
		feeId = "30"
	}
	feeIds.Set(marketId, feeId)
	chain.Emit("MarketRegistered", "marketId", marketId, "feeId", feeId)
}

// GetMarketOrPanic returns a market that orders can serve and panics when the
// market realm does not know it. It returns the market realm's copy of the
// record, which shares no pointer with that realm's storage.
func GetMarketOrPanic(marketId string) pamm.MarketView {
	return pamm.MarketInfo(marketId)
}

// FeeIdOf returns the registered fee tier of a market.
func FeeIdOf(marketId string) string {
	v := feeIds.Get(marketId)
	if v == nil {
		return "30"
	}
	return v.(string)
}

// IsRegistered reports whether a market accepts orders.
func IsRegistered(marketId string) bool {
	return feeIds.Has(marketId)
}

func poolIdOf(marketId string) string {
	m := pamm.GetMarket(marketId)
	_, _, _, poolId := amm.PoolKey(m.Id, m.NoId, FeeIdOf(marketId))
	return poolId
}

// orderHash derives a unique id for an order of a maker.
func orderHash(owner address, marketId string, isYes, isBuy bool, sharesIn, collateralIn *uint256.Uint,
	deadline int64, partialFill bool, nonce int) string {
	raw := "ORDER:" + owner.String() + ":" + marketId + ":" + boolString(isYes) + ":" +
		boolString(isBuy) + ":" + sharesIn.String() + ":" + collateralIn.String() + ":" +
		math.FormatI64(deadline) + ":" + boolString(partialFill) + ":" + itoa(nonce)
	h := keccak256.Sum256([]byte(raw))
	return hex.EncodeToString(h[:])
}

// nextNonce hands out the per maker counter that keeps order ids unique.
func nextNonce(owner address) int {
	key := owner.String()
	n := treeInt(nonces, key)
	nonces.Set(key, n+1)
	return n
}

func getOrder(orderHash string) *Order {
	v := orders.Get(orderHash)
	if v == nil {
		errors.Fail(errors.NotFound, "order not found")
	}
	return v.(*Order)
}

// MakeOrder escrows one side of a market and posts limit order.
//
// A buy order escrows collateral and asks for shares. A sell order escrows
// shares and asks for collateral. The ratio between the two amounts is the
// price the maker accepts.
//
// The caller pays the escrow, and to owns the order: only to can cancel it and
// claim what its fills pay. An empty to makes the caller the owner.
func MakeOrder(cur realm, marketId string, isYes, isBuy bool, sharesIn, collateralIn int64,
	deadline int64, partialFill bool, to address) string {
	hash, userPaid := placeOrder(cur, marketId, isYes, isBuy, sharesIn, collateralIn, deadline, partialFill, to, nil)
	if userPaid {
		runtime.AssertOriginCall()
	}
	return hash
}

// ReplaceOrder cancels the unfilled portion and posts a new order at the
// back of its price queue. The amounts describe the new order only; proceeds
// already earned remain claimable under the original hash. Only the escrow
// difference moves between the realm and the maker. Bind the reviewed escrow
// so that intervening fills cannot turn a refund into a wallet debit.
func ReplaceOrder(cur realm, orderHash string, sharesIn, collateralIn, deadline int64, partialFill bool, expectedEscrow int64) string {
	old := getOrder(orderHash)
	if old.Owner != callerAddr() {
		errors.Fail(errors.Unauthorized, "caller is not the order owner")
	}
	if !IsOrderActive(orderHash) {
		errors.Fail(errors.State, "order is not active")
	}
	escrow := old.EscrowShares
	if old.IsBuy {
		escrow = old.EscrowCollateral
	}
	if !escrow.Eq(math.Amount("expectedEscrow", expectedEscrow)) {
		errors.Fail(errors.State, "escrow changed; review the order again")
	}
	hash, userPaid := placeOrder(cur, old.MarketId, old.IsYes, old.IsBuy, sharesIn, collateralIn,
		deadline, partialFill, old.Owner, old)
	chain.Emit("OrderReplaced", "oldOrderHash", orderHash, "orderHash", hash,
		"marketId", old.MarketId, "owner", old.Owner.String(), "isYes", boolString(old.IsYes), "isBuy", boolString(old.IsBuy))
	if userPaid {
		runtime.AssertOriginCall()
	}
	return hash
}

func placeOrder(cur realm, marketId string, isYes, isBuy bool, sharesIn, collateralIn, deadline int64,
	partialFill bool, to address, old *Order) (string, bool) {
	shareAmount := math.Amount("sharesIn", sharesIn)
	collateral := math.Amount("collateralIn", collateralIn)
	owner := callerAddr()
	to = errors.ReceiverOrCaller(to, owner)
	if !IsRegistered(marketId) {
		errors.Fail(errors.Unauthorized, "market is not registered for orders")
	}
	requireOpen(marketId)
	if shareAmount.IsZero() || collateral.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	m := pamm.GetMarket(marketId)
	if deadline <= nowUnix() {
		errors.Fail(errors.Timing, "deadline passed")
	}
	if deadline > m.Close {
		deadline = m.Close
	}

	hash := orderHash(to, marketId, isYes, isBuy, shareAmount, collateral, deadline, partialFill,
		nextNonce(to))
	if orders.Has(hash) {
		errors.Fail(errors.State, "order exists")
	}

	order := &Order{
		Hash:             hash,
		Owner:            to,
		MarketId:         marketId,
		IsYes:            isYes,
		IsBuy:            isBuy,
		Shares:           shareAmount.Clone(),
		Collateral:       collateral.Clone(),
		SharesFilled:     zero(),
		CollateralFilled: zero(),
		Deadline:         deadline,
		PartialFill:      partialFill,
		Active:           true,
		EscrowShares:     zero(),
		EscrowCollateral: zero(),
		ClaimableShares:  zero(),
		ClaimableColl:    zero(),
	}

	priorShares, priorColl := zero(), zero()
	if old != nil {
		priorShares, priorColl = old.EscrowShares, old.EscrowCollateral
	}
	userPaid := false
	if isBuy {
		due := zero()
		if collateral.Gt(priorColl) {
			due = math.Sub(collateral, priorColl)
		}
		if selfCoin() < math.ToInt64(collateral) {
			errors.Fail(errors.Transfer, "collateral was not sent with the call")
		}
		userPaid = requirePaid(due)
		if priorColl.Gt(collateral) {
			sendCoins(cur, owner, math.Sub(priorColl, collateral))
		}
		order.EscrowCollateral = collateral.Clone()
	} else {
		userPaid = rejectAttachedCoins()
		id := tokenId(marketId, isYes)
		if shareAmount.Gt(priorShares) {
			shares.Move(cross(cur), owner, thisAddr(), id, math.Sub(shareAmount, priorShares))
		} else if priorShares.Gt(shareAmount) {
			shares.Move(cross(cur), thisAddr(), owner, id, math.Sub(priorShares, shareAmount))
		}
		order.EscrowShares = shareAmount.Clone()
	}
	if old != nil {
		cancel(old, owner)
	}

	orders.Set(hash, order)
	order.Index = indexOrder(marketId, hash, to)
	list(order)
	chain.Emit("OrderPlaced", "orderHash", hash, "marketId", marketId, "owner", to.String(), "caller", owner.String(),
		"isYes", boolString(isYes), "isBuy", boolString(isBuy), "shares", shareAmount.String(),
		"collateral", collateral.String(), "deadline", math.FormatI64(deadline),
		"partialFill", boolString(partialFill))
	return hash, userPaid
}

// indexOrder records an order in the history of its market and its owner and
// returns its position in the market's history.
func indexOrder(marketId, hash string, owner address) int {
	mi := treeInt(marketCount, marketId)
	marketOrders.Set(marketId+"/"+padIndex(mi), hash)
	marketCount.Set(marketId, mi+1)
	indexOwner(owner.String(), hash)
	indexOwner(ownerMarketKey(owner, marketId), hash)
	return mi
}

func indexOwner(key, hash string) {
	i := treeInt(userCount, key)
	userOrders.Set(key+"/"+padIndex(i), hash)
	userCount.Set(key, i+1)
}

// FillOrder fills an order from the taker side. A buy order is filled by a taker
// that sells shares to it, and a sell order is filled by a taker that buys
// shares from it. A zero amount fills everything that is available.
func FillOrder(cur realm, orderHash string, sharesToFill int64,
	to address) (*uint256.Uint, *uint256.Uint) {
	fillShares := math.Amount("sharesToFill", sharesToFill)
	to = errors.ReceiverOrCaller(to, callerAddr())
	movedShares, movedCollateral, userPaid := fillOrder(cur, getOrder(orderHash), fillShares, to, true)
	if userPaid {
		runtime.AssertOriginCall()
	}
	return movedShares, movedCollateral
}

// fillOrder fills an order for the caller of the entry point. What the taker
// receives goes to to, which the entry point resolves with
// errors.ReceiverOrCaller once for all of its fills. With checkPayment it
// checks that the message paid exactly this fill and reports whether a user
// paid. FillOrdersThenSwap checks its whole budget itself, because one payment
// covers several fills there.
func fillOrder(cur realm, order *Order, sharesToFill *uint256.Uint,
	to address, checkPayment bool) (*uint256.Uint, *uint256.Uint, bool) {
	taker := callerAddr()
	if !order.Active {
		errors.Fail(errors.State, "order is not active")
	}
	requireOpen(order.MarketId)
	if nowUnix() > order.Deadline {
		errors.Fail(errors.Timing, "order expired")
	}

	remainingShares := math.Sub(order.Shares, order.SharesFilled)
	if remainingShares.IsZero() {
		errors.Fail(errors.State, "order is not active")
	}
	fill := remainingShares.Clone()
	if !sharesToFill.IsZero() && sharesToFill.Lt(remainingShares) {
		fill = sharesToFill.Clone()
	}
	if !order.PartialFill && fill.Lt(remainingShares) {
		errors.Fail(errors.Validation, "the order must be filled in full")
	}
	if fill.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}

	movedShares, movedCollateral := fillAmounts(order, fill)
	userPaid := false
	if order.IsBuy {
		// The taker sells shares and receives collateral from the escrow.
		shares.Move(cross(cur), taker, thisAddr(), tokenId(order.MarketId, order.IsYes), movedShares)
		order.EscrowCollateral = math.Sub(order.EscrowCollateral, movedCollateral)
		order.ClaimableShares = math.Add(order.ClaimableShares, movedShares)
		sendCoins(cur, to, movedCollateral)
	} else {
		// The taker buys shares and pays collateral to the escrow.
		if selfCoin() < math.ToInt64(movedCollateral) {
			errors.Fail(errors.Transfer, "collateral was not sent with the call")
		}
		if checkPayment {
			userPaid = requirePaid(movedCollateral)
		}
		order.EscrowShares = math.Sub(order.EscrowShares, movedShares)
		order.ClaimableColl = math.Add(order.ClaimableColl, movedCollateral)
		shares.Move(cross(cur), thisAddr(), to, tokenId(order.MarketId, order.IsYes), movedShares)
	}

	order.SharesFilled = math.Add(order.SharesFilled, movedShares)
	order.CollateralFilled = math.Add(order.CollateralFilled, movedCollateral)
	if order.SharesFilled.Eq(order.Shares) {
		order.Active = false
		unlist(order)
	}
	tradeTotal.Set(order.MarketId, math.Add(treeUint(tradeTotal, order.MarketId), movedShares))
	chain.Emit("OrderFilled", "orderHash", order.Hash, "taker", taker.String(),
		"owner", order.Owner.String(), "marketId", order.MarketId, "isYes", boolString(order.IsYes), "isBuy", boolString(order.IsBuy),
		"shares", movedShares.String(), "collateral", movedCollateral.String(),
		"to", to.String())
	return movedShares, movedCollateral, userPaid
}

// A bid pays the floor of the cumulative price. Rounding each fill down
// separately would hand the last seller every previous seller's remainder.
func bidPayment(order *Order, fill *uint256.Uint) *uint256.Uint {
	total := math.MulDiv(math.Add(order.SharesFilled, fill), order.Collateral, order.Shares)
	return math.Sub(total, order.CollateralFilled)
}

// fillAmounts returns the shares and the collateral that a fill of an order
// moves. FillOrder and the route planner share it, so a planned fill moves
// exactly what the plan counted.
func fillAmounts(order *Order, fill *uint256.Uint) (*uint256.Uint, *uint256.Uint) {
	remainingShares := math.Sub(order.Shares, order.SharesFilled)
	movedShares := fill.Clone()
	if order.IsBuy {
		movedCollateral := bidPayment(order, fill)
		if movedCollateral.IsZero() {
			errors.Fail(errors.Validation, "amount is zero")
		}
		return movedShares, movedCollateral
	}
	// Price the cumulative filled quantity and charge only its increment.
	// This carries rounding across fills and makes the final total exact.
	totalFilled := math.Add(order.SharesFilled, fill)
	totalDue := math.MulDivUp(totalFilled, order.Collateral, order.Shares)
	movedCollateral := math.Sub(totalDue, order.CollateralFilled)
	// A partial fill must have a price and leave at least one unit of
	// collateral for the remaining shares. Otherwise fill the rest together.
	if !fill.Eq(remainingShares) && (movedCollateral.IsZero() || totalDue.Eq(order.Collateral)) {
		errors.Fail(errors.Validation, "fill too small or leaves an unpriced remainder")
	}
	if order.EscrowShares.Lt(movedShares) {
		movedShares = order.EscrowShares.Clone()
	}
	return movedShares, movedCollateral
}

// CancelOrder returns the remaining escrow. Proceeds stay available to ClaimProceeds.
func CancelOrder(cur realm, orderHash string, to address) (*uint256.Uint, *uint256.Uint) {
	owner := callerAddr()
	to = errors.ReceiverOrCaller(to, owner)
	order := getOrder(orderHash)
	if order.Owner != owner {
		errors.Fail(errors.Unauthorized, "caller is not the order owner")
	}
	userPaid := rejectAttachedCoins()
	refundedShares := order.EscrowShares.Clone()
	refundedCollateral := order.EscrowCollateral.Clone()
	cancel(order, to)
	if !refundedCollateral.IsZero() {
		sendCoins(cur, to, refundedCollateral)
	}
	if !refundedShares.IsZero() {
		shares.Move(cross(cur), thisAddr(), to, tokenId(order.MarketId, order.IsYes), refundedShares)
	}
	if userPaid {
		runtime.AssertOriginCall()
	}
	return refundedShares, refundedCollateral
}

func cancel(order *Order, to address) {
	chain.Emit("OrderCancelled", "orderHash", order.Hash, "owner", order.Owner.String(), "to", to.String(),
		"marketId", order.MarketId, "isYes", boolString(order.IsYes), "isBuy", boolString(order.IsBuy),
		"shares", order.EscrowShares.String(), "collateral", order.EscrowCollateral.String())
	order.EscrowShares = zero()
	order.EscrowCollateral = zero()
	order.Active = false
	unlist(order)
}

// ClaimProceeds pays what the order acquired or earned from its fills.
func ClaimProceeds(cur realm, orderHash string, to address) (*uint256.Uint, *uint256.Uint) {
	owner := callerAddr()
	to = errors.ReceiverOrCaller(to, owner)
	order := getOrder(orderHash)
	if order.Owner != owner {
		errors.Fail(errors.Unauthorized, "caller is not the order owner")
	}
	userPaid := rejectAttachedCoins()
	sharesOut := order.ClaimableShares.Clone()
	collateralOut := order.ClaimableColl.Clone()
	order.ClaimableShares = zero()
	order.ClaimableColl = zero()
	if !sharesOut.IsZero() {
		shares.Move(cross(cur), thisAddr(), to, tokenId(order.MarketId, order.IsYes), sharesOut)
	}
	if !collateralOut.IsZero() {
		sendCoins(cur, to, collateralOut)
	}
	chain.Emit("ProceedsClaimed", "orderHash", orderHash, "to", to.String(),
		"owner", order.Owner.String(), "marketId", order.MarketId, "isYes", boolString(order.IsYes), "isBuy", boolString(order.IsBuy),
		"shares", sharesOut.String(), "collateral", collateralOut.String())
	if userPaid {
		runtime.AssertOriginCall()
	}
	return sharesOut, collateralOut
}

// ---------------------------------------------------------------------------
// Collateral custody
// ---------------------------------------------------------------------------

func selfCoin() int64 {
	return banker.NewReadonlyBanker().GetCoin(thisAddr(), Denom)
}

func originSendOf(denom string) *uint256.Uint {
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom == denom {
			return uint256.NewUint(uint64(coin.Amount))
		}
	}
	return zero()
}

func trustedCaller() bool {
	prev := unsafe.PreviousRealm().PkgPath()
	return prev == shares.RouterPath || prev == shares.PammPath || prev == shares.PmRouterPath
}

// requirePaid verifies that a message delivered the collateral it is about to
// spend. A trusted deployment realm must have transferred the coins in before
// the call. Otherwise the caller must be a direct user call that carries the
// coins: in a MsgCall the chain credits them to this realm before execution. A
// MsgRun script also reports its coins in OriginSend, but they stay with the
// script's caller, so IsUserCall is required rather than IsUser. The user must
// send exactly the amount, in this denom only, so nothing is left stranded
// here. An entry point with a spending ceiling passes the ceiling and refunds
// the part it does not spend.
//
// It reports whether a user paid. The entry point then calls
// runtime.AssertOriginCall in its own body, because that assertion counts call
// frames and fails from inside a helper. It runs at the end of the body: a
// message is atomic, so its failure reverts everything the call did.
func requirePaid(amount *uint256.Uint) bool {
	if trustedCaller() {
		return false
	}
	if !unsafe.PreviousRealm().IsUserCall() {
		errors.Fail(errors.Unauthorized, "collateral can only be paid by a direct user call or a deployment realm")
	}
	for _, coin := range unsafe.OriginSend() {
		if coin.Denom != Denom {
			errors.Fail(errors.Transfer, "the call sent a coin other than the collateral")
		}
	}
	if !originSendOf(Denom).Eq(amount) {
		errors.Fail(errors.Transfer, "the call must send exactly the collateral it spends")
	}
	return true
}

// rejectAttachedCoins guards the entry points that take no payment. Coins that
// a MsgCall attaches to such a call are credited to this realm and nothing
// would ever return them, so a direct user call must carry none. It does not
// restrict who may call: a realm that owns an order, or a MsgRun script, must
// still cancel and claim, and the coins of a call that another realm or script
// forwards stay with that caller. Like requirePaid, it reports whether this was
// a direct user call, and the entry point then calls runtime.AssertOriginCall
// in its own body.
func rejectAttachedCoins() bool {
	if trustedCaller() || !unsafe.PreviousRealm().IsUserCall() {
		return false
	}
	if len(unsafe.OriginSend()) != 0 {
		errors.Fail(errors.Transfer, "this call takes no coins")
	}
	return true
}

func sendCoins(cur realm, to address, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	if selfCoin() < n {
		errors.Fail(errors.Transfer, "order layer balance below payout")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), to,
		chain.NewCoins(chain.NewCoin(Denom, n)))
}

func treeUint(t *avl.Tree, key string) *uint256.Uint {
	v := t.Get(key)
	if v == nil {
		return uint256.Zero()
	}
	return v.(*uint256.Uint)
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

// OrderView is a copy of an order for callers outside the realm.
func OrderView(orderHash string) Order {
	return copyOrder(getOrder(orderHash))
}

func copyOrder(o *Order) Order {
	return Order{
		Hash:             o.Hash,
		Owner:            o.Owner,
		MarketId:         o.MarketId,
		Index:            o.Index,
		IsYes:            o.IsYes,
		IsBuy:            o.IsBuy,
		Shares:           o.Shares.Clone(),
		Collateral:       o.Collateral.Clone(),
		SharesFilled:     o.SharesFilled.Clone(),
		CollateralFilled: o.CollateralFilled.Clone(),
		Deadline:         o.Deadline,
		PartialFill:      o.PartialFill,
		Active:           o.Active,
		EscrowShares:     o.EscrowShares.Clone(),
		EscrowCollateral: o.EscrowCollateral.Clone(),
		ClaimableShares:  o.ClaimableShares.Clone(),
		ClaimableColl:    o.ClaimableColl.Clone(),
	}
}

// GetOrder returns an order by id.
func GetOrder(orderHash string) Order {
	return OrderView(orderHash)
}

// IsOrderActive reports whether an order can still be filled.
func IsOrderActive(orderHash string) bool {
	v := orders.Get(orderHash)
	if v == nil {
		return false
	}
	o := v.(*Order)
	if !o.Active {
		return false
	}
	if nowUnix() > o.Deadline {
		return false
	}
	return pamm.TradingOpen(o.MarketId)
}

// GetMarketOrderCount returns the number of orders ever placed on a market.
func GetMarketOrderCount(marketId string) int {
	return treeInt(marketCount, marketId)
}

// GetUserOrderCount returns the number of orders ever placed by a user.
func GetUserOrderCount(user address) int {
	return treeInt(userCount, user.String())
}

// GetMarketOrderHashes returns a page of the order ids of a market, in the
// order they were placed. A limit of zero or less returns DefaultViewOrders
// ids, and a limit above MaxViewOrders returns MaxViewOrders ids.
func GetMarketOrderHashes(marketId string, offset, limit int) []string {
	return pageOf(marketOrders, marketId+"/", offset, limit)
}

// GetUserOrderHashes returns a page of the order ids of a user, with the limits
// of GetMarketOrderHashes.
func GetUserOrderHashes(user address, offset, limit int) []string {
	return pageOf(userOrders, user.String()+"/", offset, limit)
}

// pageOf reads a history page. History keys end in the position of the order,
// so the page starts at the key of its offset instead of counting the earlier
// keys.
func pageOf(t *avl.Tree, prefix string, offset, limit int) []string {
	out := []string{}
	limit = viewLimit(limit)
	if offset < 0 {
		offset = 0
	}
	t.Iterate(prefix+padIndex(offset), prefix+"\xff", func(key string, value any) bool {
		out = append(out, value.(string))
		return len(out) >= limit
	})
	return out
}

// FilledShares returns the shares that orders of a market have traded.
func FilledShares(marketId string) *uint256.Uint {
	return treeUint(tradeTotal, marketId).Clone()
}

// Render shows the order layer.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Gaze limit orders\n\n")
	if path == "" {
		b.WriteString("markets: " + itoa(feeIds.Size()) + "\n")
		shown := 0
		feeIds.Iterate("", "", func(key string, value any) bool {
			b.WriteString("\n## " + key + "\n")
			b.WriteString("- orders: " + itoa(GetMarketOrderCount(key)) + "\n")
			b.WriteString("- filled shares: " + FilledShares(key).String() + "\n")
			shown++
			return shown == MaxViewOrders
		})
		if shown < feeIds.Size() {
			b.WriteString("\nShowing the first " + itoa(shown) + " markets. Open a market by ID to see its book.\n")
		}
		return b.String()
	}
	marketId := path
	bids, asks := GetOrderbook(marketId, true, 20)
	b.WriteString("\nmarket " + marketId + "\n")
	b.WriteString("yes bids (buy orders, highest first):\n")
	if len(bids) == 0 {
		b.WriteString("- none\n")
	}
	for _, l := range bids {
		b.WriteString("- " + math.FormatI64(l.PriceBps) + " bps: collateral " +
			l.Collateral.String() + " in " + itoa(l.Count) + " orders\n")
	}
	b.WriteString("yes asks (sell orders, cheapest first):\n")
	if len(asks) == 0 {
		b.WriteString("- none\n")
	}
	for _, l := range asks {
		b.WriteString("- " + math.FormatI64(l.PriceBps) + " bps: shares " +
			l.Shares.String() + " in " + itoa(l.Count) + " orders\n")
	}
	return b.String()
}

// SwapShares swaps one side of a market for the other through the AMM.
func SwapShares(cur realm, marketId string, fromYes bool, amount, minOut int64,
	to address) *uint256.Uint {
	shareAmount := math.Amount("amount", amount)
	minimum := math.Amount("minOut", minOut)
	to = errors.ReceiverOrCaller(to, callerAddr())
	if shareAmount.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}
	requireOpen(marketId)
	m := pamm.GetMarket(marketId)
	pamm.EnsurePool(cross(cur), marketId, FeeIdOf(marketId))
	_, id1, _, poolId := amm.PoolKey(m.Id, m.NoId, FeeIdOf(marketId))
	inId := m.Id
	if !fromYes {
		inId = m.NoId
	}
	zeroForOne := id1 != inId
	return amm.SwapExactIn(cross(cur), callerAddr(), poolId, math.ToInt64(shareAmount), math.ToInt64(minimum),
		zeroForOne, to)
}

// FillOrdersThenSwap fills the orders of one side of a market first and swaps the
// remainder through the AMM.
//
// When isBuy is true the caller buys shares: the sell orders of the book are
// filled from the cheapest price and the rest is bought from the AMM with the
// remaining collateral. When isBuy is false the caller sells shares: the buy
// orders are filled from the highest price and the rest is sold to the AMM.
// Equally priced orders fill in the order they were placed.
//
// limit caps the number of orders filled: zero means DefaultRouteFills, and a
// limit above MaxRouteFills aborts. limitPriceBps is the worst price, in basis
// points of collateral per share, at which a resting order may fill: a ceiling
// for a buy and a floor for a sale, compared with the exact price of each
// order. Zero sets no price limit. The price limit applies only to resting
// orders; minOut bounds the output of the book and the AMM together.
//
// The book part visits at most MaxRouteScan entries. It skips an order that
// the rest of the amount cannot fill, removes an expired order from the index,
// and ends at the first order beyond the price limit. Whatever it leaves goes
// to the AMM. The OrdersRouted event reports why the book part stopped, and
// QuoteOrderFills previews it.
func FillOrdersThenSwap(cur realm, marketId string, isYes, isBuy bool, amount, limit, limitPriceBps,
	minOut int64, to address, deadline int64) (*uint256.Uint, *uint256.Uint) {
	budget := math.Amount("amount", amount)
	minimum := math.Amount("minOut", minOut)
	maxFills := routeFills(limit, limitPriceBps)
	to = errors.ReceiverOrCaller(to, callerAddr())
	if deadline != 0 && nowUnix() > deadline {
		errors.Fail(errors.Timing, "deadline passed")
	}
	requireOpen(marketId)
	if budget.IsZero() {
		errors.Fail(errors.Validation, "amount is zero")
	}

	// Check the entire budget before using any part for a fill or the AMM.
	userPaid := false
	if isBuy {
		if selfCoin() < math.ToInt64(budget) {
			errors.Fail(errors.Transfer, "collateral was not sent with the call")
		}
		userPaid = requirePaid(budget)
	}

	filledShares := zero()
	filledCollateral := zero()
	remaining := budget.Clone()
	plan := planRoute(marketId, isYes, isBuy, budget, maxFills, limitPriceBps)
	unlistExpired(marketId, isYes, !isBuy, plan.expired)
	for i, o := range plan.fills {
		movedShares, movedCollateral, _ := fillOrder(cur, o, plan.quantities[i], to, false)
		filledShares = math.Add(filledShares, movedShares)
		filledCollateral = math.Add(filledCollateral, movedCollateral)
		if isBuy {
			remaining = math.Sub(remaining, movedCollateral)
		} else {
			remaining = math.Sub(remaining, movedShares)
		}
	}
	chain.Emit("OrdersRouted", "marketId", marketId, "isYes", boolString(isYes),
		"isBuy", boolString(isBuy), "fills", itoa(len(plan.fills)), "scanned", itoa(plan.scanned),
		"stop", plan.stop)

	swapped := zero()
	if isBuy {
		// A completed book fill can leave too little collateral for a swap.
		// Return such dust to the payer even when the recipient differs.
		if !remaining.IsZero() {
			if !filledShares.IsZero() && buyRemainderIsDust(marketId, isYes, remaining) {
				sendCoins(cur, callerAddr(), remaining)
			} else {
				swapped = swapWithCollateral(cur, marketId, isYes, remaining, to)
			}
		}
	} else if !remaining.IsZero() {
		// The remainder is a share position that the AMM sells.
		swapped = sellSharesForCollateral(cur, marketId, isYes, remaining, to)
	}

	if isBuy {
		// A buy yields shares from the book and from the swap.
		total := math.Add(filledShares, swapped)
		if !minimum.IsZero() && total.Lt(minimum) {
			errors.Fail(errors.Slippage, "insufficient output")
		}
		if userPaid {
			runtime.AssertOriginCall()
		}
		return total, filledShares
	}
	// A sale yields collateral from the book and from the swap.
	total := math.Add(filledCollateral, swapped)
	if total.IsZero() {
		errors.Fail(errors.Liquidity, "insufficient liquidity for a sale")
	}
	if !minimum.IsZero() && total.Lt(minimum) {
		errors.Fail(errors.Slippage, "insufficient output")
	}
	return total, filledShares
}

// buyRemainderIsDust checks the opposite leg of a collateral split. Missing
// liquidity and halted markets still go through the usual AMM error path.
func buyRemainderIsDust(marketId string, buyYes bool, amount *uint256.Uint) bool {
	poolId := poolIdOf(marketId)
	now := nowUnix()
	if !amm.HasHook(poolId) || amm.CurrentFeeBps(poolId, now) >= math.BPS {
		return false
	}
	r0, r1 := amm.Reserves(poolId)
	if r0.IsZero() || r1.IsZero() {
		return false
	}
	m := pamm.GetMarket(marketId)
	zeroForOne := buyYes == (m.NoId < m.Id)
	return amm.QuoteExactIn(poolId, amount, zeroForOne, now).IsZero()
}

// sellSharesForCollateral sells the rest of a sale through the AMM. It swaps
// the part of the rest that merges the most pairs within the pool's price
// impact ceiling (rmath.MergeSwap, which plans the sales of r/gaze/router as
// well) and merges those pairs. The seller keeps the shares the plan does not
// use. Use only this trade's amounts, never the order escrow.
func sellSharesForCollateral(cur realm, marketId string, sellYes bool, amount *uint256.Uint,
	to address) *uint256.Uint {
	feeId := FeeIdOf(marketId)
	poolId := pamm.EnsurePool(cross(cur), marketId, feeId)
	m := pamm.GetMarket(marketId)
	inId, outId := m.Id, m.NoId
	if !sellYes {
		inId, outId = m.NoId, m.Id
	}
	zeroForOne := inId < outId
	r0, r1 := amm.Reserves(poolId)
	fee := amm.CurrentFeeBps(poolId, nowUnix())
	if r0.IsZero() || r1.IsZero() || fee >= math.BPS {
		errors.Fail(errors.Liquidity, "insufficient liquidity for a sale")
	}
	swapIn, pairs := rmath.MergeSwap(amount, r0, r1, zeroForOne, m.Id < m.NoId, fee,
		amm.PriceImpactCeilingBps(poolId))
	if pairs.IsZero() {
		// Leave shares that merge no pair with the seller. The caller checks
		// the combined book and AMM proceeds against the minimum output.
		return zero()
	}
	seller := callerAddr()
	swapOut := amm.SwapExactIn(cross(cur), seller, poolId, math.ToInt64(swapIn), math.ToInt64(pairs),
		zeroForOne, thisAddr())
	// Pull only as many additional shares as can be paired, leaving any
	// excess on the seller's account. Return excess swap output as well.
	shares.Move(cross(cur), seller, thisAddr(), inId, pairs)
	_, collateral := pamm.Merge(cross(cur), marketId, math.ToInt64(pairs), to)
	if swapOut.Gt(pairs) {
		shares.Move(cross(cur), thisAddr(), seller, outId, math.Sub(swapOut, pairs))
	}
	return collateral
}

// pammAddr returns the address of the collateral market realm.
func pammAddr() address {
	return chain.PackageAddress("gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm")
}

// fundPamm moves collateral into the market realm so that it can mint against it.
func fundPamm(cur realm, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	n := math.ToInt64(amount)
	if selfCoin() < n {
		errors.Fail(errors.Transfer, "order layer balance below the order size")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(thisAddr(), pammAddr(),
		chain.NewCoins(chain.NewCoin(Denom, n)))
	pamm.Credit(cross(cur), amount)
}

// swapWithCollateral buys shares with collateral by splitting inside the market
// realm and swapping the opposite leg, which is the AMM route of a buy. It
// spends collateral this realm holds, so only a paid entry point may call it.
func swapWithCollateral(cur realm, marketId string, buyYes bool, collateral *uint256.Uint,
	to address) *uint256.Uint {
	before := zero()
	id := pamm.GetMarket(marketId).NoId
	if buyYes {
		id = marketId
	}
	before = shares.BalanceOf(to, id)
	fundPamm(cur, collateral)
	if buyYes {
		pamm.BuyYes(cross(cur), marketId, math.ToInt64(collateral), 0, 0, FeeIdOf(marketId), to, 0)
	} else {
		pamm.BuyNo(cross(cur), marketId, math.ToInt64(collateral), 0, 0, FeeIdOf(marketId), to, 0)
	}
	after := shares.BalanceOf(to, id)
	if after.Lte(before) {
		return zero()
	}
	return math.Sub(after, before)
}
