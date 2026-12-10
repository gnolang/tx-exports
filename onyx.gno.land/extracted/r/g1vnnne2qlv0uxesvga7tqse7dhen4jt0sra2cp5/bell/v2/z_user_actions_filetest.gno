// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v2/filetests/z_user_actions_filetest

package z_user_actions_filetest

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


const goodHash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"

func main(cur realm) {
	// Realms cannot act for users.
	testing.SetRealm(testing.NewCodeRealm(spam))
	println("realm allows:", revive(func() { bell.Allow(cross(cur), quests) }))
	testing.SetRealm(testing.NewCodeRealm(spam))
	println("realm watches:", revive(func() { bell.AddWatch(cross(cur), quests, "Claimed", "") }))
	testing.SetRealm(testing.NewCodeRealm(spam))
	println("realm links:", revive(func() { bell.LinkChannel(cross(cur), goodHash) }))

	// Watch input is checked.
	testing.SetRealm(testing.NewUserRealm(alice))
	id := bell.AddWatch(cross(cur), "gno.land/r/g1abc/tallypact", "MilestoneApproved", "recipient")
	println("watch id:", id)
	// A watch can name a shared package: every GRC20 token's Transfer event
	// carries gno.land/p/nt/grc20/v0, so this is "tell me when I'm paid".
	testing.SetRealm(testing.NewUserRealm(alice))
	paid := bell.AddWatch(cross(cur), "gno.land/p/nt/grc20/v0", "Transfer", "to")
	println("watch a package:", paid)
	testing.SetRealm(testing.NewUserRealm(alice))
	println("not a path:", revive(func() { bell.AddWatch(cross(cur), "gno.land/x/nope", "X", "") }))
	testing.SetRealm(testing.NewUserRealm(alice))
	println("bad event type:", revive(func() { bell.AddWatch(cross(cur), quests, "bad type!", "") }))
	testing.SetRealm(testing.NewUserRealm(bob))
	println("bob removes alice's watch:", revive(func() { bell.RemoveWatch(cross(cur), id) }))
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.RemoveWatch(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.RemoveWatch(cross(cur), paid)
	_, _, active, _ := bell.Stats()
	println("active watches:", active)

	// The watch limit holds.
	for i := 0; i < bell.MaxWatches; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		bell.AddWatch(cross(cur), quests, "Claimed", "")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	println("over limit:", revive(func() { bell.AddWatch(cross(cur), quests, "Claimed", "") }))

	// Channel links store only a hash.
	testing.SetRealm(testing.NewUserRealm(alice))
	println("bad hash:", revive(func() { bell.LinkChannel(cross(cur), "123") }))
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.LinkChannel(cross(cur), goodHash)
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Unlink(cross(cur))
	println("linked and unlinked")
}

// Output:
// realm allows: bellcote: this action must be signed by a user account
// realm watches: bellcote: this action must be signed by a user account
// realm links: bellcote: this action must be signed by a user account
// watch id: 1
// watch a package: 2
// not a path: bellcote: pkgPath must be a realm or package path like gno.land/r/... or gno.land/p/...
// bad event type: bellcote: eventType must be 1-64 chars of letters, digits, _ . : or -
// bob removes alice's watch: bellcote: watch not found among yours
// active watches: 0
// over limit: bellcote: too many watches; remove one first
// bad hash: bellcote: codeHash must be 64 lowercase hex characters (sha256)
// linked and unlinked
