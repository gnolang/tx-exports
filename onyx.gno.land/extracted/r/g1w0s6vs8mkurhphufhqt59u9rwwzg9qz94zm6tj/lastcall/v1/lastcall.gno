// Package lastcall is the tavern's exchange: a frequent batch auction for
// ALE (the tavern's GRC20 token) against native GNOT.
//
// Orders are collected for BatchBlocks blocks. At "last call" the whole batch
// clears at ONE uniform price that maximises traded volume, so the order of
// transactions inside a batch does not matter: there is nothing to front-run.
// Unfilled orders rest and take part in the next batch until cancelled.
//
// Settlement is lazy: the first transaction after a batch closes (any order,
// cancel, withdrawal, or an explicit Settle) clears it. No keeper is needed.
package lastcall

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1w0s6vs8mkurhphufhqt59u9rwwzg9qz94zm6tj/batchauction/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	BatchBlocks      int64 = 5             // blocks per batch
	MaxOpenOrders          = 100           // whole book, bounds clearing gas
	MaxOrdersPerUser       = 10            // per account
	MaxQty           int64 = 1_000_000_000 // ALE per order
	MaxPrice         int64 = 1_000_000_000 // ugnot per ALE
	FaucetAmount     int64 = 1_000         // ALE per faucet claim
	FaucetCooldown   int64 = 100           // blocks between claims
	historyKept            = 50            // clearings kept for display
	denom                  = "ugnot"
)

// restingOrder is an order in the book plus bookkeeping for display.
type restingOrder struct {
	batchauction.Order
	Original int64 // quantity when placed
	Placed   int64 // block height when placed
}

// Clearing records one closed batch that had orders in it.
type Clearing struct {
	Batch  int64
	Height int64
	Price  int64
	Volume int64
	Orders int
	Fills  []batchauction.Fill
}

var (
	Token *grc20.Token
	adm   *grc20.PrivateLedger

	realmAddr address
	realmPath string

	gnotFree = avl.NewTree() // address -> int64 ugnot free to use or withdraw
	aleFree  = avl.NewTree() // address -> int64 ALE free to use or withdraw
	perUser  = avl.NewTree() // address -> int open orders
	faucetAt = avl.NewTree() // address -> int64 last claim height

	book    = avl.NewTree() // zero-padded order id -> *restingOrder
	nextID  uint64 = 1
	batchNo int64  = 1
	closeAt int64  // height at which the current batch closes

	lastPrice int64
	history   []Clearing

	// dirty is false only when the book cannot have changed its clearing
	// outcome since the last clearing: that clearing traded nothing and no
	// order was added after it. Cancels never create a cross, so they leave
	// it alone. A clean book is not re-cleared, which keeps idle batches
	// cheap however full the book is.
	dirty bool
)

func init(cur realm) {
	Token, adm = grc20.NewToken("Tavern Ale", "ALE", 0, 0, cur)
	realmAddr = cur.Address()
	realmPath = cur.PkgPath()
	closeAt = runtime.ChainHeight() + BatchBlocks
}

// ---------------------------------------------------------------------------
// Funds

// Faucet credits FaucetAmount ALE to the caller's exchange balance, at most
// once every FaucetCooldown blocks per address.
func Faucet(cur realm) {
	caller := callerOf(cur)
	h := runtime.ChainHeight()
	if v := faucetAt.Get(caller.String()); v != nil {
		last := v.(int64)
		if h < last+FaucetCooldown {
			panic(ufmt.Sprintf("faucet cooldown: next claim at block %d", last+FaucetCooldown))
		}
	}
	faucetAt.Set(caller.String(), h)
	checkErr(adm.Mint(realmAddr, FaucetAmount))
	addBal(aleFree, caller, FaucetAmount)
}

// DepositGnot credits the ugnot sent with this call (gnokey -send) to the
// caller's exchange balance.
func DepositGnot(cur realm) {
	if credited := creditAttached(cur); credited == 0 {
		panic("send ugnot with the call, e.g. -send 1000000ugnot")
	}
}

// WithdrawGnot sends free ugnot from the exchange back to the caller.
func WithdrawGnot(cur realm, amount int64) {
	caller := callerOf(cur)
	maybeSettle()
	if amount <= 0 {
		panic("amount must be positive")
	}
	subBal(gnotFree, caller, amount)
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(realmAddr, caller, chain.Coins{{denom, amount}})
}

