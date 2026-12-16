// PKGPATH: gno.land/r/test/viewer
package viewer

import (
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sgtwins2"
	"gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"
)

func main() {
	for _, id := range []int{sgtwins2.WrapA, sgtwins2.StakeA, sgtwins2.LockA, sgtwins2.LaunchA,
		sgtwins2.WrapB, sgtwins2.StakeB, sgtwins2.LockB, sgtwins2.LaunchB} {
		println(sightglass.Preview(id))
	}
}

// Output:
// PASS: supply 0 WTG, holds 0 ugnot
// PASS: xSTK supply 1000000, holds 1000000 STK
// PASS: records 0 locked, holds 0 ugnot
// PASS: records 1000000 deposited, holds 1000000 LCH
// PASS: supply 0 WTG, holds 0 ugnot
// PASS: xSTK supply 1000000, holds 1000000 STK
// PASS: records 0 locked, holds 0 ugnot
// PASS: records 1000000 deposited, holds 1000000 LCH
