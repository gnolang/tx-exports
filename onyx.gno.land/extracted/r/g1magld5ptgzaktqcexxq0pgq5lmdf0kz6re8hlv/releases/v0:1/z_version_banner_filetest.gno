// PKGPATH: gno.land/r/demo/bannered/main
//
// What a deprecated version shows its readers, before and after its sunset.
// The abort itself is pinned by z_version_guard_filetest.gno, which cannot
// print: anything printed before an abort is dropped.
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
	reg.AssertWritable("bannered", self)
	posts++
}

func main(cur realm) {
	reg.NewProject(cross(cur), "bannered", "a version that knows when it is old")
	reg.AddRelease(cross(cur), "bannered", "v0", self, "", "", "supported")
	reg.AddRelease(cross(cur), "bannered", "v1", "gno.land/r/demo/bannered/v1", "", "", "supported")
	sunset := runtime.ChainHeight() + 10
	reg.Deprecate(cross(cur), "bannered", "v0", "use v1", sunset)

	Post(cross(cur))
	println(posts, reg.State("bannered", self).AllowsWrite())
	print(reg.Banner("bannered", self))

	testing.SkipHeights(10)
	println(reg.State("bannered", self).AllowsWrite())
	print(reg.Banner("bannered", self))
}

// Output:
// 1 true
// > ⚠️ **This is v0 of bannered, deprecated.** use v1. Read-only from block 133. The latest is [v1](/r/demo/bannered/v1). [All versions](/r/moul/releases/v0:bannered).
//
// false
// > ⚠️ **This is v0 of bannered, deprecated.** use v1. Read-only since block 133. The latest is [v1](/r/demo/bannered/v1). [All versions](/r/moul/releases/v0:bannered).
