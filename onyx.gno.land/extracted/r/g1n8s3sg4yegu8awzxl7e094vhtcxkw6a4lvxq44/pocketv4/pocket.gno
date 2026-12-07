// Package pocket is pocket money for bots: an owner funds several spenders (bots, agents or people), each with its own
// allowance and its own daily limit, and a shared list of shops they may pay. It is a second, independent realm built on
// gno.land/p/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/spendpolicy, to show the policy is a package any realm can import: there are no holds here, an order
// the policy would hold is simply answered "ask the owner", and nothing is queued.
//
// Banker discipline as in bartab: a RealmSend banker exists only inside pay(), never stored or passed.
package pocketv4

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	sp "gno.land/p/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/spendpolicyv4"
)

const (
	denom       = "ugnot"
	maxSpenders = 50
	maxShops    = 20
)

type Allowance struct {
	Owner   address
	Spender address
	Policy  sp.Policy // per-payment and daily limits; Payees = the shared shops (copied in on every check)
	State   sp.State
	Spent   int64
	Asked   int // orders answered "ask the owner"
	Refused int
}

var (
	shops      = map[address][]sp.Payee{} // each owner's shop list, shared by that owner's spenders
	allowances []*Allowance
	holdSecs   = int64(3600) // a new shop waits an hour before spenders can pay it
)

func now() int64 { return time.Now().Unix() }


func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// Give funds a new allowance for spender with the ugnot sent along, and returns its id.
func Give(cur realm, spender address, perPayment, dailyCap int64) int {
	owner := cur.Previous().Address()
	if !cur.Previous().IsUserCall() {
		panic("call this directly with gnokey maketx call")
	}
	amount := unsafe.OriginSend().AmountOf(denom)
	if amount <= 0 {
		panic("send ugnot to fund the allowance")
	}
	if !spender.IsValid() || spender == owner {
		panic("invalid spender")
	}
	if len(allowances) >= maxSpenders {
		panic("too many spenders")
	}
	p := sp.Policy{PerPayment: perPayment, DailyCap: dailyCap, PayeeHoldSecs: holdSecs}
	if e := sp.Validate(p); e != "" {
		panic(e)
	}
	allowances = append(allowances, &Allowance{Owner: owner, Spender: spender, Policy: p, State: sp.State{Balance: amount}})
	return len(allowances)
}

// AddShop adds a shop every one of the caller's spenders may pay, usable after the hold.
func AddShop(cur realm, name string, addr address) {
	owner := cur.Previous().Address()
	if e := sp.ValidName(name); e != "" {
		panic(e)
	}
	list := shops[owner]
	if !addr.IsValid() || len(list) >= maxShops {
		panic("invalid shop")
	}
	for _, s := range list {
		if s.Addr == addr || s.Name == name {
			panic("shop already listed")
		}
	}
	shops[owner] = append(list, sp.Payee{Name: name, Addr: addr, UsableAt: now() + holdSecs})
}

// Stop freezes one spender's allowance. Only the allowance's owner can.
func Stop(cur realm, id int) {
	a := get(id)
	if cur.Previous().Address() != a.Owner {
		panic("only the owner can do this")
	}
	a.State.Frozen = true
}

func get(id int) *Allowance {
	if id < 1 || id > len(allowances) {
		panic("no such allowance")
	}
	return allowances[id-1]
}

// Spend pays a shop from the caller's allowance. Returns "paid", "ask the owner: <reason>" or "refused: <reason>".
func Spend(cur realm, id int, shop address, amount int64) string {
	a := get(id)
	if cur.Previous().Address() != a.Spender {
		panic("only this allowance's spender can spend it")
	}
	a.Policy.Payees = shops[a.Owner] // the owner's shop list, with each shop's hold
	t := now()
	d := sp.Check(a.Policy, a.State, sp.Request{To: shop, Amount: amount, Now: t})
	switch d.Kind {
	case sp.Allow:
		a.State = sp.Record(a.State, amount, t)
		a.Spent += amount
		pay(cur, shop, amount)
		chain.Emit("Pocket", "allowance", strconv.Itoa(id), "decision", "paid", "amount", strconv.FormatInt(amount, 10))
		return "paid"
	case sp.Hold:
		a.Asked++
		chain.Emit("Pocket", "allowance", strconv.Itoa(id), "decision", "ask", "reason", d.Reason)
		return "ask the owner: " + d.Reason
	}
	a.Refused++
	chain.Emit("Pocket", "allowance", strconv.Itoa(id), "decision", "refused", "reason", d.Reason)
	return "refused: " + d.Reason
}

// Left returns what is left on an allowance today (the smaller of the balance and today's remaining limit).
func Left(id int) int64 {
	a := get(id)
	room := a.Policy.DailyCap - sp.SpentOn(a.State, now())
	if a.State.Balance < room {
		return a.State.Balance
	}
	return room
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Pocket money for bots\n\nOne owner, several spenders, each with its own limits, built on the spendpolicy package next to it.\n\n")
	b.WriteString("| # | spender | balance | per payment | per day | spent | asked | refused |\n|---|---|---|---|---|---|---|---|\n")
	for i, a := range allowances {
		state := ""
		if a.State.Frozen {
			state = " (stopped)"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + a.Spender.String() + "`" + state + " | " + strconv.FormatInt(a.State.Balance, 10) + " | " +
			strconv.FormatInt(a.Policy.PerPayment, 10) + " | " + strconv.FormatInt(a.Policy.DailyCap, 10) + " | " +
			strconv.FormatInt(a.Spent, 10) + " | " + strconv.Itoa(a.Asked) + " | " + strconv.Itoa(a.Refused) + " |\n")
	}
	return b.String()
}
