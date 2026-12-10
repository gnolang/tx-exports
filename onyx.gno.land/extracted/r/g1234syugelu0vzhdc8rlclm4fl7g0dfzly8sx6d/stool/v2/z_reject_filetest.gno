// PKGPATH: gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/ftcode

package ftcode

import (
	"testing"

	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stool/v2"
)

func main(cur realm) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/example/wrap"))
	stool.Open(cross(cur), "review my realm", 4, 30)
}

// Error:
// direct calls only
