// Package pooltwina is a demo pool for Sightglass. Like a Gnoswap pool, it
// records a reserve for its token and holds the token itself, so anyone can
// compare the two. SeedBug exists only to show a check turning red: it adds
// to the recorded reserve without any tokens arriving, the kind of
// bookkeeping slip a real pool can make. Only the deployer can call it.
package pooltwina

import (
	"gno.land/p/nt/grc20/v0"
)

var (
	Token   *grc20.Token
	ledger  *grc20.PrivateLedger
	reserve int64
	self    address
	owner   address
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Twin Pool Token", "TWIN", 6, 0, cur)
	self = cur.Address()
	owner = cur.Previous().Address()
	ledger.Mint(self, 1_000_000)
	reserve = 1_000_000
}

// Reserve is what the pool's books say it holds.
func Reserve() int64 { return reserve }

// Holds is what the pool really holds, read from the token's ledger.
func Holds() int64 { return Token.BalanceOf(self) }

// SeedBug records n tokens that never arrived. Demo only.
func SeedBug(cur realm, n int64) {
	if cur.Previous().Address() != owner {
		panic("demo pool: only the deployer seeds bugs")
	}
	reserve += n
}

// Repair puts the books back in line with what the pool holds.
func Repair(cur realm) {
	if cur.Previous().Address() != owner {
		panic("demo pool: only the deployer repairs it")
	}
	reserve = Token.BalanceOf(self)
}
