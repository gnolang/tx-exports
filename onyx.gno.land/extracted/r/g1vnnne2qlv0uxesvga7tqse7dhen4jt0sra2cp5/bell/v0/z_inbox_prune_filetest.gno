// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0/filetests/z_inbox_prune_filetest

package z_inbox_prune_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v0"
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

	total := bell.InboxSize + 10
	for i := 0; i < total; i++ {
		if i > 0 && i%bell.MaxPerRecipient == 0 {
			testing.SkipHeights(bell.WindowBlocks)
		}
		testing.SetRealm(testing.NewCodeRealm(quests))
		if _, err := bell.Post(cross(cur), alice, "claim", "ping", ""); err != nil {
			panic(err)
		}
	}
	_, oldest := bell.GetNotice(alice, 1)
	_, newest := bell.GetNotice(alice, uint64(total))
	println("posted:", total)
	println("oldest kept:", oldest)
	println("newest kept:", newest)
	println("unread:", bell.UnreadCount(alice))
}

// Output:
// posted: 60
// oldest kept: false
// newest kept: true
// unread: 50
