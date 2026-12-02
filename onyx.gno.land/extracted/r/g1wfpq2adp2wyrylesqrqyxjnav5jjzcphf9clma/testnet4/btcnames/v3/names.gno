// Package btcnames lets you claim a name on Gno.land by paying for it in bitcoin.
//
// It is an example of integrating btcpay: this realm never touches a Bitcoin transaction. It
// opens a btcpay invoice for each claim and treats the name as yours once btcpay says the
// invoice is paid, with no second step. Everything Bitcoin-specific lives in btcpay.
package btcnames

import (
	"errors"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v3"
)

const (
	PayTo         = "tb1qmzn5kq06s7d0kzjsecnctwfarnh343ptqy99mg" // receives the payments
	Price         = 2_000                                        // sats per name
	Confirmations = 1
)

var (
	ErrName    = errors.New("btcnames: a name is 3 to 20 characters: a-z, 0-9 and _")
	ErrTaken   = errors.New("btcnames: that name is taken")
	ErrPending = errors.New("btcnames: someone is paying for that name; try again after their invoice expires")
)

// Claim is a name and the invoice that pays for it.
type Claim struct {
	Name    string
	Owner   address
	Invoice uint64 // btcpay invoice id
}

var (
	claims = avl.NewTree() // name -> *Claim
	payTo  = PayTo         // tests swap in a mainnet address
	price  = uint64(Price)
)

// Register asks for name and returns the btcpay invoice to pay. The name is yours once it is paid.
func Register(cur realm, name string) uint64 {
	if !valid(name) {
		panic(ErrName)
	}
	if v := claims.Get(name); v != nil {
		c := v.(*Claim)
		if btcpay.IsPaid(c.Invoice) {
			panic(ErrTaken)
		}
		if btcpay.Status(c.Invoice) == "open" {
			panic(ErrPending)
		}
	}
	owner := cur.Previous().Address()
	id := btcpay.Open(cross(cur), payTo, price, "name "+name, Confirmations) // this realm is the merchant
	claims.Set(name, &Claim{Name: name, Owner: owner, Invoice: id})
	return id
}

// Owner returns who owns name, if its invoice was paid.
func Owner(name string) (address, bool) {
	v := claims.Get(name)
	if v == nil {
		return "", false
	}
	c := v.(*Claim)
	if !btcpay.IsPaid(c.Invoice) {
		return "", false
	}
	return c.Owner, true
}

func valid(name string) bool {
	if len(name) < 3 || len(name) > 20 {
		return false
	}
	for _, r := range name {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_') {
			return false
		}
	}
	return true
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Bitcoin names\n\n")
	b.WriteString("Claim a name on Gno.land and pay for it in bitcoin, from any wallet. This realm is an example " +
		"[btcpay](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v3") + ") integration: it opens an invoice per claim and asks " +
		"`btcpay.IsPaid`. It never parses a Bitcoin transaction itself.\n\n")
	b.WriteString("> [!NOTE] How\n> 1. Register a name below (3 to 20 characters: a-z, 0-9, _).\n" +
		"> 2. Open the invoice it returns and pay the exact amount, about " + u64(Price) + " sats, within 12 blocks.\n" +
		"> 3. After " + u64(Confirmations) + " confirmation the name is yours. Nothing else to call.\n\n")
	b.WriteString("<gno-form exec=\"Register\">\n<gno-input name=\"name\" placeholder=\"Name to claim, for example satoshi\" />\n</gno-form>\n\n")

	owned, waiting := "", ""
	claims.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Claim)
		inv := "[invoice #" + u64(c.Invoice) + "](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v3") + ":" + u64(c.Invoice) + ")"
		switch btcpay.Status(c.Invoice) {
		case "paid":
			owned += "| **" + c.Name + "** | `" + short(c.Owner.String()) + "` | " + inv + " |\n"
		case "open":
			waiting += "| " + c.Name + " | `" + short(c.Owner.String()) + "` | " + inv + " · [pay](https://vubui6667.github.io/realm-tap/#/pay/" + u64(c.Invoice) + ") |\n"
		}
		return false
	})
	b.WriteString("## Names\n\n")
	if owned == "" {
		b.WriteString("_No names paid for yet._\n\n")
	} else {
		b.WriteString("| Name | Owner | Paid by |\n|---|---|---|\n" + owned + "\n")
	}
	if waiting != "" {
		b.WriteString("## Waiting for payment\n\n| Name | Claimed by | Invoice |\n|---|---|---|\n" + waiting)
	}
	return b.String()
}

func link(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

func short(a string) string { return a[:6] + "…" + a[len(a)-4:] }

func u64(v uint64) string {
	if v == 0 {
		return "0"
	}
	var b [20]byte
	i := len(b)
	for v > 0 {
		i--
		b[i] = byte('0' + v%10)
		v /= 10
	}
	return string(b[i:])
}
