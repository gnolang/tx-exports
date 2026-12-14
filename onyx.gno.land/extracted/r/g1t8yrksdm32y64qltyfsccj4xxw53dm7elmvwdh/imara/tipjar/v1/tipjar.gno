package tipjar

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1"
)

const MaxLifetimeBlocks int64 = 22600

type order struct {
	request payments.Request
	paid bool
	cancelled bool
	receipt payments.Receipt
}

var orders avl.Tree
var nextID uint64 = 1
var owner address
var totalReceived uint64

func init(cur realm) { owner = cur.Previous().Address() }

func Merchant() address { return chain.PackageAddress(RealmPath) }

func Owner() address { return owner }
func NextID() uint64 { return nextID }
func TotalReceived() uint64 { return totalReceived }

func noNative() {
	if len(unsafe.OriginSend()) != 0 { panic(ErrNativeSend) }
}

func requireOwner(cur realm) {
	noNative()
	if cur.Previous().Address() != owner { panic(ErrUnauthorized) }
}

func key(id uint64) string { return strconv.FormatUint(id, 10) }

func CreateRequest(cur realm, amount uint64, memo string, expiresAt int64, payee address) uint64 {
	requireOwner(cur)
	height := runtime.ChainHeight()
	if expiresAt <= height || expiresAt-height > MaxLifetimeBlocks || nextID == 1<<64-1 {
		panic(ErrLimit)
	}
	request, code := payments.NewRequest(amount, memo, expiresAt, payee)
	if code != "" { panic(code) }
	id := nextID
	nextID++
	orders.Set(key(id), order{request: request})
	chain.Emit("tipjar_request", "id", key(id), "payee", string(payee),
		"amount", key(amount), "memo", memo, "expires_at", strconv.FormatInt(expiresAt, 10))
	return id
}

func Cancel(cur realm, id uint64) {
	requireOwner(cur)
	entry := mustOrder(id)
	if entry.paid { panic(ErrPaid) }
	if entry.cancelled { panic(ErrCancelled) }
	entry.cancelled = true
	orders.Set(key(id), entry)
	chain.Emit("tipjar_cancel", "id", key(id))
}

func Checkout(cur realm, id uint64) {
	noNative()
	entry := mustOrder(id)
	if entry.paid { panic(ErrPaid) }
	if entry.cancelled { panic(ErrCancelled) }
	if totalReceived > payments.MaxAmount-entry.request.Amount() { panic(ErrLimit) }
	token := grc20reg.Get(payments.IMDTokenKey)
	if token == nil { panic(ErrToken) }
	receipt, code := payments.Checkout(0, cur, entry.request, token)
	if code != "" { panic(code) }
	// The canonical concrete token has no external callbacks. All rejecting
	// checks precede settlement; only local receipt bookkeeping follows it.
	entry.paid, entry.receipt = true, receipt
	orders.Set(key(id), entry)
	totalReceived += receipt.Amount()
	chain.Emit("tipjar_checkout", "id", key(id), "payer", string(receipt.Payer()),
		"payee", string(receipt.Payee()), "amount", key(receipt.Amount()),
		"height", strconv.FormatInt(receipt.Height(), 10))
}

func mustOrder(id uint64) order {
	value := orders.Get(key(id))
	if value == nil { panic(ErrMissing) }
	return value.(order)
}

func GetRequest(id uint64) (payments.Request, bool) {
	value := orders.Get(key(id))
	if value == nil { return payments.Request{}, false }
	return value.(order).request, true
}

func GetReceipt(id uint64) (payments.Receipt, bool) {
	value := orders.Get(key(id))
	if value == nil || !value.(order).paid { return payments.Receipt{}, false }
	return value.(order).receipt, true
}

func Status(id uint64) string {
	value := orders.Get(key(id))
	if value == nil { return "missing" }
	entry := value.(order)
	if entry.paid { return "paid" }
	if entry.cancelled { return "cancelled" }
	if entry.request.ValidateAt(runtime.ChainHeight()) != "" { return "expired" }
	return "open"
}
