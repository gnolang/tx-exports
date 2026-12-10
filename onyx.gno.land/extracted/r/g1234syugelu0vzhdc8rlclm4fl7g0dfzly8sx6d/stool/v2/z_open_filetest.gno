// PKGPATH: gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/ftopen

package ftopen

import (
	"strings"
	"testing"

	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/nametag"
	"gno.land/r/g1234syugelu0vzhdc8rlclm4fl7g0dfzly8sx6d/stool/v2"
)

func main(cur realm) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob := address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")

	testing.SetRealm(testing.NewUserRealm(alice))
	nametag.Set(cross(cur), "Ada")
	id := stool.Open(cross(cur), "review my realm", 4, 30)
	println("id", id)

	testing.SetRealm(testing.NewUserRealm(bob))
	stool.Join(cross(cur), id)
	stool.Write(cross(cur), id, "Hello from the other seat.")

	page := stool.Render("table/" + id)
	println("named", strings.Contains(page, "[Ada]("))
	println("guest", strings.Contains(page, "Hello from the other seat."))
	println("seats", strings.Contains(page, "2/4 seats"))
	println("bob", strings.Contains(page, bob.String()))
}

// Output:
// id 1
// named true
// guest true
// seats true
// bob true
