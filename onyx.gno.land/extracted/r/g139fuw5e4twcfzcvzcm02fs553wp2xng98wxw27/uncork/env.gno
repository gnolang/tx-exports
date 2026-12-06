package uncork

// env.gno isolates every call that depends on the Gno runtime API.
// Gno's runtime package has changed between releases, so if the compiler
// complains about one of these functions, this is the only file to edit.
//
// On recent Gno versions PreviousRealm and CurrentRealm live in
// "chain/runtime/unsafe", while ChainHeight stays in "chain/runtime".
// Check what your install provides with:
//   grep -rn "func PreviousRealm\|func CurrentRealm\|func ChainHeight" ~/gno/gnovm/stdlibs/chain/

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"
)

// fallbackPath is used for links when the real realm path cannot be read.
const fallbackPath = "gno.land/r/g139fuw5e4twcfzcvzcm02fs553wp2xng98wxw27/uncork"

// caller returns the address of whoever called the current public function.
// Call it only from code that runs directly under a public (crossing) function.
func caller() string {
	return unsafe.PreviousRealm().Address().String()
}

// height returns the current block height.
func height() int64 {
	return runtime.ChainHeight()
}

// selfPath returns this realm's own package path, e.g. gno.land/r/g139fuw5e4twcfzcvzcm02fs553wp2xng98wxw27/uncork.
func selfPath() string {
	p := unsafe.CurrentRealm().PkgPath()
	if !strings.HasPrefix(p, "gno.land/r/") {
		return fallbackPath
	}
	return p
}
