// PKGPATH: gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/ftname

package ftname

import (
	"testing"

	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"
)

func main(cur realm) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/example/wrap"))
	nametag.Set(cross(cur), "Ada")
}

// Error:
// direct calls only
