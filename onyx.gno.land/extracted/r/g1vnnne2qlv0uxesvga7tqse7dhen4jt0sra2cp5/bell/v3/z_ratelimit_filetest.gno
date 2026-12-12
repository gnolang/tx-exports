// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3/filetests/z_ratelimit_filetest

package z_ratelimit_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3"
)

var (
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	quests = "gno.land/r/acme/quests"
	spam   = "gno.land/r/evil/spam"
)


func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), quests)

	ok := 0
	for i := 0; i < bell.MaxPerRecipient; i++ {
		testing.SetRealm(testing.NewCodeRealm(quests))
		if _, err := bell.Post(cross(cur), alice, "claim", "ping", ""); err == nil {
			ok++
		}
	}
	println("accepted in window:", ok)

	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err := bell.Post(cross(cur), alice, "claim", "one too many", "")
	println("next one:", err)

	// Alice reads them, so the realm isn't held back by its unread cap.
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.AckAll(cross(cur))

	testing.SkipHeights(bell.WindowBlocks)
	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err = bell.Post(cross(cur), alice, "claim", "new window", "")
	println("after window:", err)
}

// Output:
// accepted in window: 20
// next one: bellcote: rate limit reached, try again later
// after window: undefined
