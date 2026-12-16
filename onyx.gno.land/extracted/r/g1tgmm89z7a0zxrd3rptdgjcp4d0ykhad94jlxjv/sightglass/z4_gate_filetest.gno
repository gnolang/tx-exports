// PKGPATH: gno.land/r/test/vault
package vault

import "gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"

var (
	recorded, held int64 = 50, 50
	check          int
)

// Deposit refuses to take money while the vault's own check fails.
func deposit(amount int64) string {
	if !sightglass.Healthy(check) {
		return "refused: check failing"
	}
	recorded += amount
	held += amount
	return "ok"
}

func main(cur realm) {
	check = sightglass.Register(cross(cur), "vault books match", "recorded deposits never exceed what is held", func() (bool, string) {
		return recorded <= held, "recorded vs held"
	})
	println(deposit(10))
	recorded += 1 // the books drift by one unit
	println(deposit(10))
}

// Output:
// ok
// refused: check failing
