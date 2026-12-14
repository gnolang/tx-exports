// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4/filetests/z_senders_page_filetest

package z_senders_page_filetest

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"
)

var alice = testutils.TestAddress("alice")

func main(cur realm) {
	// Allowing a realm that never posts adds nothing to the public list.
	testing.SetRealm(testing.NewUserRealm(alice))
	bell.Allow(cross(cur), "gno.land/r/acme/quiet")
	page := bell.Render("senders")
	println("senders page lists the allowed realm:", strings.Contains(page, "quiet"))
	_, _, _, realms := bell.Stats()
	println("sending realms:", realms)
	println("allowed_by still counted:", strings.Contains(bell.SenderJSON("gno.land/r/acme/quiet"), `"allowed_by":1`))

	// Once it really posts, it shows up.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/acme/quiet"))
	bell.Post(cross(cur), alice, "ping", "hello", "")
	_, _, _, realms = bell.Stats()
	println("after posting, listed:", strings.Contains(bell.Render("senders"), "[acme/quiet](/r/acme/quiet)"), "· sending realms:", realms)
}

// Output:
// senders page lists the allowed realm: false
// sending realms: 0
// allowed_by still counted: true
// after posting, listed: true · sending realms: 1
