// Package tipjar (v2) is the upgraded tip jar. It adds a leaderboard and
// lets v1 users bring their balance across with one call: MigrateFrom.
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/relay"
	tipjarv1 "gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v1"
)

const (
	admin       address = "g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz"
	predecessor         = "gno.land/r/g1r0wh7t0pzgge2j5g0j6plenq9y7xwdr240x4mz/tipjar/v1"
)

var (
	lc            = relay.New(admin) // v2 can itself be deprecated for v3 later
	balances      = map[address]int64{}
	order         []address // tippers in first-seen order, for the leaderboard
	total         int64
	migratedIn    = map[address]int64{}
	migratedUsers int
	migratedTotal int64
)

// Deposit tips the ugnot sent with this call.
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
	credit(caller.Address(), amt)
	chain.Emit("Deposit", "user", caller.Address().String(), "amount", strconv.FormatInt(amt, 10))
}

// MigrateFrom moves the caller's whole v1 balance into v2. Opt-in: only
// the user can trigger it, for their own balance. v1 checks that we are
// its designated successor; we check that the coins really arrived.
func MigrateFrom(cur realm) int64 {
	lc.AssertActive()
	user := cur.Previous().Address()
	rb := banker.NewReadonlyBanker()
	before := rb.GetCoin(cur.Address(), "ugnot")

	amt := tipjarv1.ReleaseForMigration(cross(cur), user)

	if rb.GetCoin(cur.Address(), "ugnot")-before != amt {
		panic("tipjar: migration amount mismatch")
	}
	credit(user, amt)
	migratedIn[user] += amt
	migratedUsers++
	migratedTotal += amt
	chain.Emit("MigratedIn", "user", user.String(), "amount", strconv.FormatInt(amt, 10), "from", predecessor)
	return amt
}

// Withdraw sends amount ugnot of the caller's balance back. Always open.
func Withdraw(cur realm, amount int64) {
	who := cur.Previous().Address()
	if amount <= 0 || amount > balances[who] {
		panic("tipjar: invalid amount")
	}
	balances[who] -= amount
	total -= amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.Coins{{"ugnot", amount}})
	chain.Emit("Withdraw", "user", who.String(), "amount", strconv.FormatInt(amount, 10))
}

// Deprecate points v2 at a future v3. Admin only, once.
func Deprecate(cur realm, successor, note string) {
	lc.Deprecate(cur.Previous().Address(), successor, note)
	chain.Emit("Deprecated", "successor", successor)
}

func BalanceOf(user address) int64 { return balances[user] }

func credit(who address, amt int64) {
	if _, seen := balances[who]; !seen {
		order = append(order, who)
	}
	balances[who] += amt
	total += amt
}

func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		who := address(strings.TrimPrefix(path, "balance/"))
		return "Balance of " + who.String() + ": **" + gnot(balances[who]) + "**"
	}
	out := lc.Banner()
	out += "# Tip Jar v2\n\n"
	out += "Upgraded from [v1](" + relay.WebLink(predecessor) + ") with RealmRelay: " +
		strconv.Itoa(migratedUsers) + " users brought " + gnot(migratedTotal) + " across.\n\n"
	if !tipjarv1.IsDeprecated() {
		out += "_v1 has not been deprecated yet, so migration is not open._\n\n"
	}
	out += "Total tips: **" + gnot(total) + "**\n\n"
	out += "## Leaderboard\n\n"
	ranked := leaderboard()
	if len(ranked) == 0 {
		out += "No tips yet. Be the first: call `Deposit` with some ugnot.\n"
	} else {
		out += "| # | Tipper | Balance | |\n|---|---|---|---|\n"
		for i, who := range ranked {
			badge := ""
			if migratedIn[who] > 0 {
				badge = "moved from v1"
			}
			out += "| " + strconv.Itoa(i+1) + " | " + short(who) + " | " + gnot(balances[who]) + " | " + badge + " |\n"
		}
	}
	out += "\nCame from v1? Call `MigrateFrom` here to move your balance in one step.\n"
	return out
}

// leaderboard returns tippers with a positive balance, highest first.
func leaderboard() []address {
	var list []address
	for _, who := range order {
		if balances[who] > 0 {
			list = append(list, who)
		}
	}
	for i := 1; i < len(list); i++ { // insertion sort, lists are small
		for j := i; j > 0 && balances[list[j]] > balances[list[j-1]]; j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	return list
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strings.TrimRight(strconv.FormatInt(frac+1000000, 10)[1:], "0")
	return whole + "." + f + " GNOT"
}
