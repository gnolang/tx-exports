// PKGPATH: gno.land/r/demo/guarded/main
//
// The three-line integration, from a real version realm: it registers itself,
// gets deprecated with a sunset, keeps working with a banner until that block,
// and refuses the next write once it is passed, with no transaction from
// anyone in between.
package main

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"testing"

	reg "gno.land/r/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/releases/v0"
)

var self = unsafe.CurrentRealm().PkgPath()

var posts int

func Post(cur realm) {
	reg.AssertWritable("guarded", self)
	posts++
}

func main(cur realm) {
	reg.NewProject(cross(cur), "guarded", "a version that knows when it is old")
	reg.AddRelease(cross(cur), "guarded", "v0", self, "", "", "supported")
	reg.AddRelease(cross(cur), "guarded", "v1", "gno.land/r/demo/guarded/v1", "", "", "supported")
	sunset := runtime.ChainHeight() + 10
	reg.Deprecate(cross(cur), "guarded", "v0", "use v1", sunset)

	Post(cross(cur))
	println(posts, reg.State("guarded", self).AllowsWrite())
	print(reg.Banner("guarded", self))

	testing.SkipHeights(10)
	println(reg.State("guarded", self).AllowsWrite())
	Post(cross(cur))
	println("unreachable")
}

// Error:
// writes are paused: use v1
