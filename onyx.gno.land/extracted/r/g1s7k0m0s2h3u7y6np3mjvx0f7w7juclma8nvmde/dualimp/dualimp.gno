package dualimp

import (
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Both runtime and unsafe in one package: unsafe is a wrapper over runtime, and
// importing the wrapper alongside the thing it wraps is the only structural
// difference between this and the two probes that went live.
func Both() string {
	return unsafe.CurrentRealm().PkgPath() + "@" + runtime.ChainID()
}
