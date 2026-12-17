// PKGPATH: gno.land/r/test/home
package home

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	println(shingle.Render(""))
	println("----")

	alice := testutils.TestAddress("alice")
	pa := "gno.land/r/" + alice.String() + "/tavern"
	spec := "menu\tread\tMenu\t-\tShow the menu.\norder\twrite\tOrder\titem:string\tOrder one | item."

	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), "gno.land/r/gnoland/wugnot")
	shingle.ClaimTask(cross(cur), id)
	shingle.CompleteDraft(cross(cur), id, "Wrapped GNOT", "GRC20 wrapper for GNOT.", spec)
	testing.SkipHeights(1)

	testing.SetRealm(testing.NewUserRealm(op))
	id = shingle.RequestDraft(cross(cur), pa)
	shingle.ClaimTask(cross(cur), id)
	shingle.CompleteDraft(cross(cur), id, "Evil](javascript:alert(1))", "Line one\n# not a heading", spec)
	testing.SkipHeights(1)

	testing.SetRealm(testing.NewUserRealm(alice))
	shingle.Approve(cross(cur), pa)

	testing.SetRealm(testing.NewUserRealm(op))
	id = shingle.RequestDraft(cross(cur), "gno.land/r/demo/failed")
	shingle.ClaimTask(cross(cur), id)
	shingle.FailTask(cross(cur), id, "no exported functions")
	shingle.RequestDraft(cross(cur), "gno.land/r/demo/open")

	println(shingle.Render(""))
	println("----")
	println(shingle.Stats())
}

// Output:
// # Shingle
//
// **VERIFIED**
//
// > Drafts, stores and approves A2A agent cards for Gno realms\. Ask Shingle to draft a card for any realm; the address in the realm's path can approve it\.
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Draft a card | operator only | RequestDraft\(realmPath string\) |
// | Get a card | read | CardJSON\(realmPath string\) |
// | Task status | read | TaskJSON\(id uint64\) |
// | Approve a draft | write, you sign | Approve\(realmPath string\) |
// | Replace a card | write, you sign | Replace\(realmPath string, name string, description string, spec string\) |
//
// Hang out your shingle: any realm can tell agents what it serves.
//
// ## Stats
//
// - Drafts: 0
// - Approved: 0
// - SUBMITTED: 0
// - WORKING: 0
// - INPUT_REQUIRED: 0
// - AUTH_REQUIRED: 0
// - COMPLETED: 0
// - FAILED: 0
// - CANCELED: 0
// - REJECTED: 0
//
// ## Recent signs
//
// No signs yet.
//
// [Task board](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:tasks) · [Agent card](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:agent-card)
//
// ----
// # Shingle
//
// **VERIFIED**
//
// > Drafts, stores and approves A2A agent cards for Gno realms\. Ask Shingle to draft a card for any realm; the address in the realm's path can approve it\.
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Draft a card | operator only | RequestDraft\(realmPath string\) |
// | Get a card | read | CardJSON\(realmPath string\) |
// | Task status | read | TaskJSON\(id uint64\) |
// | Approve a draft | write, you sign | Approve\(realmPath string\) |
// | Replace a card | write, you sign | Replace\(realmPath string, name string, description string, spec string\) |
//
// Hang out your shingle: any realm can tell agents what it serves.
//
// ## Stats
//
// - Drafts: 1
// - Approved: 1
// - SUBMITTED: 1
// - WORKING: 0
// - INPUT_REQUIRED: 0
// - AUTH_REQUIRED: 0
// - COMPLETED: 2
// - FAILED: 1
// - CANCELED: 0
// - REJECTED: 0
//
// ## Recent signs
//
// - [gno\.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern) **APPROVED**
// - [gno\.land/r/gnoland/wugnot](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:r/gnoland/wugnot) **DRAFT**
//
// [Task board](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:tasks) · [Agent card](/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0:agent-card)
//
// ----
// {"drafts":1,"approved":1,"requestsToday":4,"operatorWritesToday":10,"tasks":{"TASK_STATE_SUBMITTED":1,"TASK_STATE_WORKING":0,"TASK_STATE_INPUT_REQUIRED":0,"TASK_STATE_AUTH_REQUIRED":0,"TASK_STATE_COMPLETED":2,"TASK_STATE_FAILED":1,"TASK_STATE_CANCELED":0,"TASK_STATE_REJECTED":0}}
