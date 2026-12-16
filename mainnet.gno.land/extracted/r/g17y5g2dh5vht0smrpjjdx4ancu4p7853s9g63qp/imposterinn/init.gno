package imposterinn

import (
	"chain/runtime/unsafe"
	"strings"
)

// operator is the dealer account that deployed this realm.
// realmBasePath is the "/r/..." path prefix for gnoweb internal links.
// Captured once at deploy time; chain/runtime/unsafe is isolated to this file.
var (
	operator      address
	realmBasePath string
)

func init() {
	operator = unsafe.OriginCaller()
	pkgPath := unsafe.CurrentRealm().PkgPath()
	realmBasePath = strings.TrimPrefix(pkgPath, "gno.land")
}
