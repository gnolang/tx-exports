// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4/filetests/z_no_shared_budget_filetest

package z_no_shared_budget_filetest

import (
	"strconv"
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"
)

const quests = "gno.land/r/acme/quests"

// One person with 25 wallets used to be able to use up a realm's shared
// budget of 500 notices per window, so nobody else could hear from it.
// Each wallet now only uses its own budget.
func main(cur realm) {
	refused := 0
	for i := 0; i < 25; i++ {
		sock := testutils.TestAddress("sock" + strconv.Itoa(i))
		testing.SetRealm(testing.NewUserRealm(sock))
		bell.Allow(cross(cur), quests)
		for j := 0; j < bell.MaxPerRecipient; j++ {
			testing.SetRealm(testing.NewCodeRealm(quests))
			if _, err := bell.Post(cross(cur), sock, "claim", "spam", ""); err != nil {
				refused++
			}
		}
	}
	println("sock notices refused:", refused)

	carol := testutils.TestAddress("carol")
	testing.SetRealm(testing.NewUserRealm(carol))
	bell.Allow(cross(cur), quests)
	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err := bell.Post(cross(cur), carol, "claim", "Your quest was claimed", "")
	println("the 26th user still hears from the realm:", err == nil)

	// Each wallet is still held to its own limit.
	testing.SetRealm(testing.NewCodeRealm(quests))
	_, err = bell.Post(cross(cur), testutils.TestAddress("sock0"), "claim", "one more", "")
	println("a sock over its own limit:", err)
}

// Output:
// sock notices refused: 0
// the 26th user still hears from the realm: true
// a sock over its own limit: bellcote: rate limit reached, try again later
