// PKGPATH: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/questdemo/v1/filetests/z_end_to_end_filetest

package z_end_to_end_filetest

import (
	"testing"

	"gno.land/p/nt/testutils/v0"

	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v1"
	"gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/questdemo/v1"
)

var (
	poster  = testutils.TestAddress("poster")
	claimer = testutils.TestAddress("claimer")
	demo    = "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/questdemo/v1"
)

func main(cur realm) {
	// The poster opts in to notices from the quest board; the claimer has not yet.
	testing.SetRealm(testing.NewUserRealm(poster))
	bell.Allow(cross(cur), demo)

	testing.SetRealm(testing.NewUserRealm(poster))
	id := questdemo.PostQuest(cross(cur), "Translate the README to Yoruba")

	// Claiming succeeds and rings the poster.
	testing.SetRealm(testing.NewUserRealm(claimer))
	questdemo.Claim(cross(cur), id)
	println("poster unread:", bell.UnreadCount(poster))
	n, _ := bell.GetNotice(poster, 1)
	println("notice from:", n.From)
	println("notice title:", n.Title)

	// Approving succeeds even though the claimer has not opted in;
	// Bellcote refuses the notice without breaking the quest board.
	testing.SetRealm(testing.NewUserRealm(poster))
	questdemo.Approve(cross(cur), id)
	println("claimer unread:", bell.UnreadCount(claimer))
	println(questdemo.Render(""))
}

// Output:
// poster unread: 1
// notice from: gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/questdemo/v1
// notice title: Your quest #1 was claimed
// claimer unread: 0
// # Quest demo
//
// A tiny quest board that rings people through [Bellcote](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v1).
//
// | # | Quest | Status |
// | --- | --- | --- |
// | 1 | Translate the README to Yoruba | approved |
//
// Last notice: not delivered: bellcote: recipient has not allowed this realm
