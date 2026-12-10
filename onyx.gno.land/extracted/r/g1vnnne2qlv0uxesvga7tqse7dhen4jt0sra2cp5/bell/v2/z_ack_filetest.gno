// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v2/filetests/z_ack_filetest

package z_ack_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v2"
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
	testing.SetRealm(testing.NewCodeRealm(quests))
	id, _ := bell.Post(cross(cur), alice, "claim", "approved", "")

	testing.SetRealm(testing.NewUserRealm(bob))
	println("bob acks:", revive(func() { bell.Ack(cross(cur), id) }))

	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Ack(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Ack(cross(cur), id) // second ack is a no-op
	println("unread:", bell.UnreadCount(alice))

	posted, read, _, realms := bell.Stats()
	println("posted:", posted, "read:", read, "realms:", realms)
	println(bell.Render("senders"))
}

// Output:
// bob acks: bellcote: notice not found in your inbox
// unread: 0
// posted: 1 read: 1 realms: 1
// # 🏛 Sending realms
//
// Every realm that has sent a notice, and how often recipients read what it sends. A low read rate is a sign of noise.
//
// | Realm | Sent | Read | Read rate |
// | --- | ---: | ---: | --- |
// | [acme/quests](/r/acme/quests) | 1 | 1 | ▰▰▰▰▰▰▰▰▰▰ 100% |
//
// [← Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v2)
