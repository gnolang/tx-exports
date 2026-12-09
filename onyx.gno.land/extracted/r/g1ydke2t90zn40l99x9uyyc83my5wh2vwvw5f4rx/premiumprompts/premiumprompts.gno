// Package premiumprompts is an example consumer of p/tollbooth/meter:
// authors sell premium prompts, buyers pay per unlock from a prepaid balance.
// It owns its own meter.Ledger, proving the package is reusable by any realm.
package premiumprompts

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1ydke2t90zn40l99x9uyyc83my5wh2vwvw5f4rx/meter"
)

const (
	denom     = "ugnot"
	maxTitle  = 80
	maxBody   = 2000
	maxPrice  = 1_000_000_000_000
	maxPrompt = 500
)

type Prompt struct {
	ID     int
	Author address
	Title  string
	Body   string
	Price  int64
	Sales  int64
}

var (
	ledger  *meter.Ledger
	prompts []*Prompt
	owned   = avl.NewTree() // buyer|id -> true
)

func init() {
	l, err := meter.New(0)
	if err != nil {
		panic(err)
	}
	ledger = l
}

func ownedKey(who address, id int) string { return string(who) + "|" + strconv.Itoa(id) }

func assertUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("premiumprompts: direct user call required")
	}
	return cur.Previous().Address()
}

// Deposit tops up the caller's prepaid balance with attached GNOT.
func Deposit(cur realm) {
	caller := assertUser(cur)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("premiumprompts: send exactly one coin type: ugnot")
	}
	if err := ledger.Deposit(caller, sent[0].Amount); err != nil {
		panic(err)
	}
}

// Withdraw returns balance (or author earnings) to the caller.
func Withdraw(cur realm, amt int64) {
	caller := cur.Previous().Address()
	if err := ledger.Withdraw(caller, amt); err != nil {
		panic(err)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denom, amt)))
}

// Publish lists a new prompt for sale.
func Publish(cur realm, title, body string, price int64) int {
	author := cur.Previous().Address()
	if len(title) == 0 || len(title) > maxTitle || len(body) == 0 || len(body) > maxBody {
		panic("premiumprompts: bad title/body length")
	}
	if price <= 0 || price > maxPrice || len(prompts) >= maxPrompt {
		panic("premiumprompts: bad price or catalog full")
	}
	id := len(prompts)
	prompts = append(prompts, &Prompt{ID: id, Author: author, Title: title, Body: body, Price: price})
	return id
}

// Buy unlocks prompt id for the caller, paying the author via the meter ledger.
func Buy(cur realm, id int) {
	buyer := cur.Previous().Address()
	p := get(id)
	if owned.Has(ownedKey(buyer, id)) {
		panic("premiumprompts: already unlocked")
	}
	callID := "pp-" + strconv.Itoa(id) + "-" + string(buyer)
	if _, err := ledger.Charge(buyer, buyer, p.Author, p.Price, callID, time.Now().Unix()); err != nil {
		panic(err)
	}
	owned.Set(ownedKey(buyer, id), true)
	p.Sales++
}

// Read returns the prompt body if the caller unlocked it (or authored it).
func Read(cur realm, id int) string {
	who := cur.Previous().Address()
	p := get(id)
	if p.Author != who && !owned.Has(ownedKey(who, id)) {
		panic("premiumprompts: locked, call Buy first")
	}
	return p.Body
}

func get(id int) *Prompt {
	if id < 0 || id >= len(prompts) {
		panic("premiumprompts: unknown prompt")
	}
	return prompts[id]
}

// BalanceOf returns the ledger balance of addr (ugnot).
func BalanceOf(addr address) int64 { return ledger.Balance(addr) }

// Render lists prompts (bodies stay locked).
func Render(path string) string {
	out := "# Premium Prompts\n\n*Example realm built on `p/tollbooth/meter`.*\n\n"
	if len(prompts) == 0 {
		return out + "_no prompts yet_\n"
	}
	out += "| id | title | author | price (ugnot) | sales |\n|---|---|---|---|---|\n"
	for _, p := range prompts {
		out += "| " + strconv.Itoa(p.ID) + " | " + p.Title + " | " + p.Author.String() + " | " +
			strconv.FormatInt(p.Price, 10) + " | " + strconv.FormatInt(p.Sales, 10) + " |\n"
	}
	return out
}
