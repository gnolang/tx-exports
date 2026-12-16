// PKGPATH: gno.land/r/test/z2permissions

package z2permissions

import (
	"testing"

	"gno.land/r/g1mnp6f8vyn2djjr4wnxp9q222v2rp54uy3t9dur/leaktrace"
)

const (
	owner   address = "g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx"
	courier address = "g1vh7krmmzfua5xjmkatvmx09z37w34lsvd2mxa5"
	thief   address = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"

	master = "1111111111111111111111111111111111111111111111111111111111111111"
	copyH  = "2222222222222222222222222222222222222222222222222222222222222222"
	leakH  = "3333333333333333333333333333333333333333333333333333333333333333"
	cA     = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	cB     = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(owner))
	ds := leaktrace.RegisterDataset(cross(cur), "Partner list", master, 10)
	commit := leaktrace.ComputeCommitment("s", cA)
	lic := leaktrace.IssueLicense(cross(cur), ds, string(courier), "Courier Co", commit)

	println(revive(func() { leaktrace.IssueLicense(cross(cur), ds, string(thief), "Copycat", commit) }))
	println(revive(func() { leaktrace.IssueLicense(cross(cur), ds, "not-an-address", "Bad", leaktrace.ComputeCommitment("x", cB)) }))
	println(revive(func() { leaktrace.RegisterDataset(cross(cur), "Bad hash", "xyz", 1) }))
	println(revive(func() { leaktrace.FileLeakReport(cross(cur), lic, "s", cA, 2, 80, leakH, "", "") }))

	testing.SetRealm(testing.NewUserRealm(thief))
	println(revive(func() { leaktrace.IssueLicense(cross(cur), ds, string(thief), "Me", leaktrace.ComputeCommitment("t", cB)) }))
	println(revive(func() { leaktrace.AcknowledgeCopy(cross(cur), lic, copyH) }))
	println(revive(func() { leaktrace.FileLeakReport(cross(cur), lic, "s", cA, 1, 80, leakH, "", "") }))
	println(revive(func() { leaktrace.RevokeLicense(cross(cur), lic) }))

	testing.SetRealm(testing.NewUserRealm(owner))
	leaktrace.RevokeLicense(cross(cur), lic)
	testing.SetRealm(testing.NewUserRealm(courier))
	println(revive(func() { leaktrace.AcknowledgeCopy(cross(cur), lic, copyH) }))
}

// Output:
// commitment already used for this dataset
// partner is not a valid address
// dataHash must be a sha256 hex string
// matched must be between 1 and the number of digests
// only the dataset owner can issue licenses
// only the licensed partner can acknowledge this copy
// only the dataset owner can file a leak report
// only the dataset owner can revoke licenses
// license is revoked
