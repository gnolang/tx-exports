// Package opencaribe is the Gno.land escrow realm for OpenCaribe, the
// country-aware classifieds marketplace for Trinidad and Tobago and Venezuela
// (https://opencaribe.vercel.app).
//
// It implements phase P3 of ADR 0007 (docs/decisions/0007-gnot-settlement-phases.md):
// a buyer deposits GNOT for a listing into this realm instead of paying the
// seller directly. The buyer releases the deposit to the seller once the
// goods/services are received; the seller may cancel a funded order, which
// refunds the buyer; either party may flag a dispute, which locks the funds
// until the moderator (the deploying account, transferable) resolves it to
// the seller or back to the buyer.
//
// No fees are taken. The realm holds exactly the sum of funded/disputed
// order amounts, and every state transition emits an event.
package opencaribe

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

// Order statuses.
const (
	StatusFunded   = "funded"
	StatusReleased = "released"
	StatusRefunded = "refunded"
	StatusDisputed = "disputed"
)

// MaxListingIDLen bounds the on-chain listing identifier.
const MaxListingIDLen = 64

// Order is one escrowed marketplace order.
type Order struct {
	ID            uint64
	Buyer         address
	Seller        address
	AmountUgnot   int64
	ListingID     string
	Status        string
	CreatedHeight int64
}

var (
	// moderator resolves disputes. Bound to the deployer in init(), so there
	// is no post-deploy claim window; transferable via TransferModerator.
	moderator address

	orders     = avl.NewTree() // seqKey(id) -> *Order
	orderCount uint64
	// lockedUgnot is the sum of amounts in funded or disputed orders; it is
	// the realm's escrow liability and must never exceed its balance.
	lockedUgnot int64
)

func init() {
	initModeratorFromDeployment()
}

func initModeratorFromDeployment() {
	moderator = unsafe.OriginCaller()
}

// Moderator returns the current dispute-resolution moderator.
func Moderator() address { return moderator }

// OrderCount returns how many orders have ever been created.
func OrderCount() uint64 { return orderCount }

// LockedUgnot returns the total ugnot currently held in escrow.
func LockedUgnot() int64 { return lockedUgnot }

// TransferModerator hands dispute resolution to a new address (moderator only).
func TransferModerator(cur realm, next address) {
	mustModerator(cur)
	if !next.IsValid() {
		panic("invalid moderator address")
	}
	moderator = next
	chain.Emit("ModeratorTransferred", "moderator", next.String())
}

// CreateOrder escrows the GNOT sent with the call for listingID, payable to
// seller on release. amountUgnot must equal the ugnot actually sent, so a
// wallet/UI mismatch can never escrow a different amount than shown.
// Returns the new order id.
func CreateOrder(cur realm, seller address, listingID string, amountUgnot int64) uint64 {
	buyer := mustUserCaller(cur)
	if !seller.IsValid() {
		panic("invalid seller address")
	}
	if seller == buyer {
		panic("buyer and seller must differ")
	}
	if amountUgnot <= 0 {
		panic("amount must be positive")
	}
	if sent := sentUgnot(); sent != amountUgnot {
		panic("sent " + strconv.FormatInt(sent, 10) + "ugnot, expected " + strconv.FormatInt(amountUgnot, 10) + "ugnot")
	}
	validateListingID(listingID)

	orderCount++
	o := &Order{
		ID:            orderCount,
		Buyer:         buyer,
		Seller:        seller,
		AmountUgnot:   amountUgnot,
		ListingID:     listingID,
		Status:        StatusFunded,
		CreatedHeight: runtime.ChainHeight(),
	}
	orders.Set(seqKey(o.ID), o)
	lockedUgnot += amountUgnot
	chain.Emit("OrderCreated",
		"id", strconv.FormatUint(o.ID, 10),
		"buyer", buyer.String(),
		"seller", seller.String(),
		"listing_id", listingID,
		"amount_ugnot", strconv.FormatInt(amountUgnot, 10),
	)
	return o.ID
}

// Release pays a funded order's deposit to the seller (buyer only).
func Release(cur realm, id uint64) {
	buyer := mustUserCaller(cur)
	o := mustOrder(id)
	if o.Buyer != buyer {
		panic("only the buyer can release")
	}
	if o.Status != StatusFunded {
		panic("order is not funded: " + o.Status)
	}
	settle(cur, o, o.Seller, StatusReleased)
	chain.Emit("OrderReleased", "id", strconv.FormatUint(id, 10), "seller", o.Seller.String(),
		"amount_ugnot", strconv.FormatInt(o.AmountUgnot, 10))
}

// Cancel refunds a funded order to the buyer (seller only: the seller
// declining or being unable to fulfil). A buyer who wants out after funding
// flags a dispute instead, so escrow cannot be unilaterally unwound.
func Cancel(cur realm, id uint64) {
	seller := mustUserCaller(cur)
	o := mustOrder(id)
	if o.Seller != seller {
		panic("only the seller can cancel")
	}
	if o.Status != StatusFunded {
		panic("order is not funded: " + o.Status)
	}
	settle(cur, o, o.Buyer, StatusRefunded)
	chain.Emit("OrderRefunded", "id", strconv.FormatUint(id, 10), "buyer", o.Buyer.String(),
		"amount_ugnot", strconv.FormatInt(o.AmountUgnot, 10))
}

// Dispute flags a funded order as disputed (buyer or seller). Funds stay
// locked: Release and Cancel no longer apply until the moderator resolves.
func Dispute(cur realm, id uint64) {
	caller := mustUserCaller(cur)
	o := mustOrder(id)
	if caller != o.Buyer && caller != o.Seller {
		panic("only the buyer or seller can dispute")
	}
	if o.Status != StatusFunded {
		panic("order is not funded: " + o.Status)
	}
	o.Status = StatusDisputed
	chain.Emit("OrderDisputed", "id", strconv.FormatUint(id, 10), "by", caller.String())
}

