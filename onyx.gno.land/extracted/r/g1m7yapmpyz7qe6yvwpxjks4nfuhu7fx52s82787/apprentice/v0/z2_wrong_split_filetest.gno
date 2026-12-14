// PKGPATH: gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/measure/v1
package measure

import apprentice "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"

var calls int

// Rounds down: the grader records the failure, and init still succeeds.
func split(total, guests int) int { calls++; return total / guests }

func init(cur realm) {
	println(apprentice.Pour(cross(cur), split))
}

func main() {
	println("init survived; split ran in this realm", calls, "times")
	println(apprentice.HasPassed(address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"), 3))
}

// Output:
// Lesson 3 not yet: gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/measure/v1 says split(101, 4) = 25, but each guest owes 26. Fix it and deploy a new version.
// init survived; split ran in this realm 2 times
// false
