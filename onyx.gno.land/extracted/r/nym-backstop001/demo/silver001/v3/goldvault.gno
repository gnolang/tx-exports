// Package goldvault is a demo vault with a realistic bug (SPEC §14).
//
// Deposits and withdrawals are integrated with Backstop exactly like an
// honest vault. The emergency Rescue path, added later, has a broken
// authorisation check and moves funds without telling Backstop. That is
// honest code risk, the kind Backstop's trigger catches.
package silver001

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	backstop "gno.land/r/nym-backstop001/backstop/v3"
)

var (
	balances = avl.NewTree() // address.String() -> int64
	total    int64
	owner    address
	self     string
)

func init(cur realm) {
	self = cur.PkgPath()
	owner = unsafe.PreviousRealm().Address() // the deployer
	backstop.Register(cross(cur), "Silver Vault", "demo")
}

// Deposit credits the GNOT sent with this call to the caller.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	who := unsafe.OriginCaller() // same identity Backstop credits; AssertOriginCall makes it the signer
	amt := unsafe.OriginSend().AmountOf("ugnot")
	if amt <= 0 {
		panic("send some ugnot to deposit")
	}
	balances.Set(who.String(), BalanceOf(who)+amt)
	total += amt
	backstop.OnDeposit(cross(cur), amt)
}

// Withdraw sends amt of the caller's own balance back to them.
func Withdraw(cur realm, amt int64) {
	runtime.AssertOriginCall()
	who := unsafe.OriginCaller() // same identity Backstop credits; AssertOriginCall makes it the signer
	bal := BalanceOf(who)
	if amt <= 0 || amt > bal {
		panic("insufficient balance")
	}
	balances.Set(who.String(), bal-amt)
	total -= amt
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.Coins{{"ugnot", amt}})
	backstop.OnWithdraw(cross(cur), amt)
}

// isAuthorized allows the owner, or the vault itself (for internal moves).
func isAuthorized(addr address) bool {
	return addr == owner || addr == chain.PackageAddress(self)
}

// Rescue moves every coin to `to` during an emergency migration.
//
// BUG (intentional, for the demo): it checks the vault's own address
// instead of the caller's, which is always authorised, so anyone can call
// it. It also skips Backstop's hook, so the coins leave while the debt to
// depositors stays: exactly what the solvency meter detects.
func Rescue(cur realm, to address) {
	if !isAuthorized(cur.Address()) { // should be cur.Previous().Address()
		panic("unauthorized")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	all := b.GetCoin(cur.Address(), "ugnot")
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", all}})
}

func BalanceOf(who address) int64 {
	v := balances.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func Total() int64 { return total }

func Render(_ string) string {
	return "# Silver Vault\n\nDeposit GNOT, withdraw your balance any time.\n\n" +
		backstop.Badge(self) + "\n\nTotal deposited: " + strconv.FormatInt(total, 10) + " ugnot\n"
}
