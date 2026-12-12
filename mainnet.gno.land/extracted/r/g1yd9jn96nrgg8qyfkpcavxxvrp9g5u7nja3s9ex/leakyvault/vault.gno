// Package leakyvault is a deliberately buggy ugnot vault used to demo
// Assayer's logic-bug rules. Every bug is intentional and tagged with the
// rule that should catch it. Do NOT deploy this with real funds.
package leakyvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

var (
	admin    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5") // AS-S07: fixed admin, no way to rotate
	balances = avl.NewTree()                                       // caller -> int64
	players  = avl.NewTree()                                       // index -> address
)

// Deposit credits the caller with amount ugnot.
func Deposit(cur realm, amount int64) { // AS-S04: trusts the argument, never checks the coins actually sent
	caller := cur.Previous().Address()
	balances.Set(caller.String(), balanceOf(caller)+amount)
	players.Set(itoa(players.Size()), caller)
}

// Withdraw sends amount ugnot from the caller's balance to `to`.
func Withdraw(cur realm, to address, amount int64) { // AS-S09: `to` never validated
	caller := cur.Previous().Address()
	bal := balanceOf(caller)
	balances.Set(caller.String(), bal-amount) // AS-S03: no `amount <= bal` check, balance goes negative

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", amount}})
}

// Sweep moves every coin the vault holds to `to`.
func Sweep(cur realm, to address) { // AS-S01: anyone can drain the vault
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, b.GetCoins(cur.Address()))
}

// UpdateFee is meant to be admin-only.
func UpdateFee(cur realm, fee int64) { // AS-S06: privileged-looking name, no caller check
	feeBps = fee
}

var feeBps int64 = 30

// Lottery picks a "random" depositor.
func Lottery() address {
	n := players.Size()
	if n == 0 {
		return address("")
	}
	idx := int(runtime.ChainHeight() % int64(n)) // AS-S05: block height is predictable
	v := players.Get(itoa(idx))
	return v.(address) // AS-S08: unchecked type assertion
}

func balanceOf(a address) int64 {
	v := balances.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func itoa(n int) string {
	s := ""
	if n == 0 {
		return "0"
	}
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}

// Render shows the admin and the fee.
func Render(_ string) string {
	return "# Leaky vault\n\nadmin: " + admin.String() + "\n"
}
