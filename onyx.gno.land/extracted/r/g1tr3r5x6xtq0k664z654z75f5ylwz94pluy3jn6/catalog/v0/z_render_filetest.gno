// PKGPATH: gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0/filetests/z_render_filetest
package z_render_filetest

import (
	"testing"

	"gno.land/r/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/catalog/v0"
)

func main(cur realm) {
	println(catalog.Count())
	println(catalog.Render(""))
	println(catalog.Render("api/entries"))

	testing.SetRealm(testing.NewUserRealm(address("g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6")))
	catalog.AddEntry(cross(cur), "gno.land/r/demo/b", "Second realm")
	catalog.AddEntry(cross(cur), "gno.land/r/demo/a", "First realm")

	testing.SetRealm(testing.NewUserRealm(address("g15ygc93p8uhne9nm2cj2l276rzfl0e00ryy65dv")))
	println(catalog.Count())
	println(catalog.Render(""))
	println(catalog.Render("api/entries?limit=1"))
	println(catalog.Render("api/entries?limit=1&cursor=v1.Z25vLmxhbmQvci9kZW1vL2E"))
}

// Output:
// 0
// # Typeglass Realm Catalog
//
// No realms have been added.
// {"v":1,"data":[],"next":null}
// 2
// # Typeglass Realm Catalog
//
// - [gno.land/r/demo/a](/r/demo/a) — First realm
// - [gno.land/r/demo/b](/r/demo/b) — Second realm
// {"v":1,"data":[{"realm":"gno.land/r/demo/a","description":"First realm"}],"next":"v1.Z25vLmxhbmQvci9kZW1vL2E"}
// {"v":1,"data":[{"realm":"gno.land/r/demo/b","description":"Second realm"}],"next":null}
