package unsafecheck

import "chain/runtime/unsafe"

// Where reports the realm path the calls in this package resolve to. It is the
// only thing chain/runtime/unsafe is for, and the single import under test.
func Where() string { return unsafe.CurrentRealm().PkgPath() }
