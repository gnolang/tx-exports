// Package f5 is the Dungnome floor pack for F5, The Warden's Gate.
//
// It teaches caller identity: inside a crossing function the caller is
// cur.Previous(), not the transaction signer (unsafe.OriginCaller()) and not
// an address passed as an argument. The starter vault credits the signer;
// the player has to fix it.
package f5

import (
	"strconv"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Vault is what a solution implements. Deposit and Withdraw are crossing
// methods, so the vault sees who called it through its own cur. Withdraw
// reports failure with an error: a panic would abort the whole transaction.
type Vault interface {
	Deposit(cur realm, amount int)
	Withdraw(cur realm, amount int) error
	BalanceOf(who address) int
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run deposits and withdraws as this pack realm, then checks that the vault
// credited this realm, the actual caller.
func (trial) Run(cur realm, hero string, solution any) string {
	v, ok := solution.(Vault)
	if !ok {
		return "solution does not implement Vault"
	}
	me := cur.Address() // this pack realm is the caller of the vault
	s := floorkit.NewSeed(hero, "f5")
	put := 20 + s.Intn(50)
	before := v.BalanceOf(me)

	v.Deposit(cross(cur), put)
	if got := v.BalanceOf(me); got != before+put {
		return "the deposit was not credited to the caller (" + me.String() + "), balance is " + strconv.Itoa(got) +
			". The caller is cur.Previous(), not the transaction signer"
	}
	if err := v.Withdraw(cross(cur), before+put+1); err == nil {
		return "withdrawing more than the balance must return an error"
	}
	if got := v.BalanceOf(me); got != before+put {
		return "a refused withdraw must not change the balance"
	}
	if err := v.Withdraw(cross(cur), put); err != nil {
		return "a valid withdraw failed: " + err.Error()
	}
	if got := v.BalanceOf(me); got != before {
		return "after withdrawing, the balance is " + strconv.Itoa(got) + ", want " + strconv.Itoa(before)
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f5", Act: 3, Order: 1, XP: 150, Format: floorkit.FormatFix,
	Title:     "The Warden's Gate",
	Concept:   "Caller identity: cur.Previous(), not the transaction signer",
	Interface: "Vault",
	Lore:      "The warden keeps a ledger of every coin that passes the gate. Lately the coins land in the wrong pockets.",
	Lesson: "In a crossing function, `cur.Previous()` is whoever called you: a wallet, or another realm. " +
		"`unsafe.OriginCaller()` is only the account that signed the transaction, which may be several realms away. " +
		"A vault that credits the signer lets any realm in the middle move coins in someone else's name. " +
		"Never take identity from an address argument either.",
	Iface: "type Vault interface {\n\tDeposit(cur realm, amount int)\n\tWithdraw(cur realm, amount int) error\n\tBalanceOf(who address) int\n}",
	Starter: `package f5

import (
	"chain/runtime/unsafe"
	"errors"

	"gno.land/p/nt/avl/v0"
	"{{CORE}}"
)

// vault keeps one balance per caller.
type vault struct{ bal *avl.Tree }

func (v *vault) get(who string) int {
	x := v.bal.Get(who)
	if x == nil {
		return 0
	}
	return x.(int)
}

func (v *vault) BalanceOf(who address) int { return v.get(who.String()) }

// Deposit credits amount to whoever called it.
func (v *vault) Deposit(cur realm, amount int) {
	who := unsafe.OriginCaller().String()
	v.bal.Set(who, v.get(who)+amount)
}

// Withdraw takes amount from the caller's balance.
func (v *vault) Withdraw(cur realm, amount int) error {
	who := unsafe.OriginCaller().String()
	if v.get(who) < amount {
		return errors.New("insufficient balance")
	}
	v.bal.Set(who, v.get(who)-amount)
	return nil
}

var myVault = &vault{bal: avl.NewTree()}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f5", myVault)
}`,
	Hint: "Who is calling `Deposit`? Ask `cur`, not `unsafe`. Fix it in both methods.",
	Badge: []string{
		"x........x",
		"xbbbbbbbbx",
		"xb.b..b.bx",
		"xb.b..b.bx",
		"xb.bggb.bx",
		"xb.b..b.bx",
		"xb.b..b.bx",
		"xxxxxxxxxx",
	},
}