// ResolveDispute settles a disputed order (moderator only): to the seller
// when releaseToSeller is true, otherwise refunded to the buyer.
func ResolveDispute(cur realm, id uint64, releaseToSeller bool) {
	mustModerator(cur)
	o := mustOrder(id)
	if o.Status != StatusDisputed {
		panic("order is not disputed: " + o.Status)
	}
	if releaseToSeller {
		settle(cur, o, o.Seller, StatusReleased)
	} else {
		settle(cur, o, o.Buyer, StatusRefunded)
	}
	chain.Emit("DisputeResolved", "id", strconv.FormatUint(id, 10),
		"release_to_seller", strconv.FormatBool(releaseToSeller),
		"amount_ugnot", strconv.FormatInt(o.AmountUgnot, 10))
}

// OrderInfo returns one order as "id,buyer,seller,amount_ugnot,listing_id,status,created_height".
func OrderInfo(id uint64) string {
	o := mustOrder(id)
	return strconv.FormatUint(o.ID, 10) + "," + o.Buyer.String() + "," + o.Seller.String() + "," +
		strconv.FormatInt(o.AmountUgnot, 10) + "," + o.ListingID + "," + o.Status + "," +
		strconv.FormatInt(o.CreatedHeight, 10)
}

// Render serves the gnoweb explorer pages: "/" lists recent orders,
// "/order/<id>" shows one order.
func Render(path string) string {
	clean := strings.Trim(path, "/")
	if clean == "" {
		return renderHome()
	}
	if strings.HasPrefix(clean, "order/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(clean, "order/"), 10, 64)
		if err != nil || id == 0 || id > orderCount {
			return "# Not Found\n\nUnknown order.\n"
		}
		return renderOrder(mustOrder(id))
	}
	return "# Not Found\n\nUnknown path `" + clean + "`.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# OpenCaribe Escrow\n\n")
	b.WriteString("GNOT escrow for [OpenCaribe](https://opencaribe.vercel.app) marketplace orders (ADR 0007 phase P3). ")
	b.WriteString("A buyer deposits GNOT for a listing, releases it to the seller on receipt, ")
	b.WriteString("and either party can flag a dispute for moderator resolution.\n\n")
	b.WriteString("| Metric | Value |\n| --- | --- |\n")
	b.WriteString("| Orders | " + strconv.FormatUint(orderCount, 10) + " |\n")
	b.WriteString("| Locked in escrow | " + strconv.FormatInt(lockedUgnot, 10) + "ugnot |\n\n")
	if orderCount == 0 {
		b.WriteString("_No orders yet. Call `CreateOrder` with GNOT attached to escrow a purchase._\n")
		return b.String()
	}
	b.WriteString("## Recent orders\n\n")
	b.WriteString("| ID | Listing | Amount (ugnot) | Status |\n| --- | --- | --- | --- |\n")
	shown := 0
	orders.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*Order)
		b.WriteString("| " + strconv.FormatUint(o.ID, 10) + " | " + o.ListingID + " | " +
			strconv.FormatInt(o.AmountUgnot, 10) + " | " + o.Status + " |\n")
		shown++
		return shown >= 50
	})
	return b.String()
}

func renderOrder(o *Order) string {
	var b strings.Builder
	b.WriteString("# OpenCaribe Order " + strconv.FormatUint(o.ID, 10) + "\n\n")
	b.WriteString("| Field | Value |\n| --- | --- |\n")
	b.WriteString("| Listing | " + o.ListingID + " |\n")
	b.WriteString("| Buyer | " + o.Buyer.String() + " |\n")
	b.WriteString("| Seller | " + o.Seller.String() + " |\n")
	b.WriteString("| Amount | " + strconv.FormatInt(o.AmountUgnot, 10) + "ugnot |\n")
	b.WriteString("| Status | " + o.Status + " |\n")
	b.WriteString("| Created at height | " + strconv.FormatInt(o.CreatedHeight, 10) + " |\n")
	return b.String()
}

// settle marks the order final before paying out (checks-effects-interactions).
func settle(cur realm, o *Order, to address, status string) {
	o.Status = status
	lockedUgnot -= o.AmountUgnot
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, o.AmountUgnot)})
}

func mustUserCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("requires a direct user call")
	}
	return prev.Address()
}

func mustModerator(cur realm) {
	if mustUserCaller(cur) != moderator {
		panic("unauthorized: moderator only")
	}
}

func mustOrder(id uint64) *Order {
	if id == 0 || id > orderCount {
		panic("order not found: " + strconv.FormatUint(id, 10))
	}
	return orders.Get(seqKey(id)).(*Order)
}

func validateListingID(listingID string) {
	if len(listingID) == 0 || len(listingID) > MaxListingIDLen {
		panic("listing id must be 1.." + strconv.Itoa(MaxListingIDLen) + " characters")
	}
	for _, r := range listingID {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == '-' || r == '_' || r == '.' || r == ':'
		if !ok {
			panic("listing id may only contain letters, digits, - _ . :")
		}
	}
}

func sentUgnot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Amount == 0 {
			continue
		}
		if c.Denom != denom || c.Amount < 0 {
			panic("only " + denom + " is accepted")
		}
		total += c.Amount
	}
	return total
}

// seqKey is a sequence number in fixed-width decimal, so tree key order is id order.
func seqKey(n uint64) string {
	s := strconv.FormatUint(n, 10)
	return strings.Repeat("0", 20-len(s)) + s
}
