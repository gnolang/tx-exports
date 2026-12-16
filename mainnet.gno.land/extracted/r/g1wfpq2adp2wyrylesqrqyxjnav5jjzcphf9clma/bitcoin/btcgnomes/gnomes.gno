// Package btcgnomes sells Sats Gnomes, GRC-721 collectibles on Gno.land paid for in bitcoin.
//
// It is an example of integrating btcpay. Mint opens a btcpay invoice; once btcpay says it is
// paid, anyone may call Claim (the relay bot calls ClaimPaid) and the gnome is minted to the
// buyer. Each gnome's look is drawn from the Bitcoin transaction that paid for it, so the art is
// as unique and as verifiable as the payment. This realm never parses a Bitcoin transaction.
package btcgnomes

import (
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay"
)

const (
	PayTo         = "bc1qhp43j3pz6y082nrnuq9t90lyv6c6lu5vjd5yux" // receives the payments
	Price         = 3_000                                        // sats per gnome
	Confirmations = 1
	MaxSupply     = 210 // gnomes ever
	maxOpen       = 50  // unpaid mints at once, so the collection can't be reserved away
)

var (
	ErrSoldOut   = errors.New("btcgnomes: all 210 gnomes are minted or being paid for")
	ErrPending   = errors.New("btcgnomes: you already have a gnome waiting for payment; pay it or wait for it to expire")
	ErrBusy      = errors.New("btcgnomes: too many gnomes are waiting for payment; try again later")
	ErrNoOrder   = errors.New("btcgnomes: no such mint")
	ErrNotPaid   = errors.New("btcgnomes: that mint is not paid yet")
	ErrNoGnome   = errors.New("btcgnomes: no such gnome")
	ErrNoCoins   = errors.New("btcgnomes: this call takes no coins")
)

// Order is one mint: the btcpay invoice that pays for it, who gets the gnome, and its token id
// once minted.
type Order struct {
	Invoice uint64
	Buyer   address
	Gnome   string // token id, "" until minted
	PaidTx  string // the Bitcoin transaction that paid; seeds the art
}

var (
	token  *grc721.Token
	ledger *grc721.PrivateLedger
	teller grc721.Teller

	orders  = avl.NewTree() // invoice id -> *Order
	waiting = avl.NewTree() // invoice id -> true, for mints not yet minted
	openBy  = avl.NewTree() // buyer -> invoice id of their latest mint
	gnomes  = avl.NewTree() // token id -> *Order
	minted  uint64

	payTo = PayTo // tests swap in a mainnet address
	price = uint64(Price)
)

// realBitcoin says whether this deployment sells for real bitcoin or for test coins.
func realBitcoin(addr string) bool { return strings.HasPrefix(addr, "bc1") }

// carried are the gnomes minted by this collection's first version (testnet4/btcgnomes, which
// drew simpler art), minted here again to the same owners for the same Bitcoin payments.
// They were paid for in test coins, so a collection sold for real bitcoin starts without them.
var carried = []Order{
	{Invoice: 3, Buyer: address("g1um5fs8rsj2lgrgjj66eg7fzhwm3pgszgqx60vv"), Gnome: "1", PaidTx: "4f72bfaa8ea249518a951c280cbc22dd06dfb04592cb5107c9bd81c90eeac65c"},
}

func init(cur realm) {
	token, ledger = grc721.NewToken("Sats Gnomes", "SATGNOME", 0, cur)
	teller = ledger.CallerTeller()
	if !realBitcoin(PayTo) {
		mintCarried()
	}
}

func mintCarried() {
	for i := range carried {
		o := carried[i]
		check(ledger.Mint(o.Buyer, grc721.TokenID(o.Gnome)))
		minted++
		orders.Set(key(o.Invoice), &o)
		gnomes.Set(o.Gnome, &o)
	}
}

// Mint asks for a gnome and returns the btcpay invoice to pay. Pay it within about 12 Bitcoin
// blocks; the gnome is yours once the payment confirms and Claim (or the relay bot) mints it.
func Mint(cur realm) uint64 {
	noCoins()
	buyer := cur.Previous().Address()
	settle(10) // mint what's paid, drop what expired, so the counts below are current
	if v := openBy.Get(buyer.String()); v != nil && waiting.Has(key(v.(uint64))) {
		panic(ErrPending)
	}
	if minted+uint64(waiting.Size()) >= MaxSupply {
		panic(ErrSoldOut)
	}
	if waiting.Size() >= maxOpen {
		panic(ErrBusy)
	}
	id := btcpay.Open(cross(cur), payTo, price, "Sats Gnome", Confirmations) // this realm is the merchant
	orders.Set(key(id), &Order{Invoice: id, Buyer: buyer})
	waiting.Set(key(id), true)
	openBy.Set(buyer.String(), id)
	return id
}

