// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3/filetests/z_sender_cap_filetest

package z_sender_cap_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3"
)

var (
	alice = testutils.TestAddress("alice")
	noisy = "gno.land/r/acme/noisy"
	quiet = "gno.land/r/acme/quiet"
)

func postFrom(cur realm, sender string) error {
	testing.SetRealm(testing.NewCodeRealm(sender))
	_, err := bell.Post(cross(cur), alice, "ping", "hello", "")
	return err
}

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), noisy)
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), quiet)

	// One realm keeps posting across many rate-limit windows. It stops at its
	// unread cap, long before the inbox is full.
	sent := 0
	var last error
	for w := 0; w < 5; w++ {
		for i := 0; i < bell.MaxPerRecipient; i++ {
			if err := postFrom(cur, noisy); err != nil {
				last = err
			} else {
				sent++
			}
		}
		testing.SkipHeights(bell.WindowBlocks)
	}
	println("noisy delivered:", sent, "· then:", last)
	println("unread:", bell.UnreadCount(alice), "of", bell.InboxSize)

	// Another realm still gets through.
	println("quiet:", postFrom(cur, quiet))

	// Reading the noisy realm's notices lets it post again.
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.AckAll(cross(cur))
	println("noisy after reading:", postFrom(cur, noisy))
}

// Output:
// noisy delivered: 20 · then: bellcote: recipient already has too many unread notices from this realm
// unread: 20 of 50
// quiet: undefined
// noisy after reading: undefined
