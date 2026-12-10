// Package abbench is a TEST ONLY realm for T-40 (NFR-01): the same share
// ledger withdraw, once plain and once under Shield.Guard with 3
// invariants (vault-solvency, vault-backing, ledger-sum), 1 meter and 1
// registry subscription. It holds no coins; "assets" is a counter. Gas is
// compared with gnokey -simulate only on Withdraw vs WithdrawGuarded.
package abbench

import (
	"strconv"

	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody"
	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody/packs/vault"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/registry"
)

type ledger struct {
	shares *avl.Tree // address -> int64
	total  int64
	assets int64
}

var (
	plain   = newLedger()
	guarded = newLedger()

	shield = antibody.New(antibody.Options{
		Owner:    address("g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e"),
		Guardian: address("g15mhgzjaaru5tl8eqquvyn2984nmrjekzaxxw9r"),
		Name:     "abbench",
	})
	pack = vault.Register(shield, vault.Config{
		Assets:         func() int64 { return guarded.assets },
		TotalShares:    func() int64 { return guarded.total },
		Liabilities:    func() int64 { return guarded.total },
		WithdrawWindow: 100,
		WithdrawLimit:  1 << 50,
	})
)

func newLedger() *ledger { return &ledger{shares: avl.NewTree()} }

func init() {
	shield.Invariant("ledger-sum", func() bool { return guarded.total >= 0 && guarded.assets >= 0 })
	shield.Subscribe("antibody", registry.IsBlocked, 1)
}

func (l *ledger) deposit(who address, amt int64) {
	l.shares.Set(who.String(), l.balance(who)+amt)
	l.total += amt
	l.assets += amt
}

func (l *ledger) withdraw(who address, amt int64) {
	bal := l.balance(who)
	if amt <= 0 || amt > bal {
		panic("abbench: bad amount " + strconv.FormatInt(amt, 10))
	}
	l.shares.Set(who.String(), bal-amt)
	l.total -= amt
	l.assets -= amt
}

func (l *ledger) balance(who address) int64 {
	if v := l.shares.Get(who.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// Deposit credits the caller in both ledgers (setup, not measured).
func Deposit(cur realm, amt int64) {
	who := cur.Previous().Address()
	plain.deposit(who, amt)
	guarded.deposit(who, amt)
}

// Withdraw is the baseline: no guard.
func Withdraw(cur realm, amt int64) {
	plain.withdraw(cur.Previous().Address(), amt)
}

// WithdrawGuarded is the same work under the guard.
func WithdrawGuarded(cur realm, amt int64) {
	who := cur.Previous().Address()
	shield.Guard(0, cur, func() {
		pack.Withdraws.Add(amt)
		guarded.withdraw(who, amt)
	})
}

func Trip(cur realm, reason string) { shield.Trip(0, cur, reason) }
func Unpause(cur realm)             { shield.Unpause(0, cur) }
func StatusJSON() string            { return shield.StatusJSON() }

func Render(_ string) string {
	return "# abbench (TEST ONLY)\n\nGas benchmark for the Antibody guard (T-40).\n\n" + shield.StatusMarkdown()
}