// Claim mints the gnome a paid invoice bought, to its buyer. Anyone may call it.
func Claim(cur realm, invoice uint64) string {
	noCoins()
	v := orders.Get(key(invoice))
	if v == nil {
		panic(ErrNoOrder)
	}
	o := v.(*Order)
	if o.Gnome != "" {
		return o.Gnome
	}
	if !btcpay.IsPaid(invoice) {
		panic(ErrNotPaid)
	}
	mint(o)
	return o.Gnome
}

// ClaimPaid mints every gnome whose invoice is paid (up to 20 per call) and forgets expired
// mints. Anyone may call it; the relay bot does. Returns how many were minted.
func ClaimPaid(cur realm) int {
	noCoins()
	return settle(20)
}

func settle(max int) int {
	paid, expired := []*Order{}, []string{}
	waiting.Iterate("", "", func(k string, _ any) bool {
		o := orders.Get(k).(*Order)
		switch btcpay.Status(o.Invoice) {
		case "paid":
			paid = append(paid, o)
		case "expired":
			expired = append(expired, k)
		}
		return len(paid) >= max
	})
	for _, k := range expired {
		waiting.Remove(k)
	}
	for _, o := range paid {
		mint(o)
	}
	return len(paid)
}

func mint(o *Order) {
	minted++
	tid := strconv.FormatUint(minted, 10)
	if err := ledger.Mint(o.Buyer, grc721.TokenID(tid)); err != nil {
		panic(err)
	}
	_, _, _, paidTx := btcpay.Terms(o.Invoice)
	o.Gnome, o.PaidTx = tid, paidTx
	gnomes.Set(tid, o)
	waiting.Remove(key(o.Invoice))
}

// GRC-721.

func Name() string   { return teller.GetName() }
func Symbol() string { return teller.GetSymbol() }

func TotalSupply() int64 { return teller.TotalSupply() }

func BalanceOf(owner address) int64 {
	n, err := teller.BalanceOf(owner)
	check(err)
	return n
}

func OwnerOf(tid string) address {
	a, err := teller.OwnerOf(grc721.TokenID(tid))
	check(err)
	return a
}

func GetApproved(tid string) address {
	a, err := teller.GetApproved(grc721.TokenID(tid))
	check(err)
	return a
}

func IsApprovedForAll(owner, operator address) bool { return teller.IsApprovedForAll(owner, operator) }

func Approve(cur realm, to address, tid string) {
	noCoins()
	check(teller.Approve(0, cur, to, grc721.TokenID(tid)))
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	noCoins()
	check(teller.SetApprovalForAll(0, cur, operator, approved))
}

func TransferFrom(cur realm, from, to address, tid string) {
	noCoins()
	check(teller.TransferFrom(0, cur, from, to, grc721.TokenID(tid)))
}

// Reading.

// Minted returns how many gnomes exist, and how many mints are waiting for payment.
func Minted() (minted_, waiting_ uint64) { return minted, uint64(waiting.Size()) }

// OrderOf returns the mint paid by invoice.
func OrderOf(invoice uint64) Order {
	v := orders.Get(key(invoice))
	if v == nil {
		panic(ErrNoOrder)
	}
	return *v.(*Order)
}

// GnomeSVG returns gnome tid's picture as SVG.
func GnomeSVG(tid string) string {
	v := gnomes.Get(tid)
	if v == nil {
		panic(ErrNoGnome)
	}
	return svg(tid, v.(*Order).PaidTx)
}

// GnomesJSON returns up to max gnomes, newest first, with owner, paying transaction and SVG.
func GnomesJSON(max int) string {
	if max <= 0 || max > 50 {
		max = 50
	}
	out := "["
	gnomes.ReverseIterate("", "", func(tid string, v any) bool {
		o := v.(*Order)
		owner, _ := teller.OwnerOf(grc721.TokenID(tid))
		if out != "[" {
			out += ","
		}
		out += `{"id":"` + tid + `","owner":"` + owner.String() + `","invoice":` + strconv.FormatUint(o.Invoice, 10) +
			`,"paid_tx":"` + o.PaidTx + `","svg":` + strconv.Quote(svg(tid, o.PaidTx)) + `}`
		max--
		return max == 0
	})
	return out + "]"
}

// ConfigJSON describes the collection for clients.
func ConfigJSON() string {
	return `{"name":"Sats Gnomes","symbol":"SATGNOME","pay_to":"` + payTo + `","price_sats":` + strconv.FormatUint(price, 10) +
		`,"max_supply":` + strconv.Itoa(MaxSupply) + `,"minted":` + strconv.FormatUint(minted, 10) +
		`,"waiting":` + strconv.Itoa(waiting.Size()) + `}`
}

func key(id uint64) string {
	var b [8]byte
	for i := 7; i >= 0; i-- {
		b[i] = byte(id)
		id >>= 8
	}
	return string(b[:])
}

func noCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}
