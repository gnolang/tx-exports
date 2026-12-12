// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3/filetests/z_inbox_prune_filetest

package z_inbox_prune_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3"
)

var (
	alice   = testutils.TestAddress("alice")
	senders = []string{"gno.land/r/acme/quests", "gno.land/r/acme/games", "gno.land/r/acme/escrow"}
)

// post sends notice number i to alice. Senders take turns, so no one of them
// reaches its own unread cap, and every block of notices gets a fresh
// rate-limit window.
func post(cur realm, i int) error {
	if i > 0 && i%bell.MaxPerRecipient == 0 {
		testing.SkipHeights(bell.WindowBlocks)
	}
	testing.SetRealm(testing.NewCodeRealm(senders[i%len(senders)]))
	_, err := bell.Post(cross(cur), alice, "claim", "ping", "")
	return err
}

func main(cur realm) {
	for _, s := range senders {
		testing.SetRealm(testing.NewUserRealm(alice))
		bell.Allow(cross(cur), s)
	}

	// Fill the inbox with unread notices from three realms.
	for i := 0; i < bell.InboxSize; i++ {
		if err := post(cur, i); err != nil {
			panic(err)
		}
	}
	// A full inbox of unread notices refuses the next one: nothing unread is
	// ever overwritten, and the sender learns why.
	println("51st while all unread:", post(cur, bell.InboxSize))
	_, first := bell.GetNotice(alice, 1)
	println("first notice still there:", first)

	// Reading one makes room: the oldest read notice gives way.
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Ack(cross(cur), 1)
	println("after reading #1:", post(cur, bell.InboxSize+1))
	_, first = bell.GetNotice(alice, 1)
	_, second := bell.GetNotice(alice, 2)
	println("#1 (read) dropped:", !first, "· #2 (unread) kept:", second)

	// Clearing read notices frees space and refunds the deposit.
	testing.SetRealm(testing.NewUserRealm(alice))
	println("marked read:", bell.AckAll(cross(cur)))
	testing.SetRealm(testing.NewUserRealm(alice))
	println("cleared:", bell.ClearRead(cross(cur)))
	println("unread:", bell.UnreadCount(alice), "· dismissed in total:", bell.Dismissed())
}

// Output:
// 51st while all unread: bellcote: recipient's inbox is full of unread notices
// first notice still there: true
// after reading #1: undefined
// #1 (read) dropped: true · #2 (unread) kept: true
// marked read: 50
// cleared: 50
// unread: 0 · dismissed in total: 50
