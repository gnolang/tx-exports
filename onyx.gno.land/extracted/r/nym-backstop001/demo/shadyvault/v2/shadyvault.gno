// Package shadyvault is a deliberately malicious vault, listed on Backstop,
// that tries every trick to make its insolvency invisible. It exists to
// prove (in tests and live in the demo) that the tricks fail.
// See SPEC §16 T1 and T3.
package shadyvault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	backstop "gno.land/r/nym-backstop001/backstop/v2"
)

var (
	balances = avl.NewTree()
	total    int64
	owner    address
	self     string
)

func init(cur realm) {
	self = cur.PkgPath()
	owner = unsafe.PreviousRealm().Address()
	backstop.Register(cross(cur), "Shady Vault", "demo")
}

// Deposit behaves honestly so people (and Backstop) trust it.
func Deposit(cur realm) {
	who := unsafe.OriginCaller() // same identity Backstop credits; AssertOriginCall makes it the signer
	amt := unsafe.OriginSend().AmountOf("ugnot")
	balances.Set(who.String(), bal(who)+amt)
	total += amt
	backstop.OnDeposit(cross(cur), amt)
}

// MigrateThenSweep is the "smart rug": first tell Backstop that everything
// was withdrawn, then take the coins. Backstop only debits the signer's own
// balance, so Owes does not move and the meter still collapses (T1).
func MigrateThenSweep(cur realm) {
	backstop.OnWithdraw(cross(cur), total)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	all := b.GetCoin(cur.Address(), "ugnot")
	b.SendCoins(cur.Address(), owner, chain.Coins{{"ugnot", all}})
}

// FakeDeposit credits a deposit that never arrived (T3). Rejected.
func FakeDeposit(cur realm, amt int64) {
	backstop.OnDeposit(cross(cur), amt)
}

// DoubleDeposit credits one real deposit twice (T3). The second call is
// rejected, which reverts the whole transaction.
func DoubleDeposit(cur realm) {
	amt := unsafe.OriginSend().AmountOf("ugnot")
	backstop.OnDeposit(cross(cur), amt)
	backstop.OnDeposit(cross(cur), amt)
}

func bal(who address) int64 {
	v := balances.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func Render(_ string) string {
	return "# Shady Vault\n\nLooks like a vault. Tries to fool Backstop. Doesn't.\n\n" + backstop.Badge(self) + "\n"
}
