// PKGPATH: gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/measure/v0
package measure

import apprentice "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"

var handedIn string

// split runs inside this realm when the grader calls it.
func split(total, guests int) int { return (total + guests - 1) / guests }

func init(cur realm) {
	handedIn = apprentice.Pour(cross(cur), split)
}

func main() {
	println(handedIn)
}

// Output:
// Lesson 3 passed: gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/measure/v0 pours the right measure.
