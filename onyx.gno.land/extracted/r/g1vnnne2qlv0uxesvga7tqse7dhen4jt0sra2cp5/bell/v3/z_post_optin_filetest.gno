// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v3/filetests/z_post_optin_filetest

package z_post_optin_filetest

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
	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err := bell.Post(cross(cur), alice, "claim", "approved", "")
	println("before opt-in:", err)

	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), quests)

	testing.SetRealm(testing.NewCodeRealm(quests))
	id, err := bell.Post(cross(cur), alice, "claim", "Your claim on quest #12 was approved", "/r/acme/quests:12")
	println("after opt-in:", id, err)
	n, _ := bell.GetNotice(alice, id)
	println("from (read from VM):", n.From)
	println("unread:", bell.UnreadCount(alice))

	testing.SetRealm(testing.NewCodeRealm(spam))
	_, err = bell.Post(cross(cur), alice, "promo", "Buy now", "")
	println("other realm:", err)

	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = bell.Post(cross(cur), alice, "claim", "I am totally quests", "")
	println("user posting:", err)

	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Revoke(cross(cur), quests)
	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err = bell.Post(cross(cur), alice, "claim", "after revoke", "")
	println("after revoke:", err)
}

// Output:
// before opt-in: bellcote: recipient has not allowed this realm
// after opt-in: 1 undefined
// from (read from VM): gno.land/r/acme/quests
// unread: 1
// other realm: bellcote: recipient has not allowed this realm
// user posting: bellcote: only deployed realms can post notices
// after revoke: bellcote: recipient has not allowed this realm
