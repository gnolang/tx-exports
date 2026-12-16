// Package leakycheck registers: leaky's total equals the sum of balances.
package leakycheck

import (
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/canary"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/leaky"
)

var ID int

func init(cur realm) {
	ID = canary.Register(cross(cur), "leaky ledger adds up",
		"The recorded total equals the sum of every holder's balance.",
		func() (bool, string) {
			t, s := leaky.Total, leaky.SumBalances()
			return t == s, ufmt.Sprintf("total %d, sum of balances %d", t, s)
		})
}
