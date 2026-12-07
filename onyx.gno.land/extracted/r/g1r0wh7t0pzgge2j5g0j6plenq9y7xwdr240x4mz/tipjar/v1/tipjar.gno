// Package tipjar (v1) is a tiny tip jar used to demo RealmRelay.
// Users tip GNOT and can withdraw their own balance. When v2 ships, the
// admin deprecates v1 and users move their balance across with one call
// on v2 (MigrateFrom).
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/relay"
)

const admin address = "g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz"

var (
	lc            = relay.New(admin)
	balances      = map[address]int64{}
	total         int64
	tippers       int
	migratedUsers int
	migratedTotal int64
)

// Deposit tips the ugnot sent with this call. Closed once deprecated.
func Deposit(cur realm) {
	lc.AssertActive()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("tipjar: deposit must be a direct user call")
	}
	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt <= 0 {
		panic("tipjar: send some ugnot with the call")
	}
	who := caller.Address()
	if balances[who] == 0 {
		tippers++
	}
	balances[who] += amt
	total += amt
	chain.Emit("Deposit", "user", who.String(), "amount", strconv.FormatInt(amt, 10))
}

// Withdraw sends amount ugnot of the caller's balance back. Always open,
// even after deprecation, so nobody is ever locked in.
func Withdraw(cur realm, amount int64) {
	who := cur.Previous().Address()
	if amount <= 0 || amount > balances[who] {
		panic("tipjar: invalid amount")
	}
	debit(who, amount)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.Coins{{"ugnot", amount}})
	chain.Emit("Withdraw", "user", who.String(), "amount", strconv.FormatInt(amount, 10))
}

// Deprecate points this version at its successor. Admin only, once.
func Deprecate(cur realm, successor, note string) {
	lc.Deprecate(cur.Previous().Address(), successor, note)
	chain.Emit("Deprecated", "successor", successor)
}

// ReleaseForMigration is called by the successor realm (and only by it)
// when user asks to migrate. It sends user's whole balance to the
// successor's address and returns the amount for the successor to credit.
func ReleaseForMigration(cur realm, user address) int64 {
	lc.AssertSuccessor(cur.Previous().PkgPath())
	amt := balances[user]
	if amt == 0 {
		panic("tipjar: nothing to migrate for " + user.String())
	}
	debit(user, amt) // update state before moving coins
	migratedUsers++
	migratedTotal += amt
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", amt}})
	chain.Emit("Migrated", "user", user.String(), "amount", strconv.FormatInt(amt, 10), "to", lc.Successor())
	return amt
}

// BalanceOf returns a user's tip balance in ugnot.
func BalanceOf(user address) int64 { return balances[user] }

func IsDeprecated() bool { return lc.IsDeprecated() }
func Successor() string  { return lc.Successor() }

func debit(who address, amt int64) {
	balances[who] -= amt
	total -= amt
	if balances[who] == 0 {
		delete(balances, who)
		tippers--
	}
}

func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		who := address(strings.TrimPrefix(path, "balance/"))
		return "Balance of " + who.String() + ": **" + gnot(balances[who]) + "**"
	}
	out := lc.Banner()
	out += "# Tip Jar v1\n\n"
	out += "| | |\n|---|---|\n"
	out += "| Tips held | " + gnot(total) + " |\n"
	out += "| Tippers | " + strconv.Itoa(tippers) + " |\n"
	out += "| Migrated to next version | " + strconv.Itoa(migratedUsers) + " users, " + gnot(migratedTotal) + " |\n\n"
	if !lc.IsDeprecated() {
		out += "Tip by calling `Deposit` with some ugnot attached.\n\n"
	}
	out += "Check a balance: `:balance/<your g1 address>`\n"
	return out
}

// gnot formats ugnot as GNOT, e.g. 1500000 -> "1.5 GNOT".
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strings.TrimRight(strconv.FormatInt(frac+1000000, 10)[1:], "0")
	return whole + "." + f + " GNOT"
}
