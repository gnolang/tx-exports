// PKGPATH: gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/stall/v0
package stall

import apprentice "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"

func init(cur realm) {
	apprentice.OpenStall(cross(cur))
}

func main() {
	println(apprentice.Rank(address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")))
	println(apprentice.HasPassed(address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"), 2))
}

// Output:
// Apprentice
// true
