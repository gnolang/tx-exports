// PKGPATH: gno.land/r/test/z1leakflow

package z1leakflow

import (
	"testing"

	"gno.land/r/g1mnp6f8vyn2djjr4wnxp9q222v2rp54uy3t9dur/leaktrace"
)

const (
	owner   address = "g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx"
	courier address = "g1vh7krmmzfua5xjmkatvmx09z37w34lsvd2mxa5"
	bureau  address = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"

	master = "1111111111111111111111111111111111111111111111111111111111111111"
	copyH  = "2222222222222222222222222222222222222222222222222222222222222222"
	leakH  = "3333333333333333333333333333333333333333333333333333333333333333"
	cA     = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	cB     = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	cC     = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	ds := leaktrace.RegisterDataset(cross(cur), "Lagos customers Q4", master, 1200)
	lc := leaktrace.IssueLicense(cross(cur), ds, string(courier), "Courier Co", leaktrace.ComputeCommitment("s1", cA+","+cB+","+cC))
	lb := leaktrace.IssueLicense(cross(cur), ds, string(bureau), "Credit Bureau", leaktrace.ComputeCommitment("s2", cB+","+cC))
	println(ds, lc, lb)

	testing.SetRealm(testing.NewUserRealm(courier))
	leaktrace.AcknowledgeCopy(cross(cur), lc, copyH)
	println(leaktrace.GetLicense(lc))

	testing.SetRealm(testing.NewUserRealm(owner))
	// Revealing the bureau's canaries against the courier's license must fail.
	r := revive(func() {
		leaktrace.FileLeakReport(cross(cur), lc, "s2", cB+","+cC, 1, 50, leakH, "", "")
	})
	println(r)
	rid := leaktrace.FileLeakReport(cross(cur), lc, "s1", cA+","+cB+","+cC, 2, 91, leakH, "https://paste.example/abc", "Found on a paste site")
	println(leaktrace.GetReport(rid))

	testing.SetRealm(testing.NewUserRealm(courier))
	leaktrace.RespondToReport(cross(cur), rid, "We are checking our export logs.")
	r = revive(func() {
		leaktrace.RespondToReport(cross(cur), rid, "Again")
	})
	println(r)
	println(leaktrace.ReportCount())
}

// Output:
// 0 0 1
// license 0 | dataset 0 | Courier Co | partner g1vh7krmmzfua5xjmkatvmx09z37w34lsvd2mxa5 | active | acks 1
// revealed canaries do not match this license
// report 0 | dataset 0 | license 0 | matched 2/3 | confidence 91 | verified true
// a response was already posted
// 1
