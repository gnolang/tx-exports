// PKGPATH: gno.land/r/test/entry
package entry

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	shingle "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
)

const op address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

func main(cur realm) {
	alice := testutils.TestAddress("alice")
	pa := "gno.land/r/" + alice.String() + "/tavern"
	web := pa[len("gno.land/r/"):]
	spec := "menu\tread\tMenu\t-\tShow the menu.\norder\twrite\tOrder\titem:string\tOrder <b>one</b> item."

	println(shingle.Render("r/" + web))
	println("----")
	println("[" + shingle.Render("card/"+web) + "]")
	println("----")

	testing.SetRealm(testing.NewUserRealm(op))
	id := shingle.RequestDraft(cross(cur), pa)
	shingle.ClaimTask(cross(cur), id)
	shingle.CompleteDraft(cross(cur), id, "Tavern](javascript:alert(1)) *x*", "Drinks | food.\n# not a heading", spec)

	println(shingle.Render("r/" + web))
	println("----")
	println(shingle.Render("card/" + web))
	println("----")

	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(alice))
	shingle.Approve(cross(cur), pa)

	println(shingle.Render("r/" + web + "?x=1"))
	println("----")
	println(shingle.Render("card/" + web))
	println("----")
	println(shingle.Render("nope"))
}

// Output:
// # No card yet
//
// No card yet for gno\.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern.
//
// ----
// []
// ----
// # Tavern\]\(javascript:alert\(1\)\) \*x\*
//
// **DRAFT**
//
// > Drinks | food\.
// > \# not a heading
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Menu | read | Menu\(\) |
// | Order | write, you sign | Order\(item string\) |
//
// Community draft from task 1, not yet approved by the realm's author.
//
// ----
// {"name":"Tavern](javascript:alert(1)) *x*","description":"Drinks | food.\n# not a heading","version":"0.1.0","supportedInterfaces":[{"url":"https://shingle-tavern.fly.dev/a2a/gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":"https://github.com/safwaankira/shingle/ext/gno/v0","description":"Gno realm binding","required":false,"params":{"chainId":"dev","realmPath":"gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern","functions":[{"skill":"menu","function":"Menu","kind":"read","params":[]},{"skill":"order","function":"Order","kind":"write","params":[{"name":"item","type":"string"}]}]}}]},"defaultInputModes":["application/json","text/plain"],"defaultOutputModes":["application/json","text/markdown"],"skills":[{"id":"menu","name":"Menu","description":"Show the menu.","tags":["read","gno"],"examples":[]},{"id":"order","name":"Order","description":"Order <b>one</b> item.","tags":["write","gno"],"examples":[]}]}
// ----
// # Tavern\]\(javascript:alert\(1\)\) \*x\*
//
// **APPROVED**
//
// > Drinks | food\.
// > \# not a heading
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Menu | read | Menu\(\) |
// | Order | write, you sign | Order\(item string\) |
//
// Approved by g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh at height 125.
//
// ----
// {"name":"Tavern](javascript:alert(1)) *x*","description":"Drinks | food.\n# not a heading","version":"0.1.0","supportedInterfaces":[{"url":"https://shingle-tavern.fly.dev/a2a/gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":"https://github.com/safwaankira/shingle/ext/gno/v0","description":"Gno realm binding","required":false,"params":{"chainId":"dev","realmPath":"gno.land/r/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh/tavern","functions":[{"skill":"menu","function":"Menu","kind":"read","params":[]},{"skill":"order","function":"Order","kind":"write","params":[{"name":"item","type":"string"}]}]}}]},"defaultInputModes":["application/json","text/plain"],"defaultOutputModes":["application/json","text/markdown"],"skills":[{"id":"menu","name":"Menu","description":"Show the menu.","tags":["read","gno"],"examples":[]},{"id":"order","name":"Order","description":"Order <b>one</b> item.","tags":["write","gno"],"examples":[]}]}
// ----
// # Not found
//
// No such page.