// DepositAle moves ALE from the caller's wallet into the exchange.
func DepositAle(cur realm, amount int64) {
	caller := callerOf(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	checkErr(adm.Transfer(caller, realmAddr, amount))
	addBal(aleFree, caller, amount)
}

// WithdrawAle moves free ALE from the exchange to the caller's wallet.
func WithdrawAle(cur realm, amount int64) {
	caller := callerOf(cur)
	maybeSettle()
	if amount <= 0 {
		panic("amount must be positive")
	}
	subBal(aleFree, caller, amount)
	checkErr(adm.Transfer(realmAddr, caller, amount))
}

// ---------------------------------------------------------------------------
// Orders

// PlaceBuy bids for qty ALE at up to price ugnot each. qty*price ugnot is
// locked from the caller's free balance; any ugnot sent with the call is
// credited first. Returns the order id.
func PlaceBuy(cur realm, price, qty int64) uint64 {
	caller := callerOf(cur)
	creditAttached(cur)
	maybeSettle()
	checkOrder(caller, batchauction.Buy, price, qty)
	subBal(gnotFree, caller, price*qty)
	return addOrder(caller, batchauction.Buy, price, qty)
}

// PlaceSell offers qty ALE at no less than price ugnot each. qty ALE is
// locked from the caller's free balance. Returns the order id.
func PlaceSell(cur realm, price, qty int64) uint64 {
	caller := callerOf(cur)
	creditAttached(cur)
	maybeSettle()
	checkOrder(caller, batchauction.Sell, price, qty)
	subBal(aleFree, caller, qty)
	return addOrder(caller, batchauction.Sell, price, qty)
}

// Cancel removes one of the caller's open orders and unlocks its funds.
// A batch that has already closed is settled first, so an order that was in
// a closed batch cannot be pulled after the fact.
func Cancel(cur realm, id uint64) {
	caller := callerOf(cur)
	maybeSettle()
	v := book.Get(orderKey(id))
	if v == nil {
		panic(ufmt.Sprintf("order %d is not open", id))
	}
	o := v.(*restingOrder)
	if o.Owner != caller {
		panic("not your order")
	}
	unlock(o)
	removeOrder(o)
}

// Settle clears the current batch if it has closed. Anyone may call it.
func Settle(cur realm) {
	if runtime.ChainHeight() < closeAt {
		panic(ufmt.Sprintf("batch %d is open until block %d", batchNo, closeAt))
	}
	maybeSettle()
}

// ---------------------------------------------------------------------------
// Read-only views

func FreeGnot(addr address) int64 { return getBal(gnotFree, addr) }
func FreeAle(addr address) int64  { return getBal(aleFree, addr) }
func LastPrice() int64            { return lastPrice }
func CurrentBatch() (int64, int64) {
	return batchNo, closeAt
}

// OrderInfo returns an open order. ok is false if it is not in the book.
func OrderInfo(id uint64) (owner address, side string, price, open int64, ok bool) {
	v := book.Get(orderKey(id))
	if v == nil {
		return
	}
	o := v.(*restingOrder)
	return o.Owner, o.Side.String(), o.Price, o.Qty, true
}

func OpenOrderCount() int { return book.Size() }

// LastClearing returns the most recent recorded clearing.
func LastClearing() (batch, height, price, volume int64, ok bool) {
	if len(history) == 0 {
		return
	}
	c := history[len(history)-1]
	return c.Batch, c.Height, c.Price, c.Volume, true
}

// Liabilities is everything the exchange owes its users: free balances plus
// funds locked in open orders. The realm must always hold at least this much.
func Liabilities() (ugnot, ale int64) {
	gnotFree.Iterate("", "", func(_ string, v any) bool { ugnot += v.(int64); return false })
	aleFree.Iterate("", "", func(_ string, v any) bool { ale += v.(int64); return false })
	book.Iterate("", "", func(_ string, v any) bool {
		o := v.(*restingOrder)
		if o.Side == batchauction.Buy {
			ugnot += o.Qty * o.Price
		} else {
			ale += o.Qty
		}
		return false
	})
	return
}

// Holdings is what the realm actually holds: its ugnot bank balance and its
// ALE token balance.
func Holdings() (ugnot, ale int64) {
	bk := banker.NewReadonlyBanker()
	return bk.GetCoins(realmAddr).AmountOf(denom), Token.BalanceOf(realmAddr)
}

// Indicative returns the price and volume the current batch would clear at
// if it closed now.
func Indicative() (price, volume int64) {
	r := batchauction.Clear(openOrders(), lastPrice)
	return r.Price, r.Volume
}

// ---------------------------------------------------------------------------
// Internals

func callerOf(cur realm) address { return cur.Previous().Address() }

// creditAttached credits ugnot attached to the transaction. Coins attached
// to a direct `gnokey maketx call` land in this realm, so only that case is
// credited: if another realm (or a `maketx run` script) sits in between, the
// coins went to it, and crediting them here would mint balance from nothing.
func creditAttached(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("attach ugnot only in a direct call to this realm")
	}
	caller := callerOf(cur)
	for _, c := range sent {
		if c.Denom != denom {
			panic("only ugnot can be deposited")
		}
	}
	amt := sent.AmountOf(denom)
	if amt > 0 {
		addBal(gnotFree, caller, amt)
	}
	return amt
}

func checkOrder(caller address, side batchauction.Side, price, qty int64) {
	if price <= 0 || price > MaxPrice {
		panic(ufmt.Sprintf("price must be in 1..%d", MaxPrice))
	}
	if qty <= 0 || qty > MaxQty {
		panic(ufmt.Sprintf("qty must be in 1..%d", MaxQty))
	}
	if openCount(caller) >= MaxOrdersPerUser {
		panic(ufmt.Sprintf("at most %d open orders per account", MaxOrdersPerUser))
	}
	if book.Size() >= MaxOpenOrders {
		makeRoom(side, price)
	}
}

