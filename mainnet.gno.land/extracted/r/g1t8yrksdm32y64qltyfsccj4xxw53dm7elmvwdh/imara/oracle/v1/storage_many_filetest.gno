// PKGPATH: gno.land/r/test/imara_oracle_storage
package imara_oracle_storage

import (
	"testing"
	"gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/oracle/v1"
)

// Repeated overwrites must keep the serialized state bounded.
func main(cur realm) {
	testing.SetHeight(100)
	for round := 0; round < 100; round++ {
		for _, signer := range []address{"g1nvjgkpzak2kuc732zehp9zs9jczc288q9lprur", "g1wtew5qxgqzt99qspldctzlk4y8mkmzv9dla677", "g16zdeexk6qhtc5vp9vuwh5sjyx6nlw8l7ckgal5"} {
			testing.SetRealm(testing.NewUserRealm(signer))
			oracle.Submit(cross(cur), "GNOT/USD", 100000000)
		}
	}
	price, count, available := oracle.GetPrice("GNOT/USD")
	if price != 100000000 || count != 3 || !available { panic("storage fixture price mismatch") }
}

// Storage:
// gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/oracle/v1: 30
// gno.land/r/test/imara_oracle_storage: 0
