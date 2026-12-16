// Package launchtwinb is a demo twin for Sightglass (launchpad deposits). Two projects record deposits of LCH (600,000 and 400,000) and the realm holds 1,000,000 LCH; the check compares the sum of recorded deposits with what the realm holds.
// SeedBug exists only to show a check turning red, and only the deployer
// can call it or Repair.
package launchtwinb

import "gno.land/p/nt/grc20/v0"

var (
	Token    *grc20.Token
	ledger   *grc20.PrivateLedger
	deposits = []int64{600_000, 400_000}
	self     address
	owner    address
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Twin Launch Token", "LCH", 6, 0, cur)
	self = cur.Address()
	owner = cur.Previous().Address()
	ledger.Mint(self, 1_000_000)
}

// Deposited is the sum of every project's recorded deposits.
func Deposited() int64 {
	var sum int64
	for _, d := range deposits {
		sum += d
	}
	return sum
}

// SeedBug records n more LCH for project 2 that never arrived. Demo only.
func SeedBug(cur realm, n int64) {
	onlyOwner(cur)
	deposits[1] += n
}

// Repair takes n back off project 2's record.
func Repair(cur realm, n int64) {
	onlyOwner(cur)
	deposits[1] -= n
}

func onlyOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("launchtwinb: only the deployer can do this")
	}
}