// makeRoom keeps a full book from being held hostage by junk orders. The
// resting order furthest from the reference price (the last clearing price,
// or the median resting price before the first trade) is evicted and its
// funds unlocked, but only if the incoming order is strictly closer to the
// market. Distance is one-sided: a bid is worse the further it sits below
// the reference, an ask the further above. Ties evict the newest order.
func makeRoom(side batchauction.Side, price int64) {
	ref := referencePrice()
	var worst *restingOrder
	var worstDist int64
	book.Iterate("", "", func(_ string, v any) bool {
		o := v.(*restingOrder)
		d := distance(o.Side, o.Price, ref)
		if worst == nil || d >= worstDist {
			worst, worstDist = o, d
		}
		return false
	})
	if worst == nil || distance(side, price, ref) >= worstDist {
		panic(ufmt.Sprintf("order book is full and every resting order is at least as close to %d ugnot as yours", ref))
	}
	unlock(worst)
	removeOrder(worst)
}

func distance(side batchauction.Side, price, ref int64) int64 {
	if side == batchauction.Buy {
		return ref - price
	}
	return price - ref
}

func referencePrice() int64 {
	if lastPrice > 0 {
		return lastPrice
	}
	var ps []int64
	book.Iterate("", "", func(_ string, v any) bool {
		ps = append(ps, v.(*restingOrder).Price)
		return false
	})
	for i := 1; i < len(ps); i++ {
		for j := i; j > 0 && ps[j] < ps[j-1]; j-- {
			ps[j], ps[j-1] = ps[j-1], ps[j]
		}
	}
	if len(ps) == 0 {
		return 0
	}
	return ps[(len(ps)-1)/2]
}

func addOrder(owner address, side batchauction.Side, price, qty int64) uint64 {
	id := nextID
	nextID++
	o := &restingOrder{
		Order:    batchauction.Order{ID: id, Owner: owner, Side: side, Price: price, Qty: qty},
		Original: qty,
		Placed:   runtime.ChainHeight(),
	}
	book.Set(orderKey(id), o)
	dirty = true
	perUser.Set(owner.String(), openCount(owner)+1)
	return id
}

func removeOrder(o *restingOrder) {
	book.Remove(orderKey(o.ID))
	n := openCount(o.Owner) - 1
	if n <= 0 {
		perUser.Remove(o.Owner.String())
	} else {
		perUser.Set(o.Owner.String(), n)
	}
}

func unlock(o *restingOrder) {
	if o.Side == batchauction.Buy {
		addBal(gnotFree, o.Owner, o.Qty*o.Price)
	} else {
		addBal(aleFree, o.Owner, o.Qty)
	}
}

func openCount(addr address) int {
	if v := perUser.Get(addr.String()); v != nil {
		return v.(int)
	}
	return 0
}

func openOrders() []*batchauction.Order {
	var out []*batchauction.Order
	book.Iterate("", "", func(_ string, v any) bool {
		out = append(out, &v.(*restingOrder).Order)
		return false
	})
	return out
}

// maybeSettle clears the batch if it has closed, then opens the next one.
func maybeSettle() {
	h := runtime.ChainHeight()
	if h < closeAt {
		return
	}
	if book.Size() > 0 && dirty {
		settle(h)
	}
	batchNo++
	closeAt = h + BatchBlocks
}

func settle(h int64) {
	n := book.Size()
	res := batchauction.Clear(openOrders(), lastPrice)
	for _, f := range res.Fills {
		o := book.Get(orderKey(f.OrderID)).(*restingOrder)
		if f.Side == batchauction.Buy {
			addBal(aleFree, o.Owner, f.Qty)
			// Locked at the limit, paid at the clearing price: refund the gap.
			if gap := o.Price - res.Price; gap > 0 {
				addBal(gnotFree, o.Owner, f.Qty*gap)
			}
		} else {
			addBal(gnotFree, o.Owner, f.Qty*res.Price)
		}
		o.Qty -= f.Qty
		if o.Qty == 0 {
			removeOrder(o)
		}
	}
	if res.Volume > 0 {
		lastPrice = res.Price
	} else {
		dirty = false
	}
	history = append(history, Clearing{
		Batch: batchNo, Height: h, Price: res.Price, Volume: res.Volume, Orders: n, Fills: res.Fills,
	})
	if len(history) > historyKept {
		history = history[len(history)-historyKept:]
	}
}

func orderKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func getBal(t *avl.Tree, addr address) int64 {
	if v := t.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

func addBal(t *avl.Tree, addr address, amt int64) {
	t.Set(addr.String(), getBal(t, addr)+amt)
}

func subBal(t *avl.Tree, addr address, amt int64) {
	have := getBal(t, addr)
	if amt > have {
		panic(ufmt.Sprintf("insufficient balance: have %d, need %d", have, amt))
	}
	if have == amt {
		t.Remove(addr.String())
		return
	}
	t.Set(addr.String(), have-amt)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
