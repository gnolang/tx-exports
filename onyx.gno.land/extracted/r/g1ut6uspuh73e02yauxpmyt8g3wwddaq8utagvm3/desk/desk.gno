// Realm desk is a small place to sell tokens of the groups in r/clubs for GNOT, at a price that the seller names. The tokens wait here; whoever pays gets them in
// the same transaction, and the coins go to the seller. There is no fee and nobody in charge.
package desk

import (
	"chain"
	"chain/runtime"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/nt/bptree/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/clubs"
)

const (
	Denom = "ugnot"

	unit = int64(1_000_000) // of the smallest units in one token

	MinPrice  = int64(1_000) // for one token
	MaxPrice  = int64(1_000_000_000_000)
	MinAmount = int64(10_000) // a hundredth of a token
	PageLimit = 100
)

type ask struct {
	id, club     int64
	seller       address
	left, price  int64 // price for one whole token, in ugnot
	made, height int64
}

var (
	self address
	asks = bptree.NewBPTreeN(8) // id -> *ask; those that are over stay
	book = bptree.NewBPTreeN(8) // group, price and id -> id, for those that are open
)

func init(cur realm) { self = cur.Address() }

// Ask offers amount of the caller's tokens of a group for price ugnot per whole token. First allow this realm to take them, with
// clubs.Approve(group, [Address], amount), best in the same transaction. Returns the number of the offer.
func Ask(cur realm, club, amount, price int64) int64 {
	if amount < MinAmount {
		panic("offer at least " + itoa(MinAmount) + " of the smallest units")
	}
	if price < MinPrice || price > MaxPrice {
		panic("the price of one token is " + itoa(MinPrice) + ".." + itoa(MaxPrice) + Denom)
	}
	mulDivUp(amount, price, unit) // so that all of it can be paid
	seller := cur.Previous().Address()
	clubs.TransferFrom(cross(cur), club, seller, self, amount)
	now := runtime.ChainHeight()
	a := &ask{id: Count(), club: club, seller: seller, left: amount, price: price, made: now, height: now}
	asks.Set(pad(a.id), a)
	book.Set(a.key(), a.id)
	chain.Emit("Asked", "id", itoa(a.id), "group", itoa(club), "seller", seller.String(), "amount", itoa(amount), "price", itoa(price))
	return a.id
}

// Take buys amount of the tokens of an offer. Attach exactly [Cost]. Direct wallet calls only.
func Take(cur realm, id, amount int64) {
	buyer, paid := coinio.Receive(0, cur, Denom)
	a := mustOpen(id)
	if amount <= 0 || amount > a.left {
		panic("there are " + itoa(a.left) + " left")
	}
	if left := a.left - amount; left > 0 && left < MinAmount {
		panic("take all of it, or leave at least " + itoa(MinAmount))
	}
	cost := mulDivUp(amount, a.price, unit)
	if paid != cost {
		panic("send exactly " + itoa(cost) + Denom)
	}
	if buyer == a.seller {
		panic("this is your own offer")
	}
	a.reduce(amount)
	clubs.Transfer(cross(cur), a.club, buyer, amount)
	coinio.Payout(0, cur, a.seller, Denom, cost)
	chain.Emit("Taken", "id", itoa(id), "group", itoa(a.club), "buyer", buyer.String(), "seller", a.seller.String(), "amount", itoa(amount), "paid", itoa(cost))
}

// Withdraw takes back what is left of the caller's offer.
func Withdraw(cur realm, id int64) {
	a := mustOpen(id)
	if cur.Previous().Address() != a.seller {
		panic("only the seller can take it back")
	}
	left := a.left
	a.reduce(left)
	clubs.Transfer(cross(cur), a.club, a.seller, left)
	chain.Emit("AskWithdrawn", "id", itoa(id), "group", itoa(a.club), "amount", itoa(left))
}

func (a *ask) reduce(by int64) {
	a.left -= by
	a.height = runtime.ChainHeight()
	if a.left == 0 {
		book.Remove(a.key())
	}
}

// --- views ---

// Address is what to allow in clubs.Approve.
func Address() address { return self }
func Count() int64     { return int64(asks.Size()) }

// Cost is what amount of the tokens of an offer costs, rounded up.
func Cost(id, amount int64) int64 { return mulDivUp(amount, mustOpen(id).price, unit) }

// Of returns at most limit open offers for the tokens of a group, the cheapest first, after skipping offset: one JSON object per line.
func Of(club int64, offset, limit int) string {
	if offset < 0 || limit < 1 || limit > PageLimit {
		panic("offset must not be negative and limit must be 1.." + strconv.Itoa(PageLimit))
	}
	var out []string
	from := pad(club) + " "
	book.Iterate(from, from+"~", func(_ string, v any) bool {
		if offset > 0 {
			offset--
			return false
		}
		out = append(out, mustOpen(v.(int64)).json())
		return len(out) == limit
	})
	return strings.Join(out, "\n")
}

func (a *ask) json() string {
	return `{"id":` + itoa(a.id) + `,"club":` + itoa(a.club) + `,"seller":"` + a.seller.String() + `","left":` + itoa(a.left) + `,"price":` + itoa(a.price) +
		`,"made":` + itoa(a.made) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

func Render(path string) string {
	return "# Desk\n\nTokens of groups, offered for GNOT.\n\n- open offers: " + strconv.Itoa(book.Size()) + "\n- offers ever: " + itoa(Count()) + "\n"
}

// --- internals ---

func (a *ask) key() string { return pad(a.club) + " " + pad(a.price) + pad(a.id) }

func mustOpen(id int64) *ask {
	if id < 0 || id >= Count() {
		panic("unknown offer")
	}
	a := asks.Get(pad(id)).(*ask)
	if a.left == 0 {
		panic("the offer is over")
	}
	return a
}

// mulDivUp returns a*b/c, rounded up, and refuses what does not fit.
func mulDivUp(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("out of range")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("this is too much")
	}
	q, r := bits.Div64(hi, lo, uint64(c))
	if r > 0 {
		q++
	}
	if q > 1<<62 {
		panic("this is too much")
	}
	return int64(q)
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
