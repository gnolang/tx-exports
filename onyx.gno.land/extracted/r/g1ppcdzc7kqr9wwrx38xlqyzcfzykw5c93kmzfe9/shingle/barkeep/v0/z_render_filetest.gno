// PKGPATH: gno.land/r/test/barkeeprender
package barkeeprender

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	barkeep "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0"
)

func main(cur realm) {
	println(barkeep.Render("agent-card"))
	println("----")
	println(barkeep.Render(""))
	println("----")

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	barkeep.Order(cross(cur), "ale")
	barkeep.Order(cross(cur), "stew")
	println(barkeep.Render(""))
	println("----")
	println(barkeep.Orders())

	// next UTC day (1710 s = 342 heights after the test start time)
	testing.SkipHeights(342)
	println("next day resets count:", strings.Contains(barkeep.Render(""), "Orders today: 0\n"))

	// day 2: the daily count starts again from 1; "Most ordered" keeps all-time counts
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	barkeep.Order(cross(cur), "ale")
	out := barkeep.Render("")
	println("day 2 count:", strings.Contains(out, "Orders today: 1\n"))
	println("day 2 most ordered:", strings.Contains(out, "Most ordered: ale (2)\n"))
}

// Output:
// {"name":"Barkeep","description":"A tiny tavern counter: read the menu, place an order. Example of a realm hanging out its Shingle.","version":"0.1.0","supportedInterfaces":[{"url":"https://shingle-tavern.fly.dev/a2a/gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":"https://github.com/safwaankira/shingle/ext/gno/v0","description":"Gno realm binding","required":false,"params":{"chainId":"dev","realmPath":"gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0","functions":[{"skill":"menu","function":"Menu","kind":"read","params":[]},{"skill":"order","function":"Order","kind":"write","params":[{"name":"item","type":"string"}]},{"skill":"recent_orders","function":"Orders","kind":"read","params":[]}]}}]},"defaultInputModes":["application/json","text/plain"],"defaultOutputModes":["application/json","text/markdown"],"skills":[{"id":"menu","name":"Menu","description":"List what the tavern serves, comma-separated.","tags":["read","gno"],"examples":["What is on the menu?"]},{"id":"order","name":"Order","description":"Order one item from the menu. Recorded on chain under your address.","tags":["write","gno"],"examples":["Order an ale"]},{"id":"recent_orders","name":"Recent orders","description":"The newest 20 orders as JSON: caller, item, height.","tags":["read","gno"],"examples":[]}]}
// ----
// # Barkeep
//
// **VERIFIED**
//
// > A tiny tavern counter: read the menu, place an order\. Example of a realm hanging out its Shingle\.
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Menu | read | Menu\(\) |
// | Order | write, you sign | Order\(item string\) |
// | Recent orders | read | Orders\(\) |
//
// Orders today: 0
//
// Most ordered: nothing yet
//
// ## How to adopt Shingle
//
// Import the package, build a card in `init`, render `:agent-card`:
//
// ```go
// import "gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
//
// var card *shingle.Card
//
// func init() {
// 	card = shingle.NewCard("Barkeep", "A tiny tavern counter.", "0.1.0",
// 		"gno.land/r/<you>/barkeep", "gnoland-1", "https://shingle-tavern.fly.dev")
// 	card.AddSkill(shingle.Skill{ID: "menu", Name: "Menu", Kind: shingle.Read, Function: "Menu",
// 		Description: "List what the tavern serves."})
// 	card.AddSkill(shingle.Skill{ID: "order", Name: "Order", Kind: shingle.Write, Function: "Order",
// 		Description: "Order one item from the menu.",
// 		Params:      []shingle.Param{{Name: "item", Type: "string"}}})
// }
//
// func Render(path string) string {
// 	if path == "agent-card" {
// 		return card.JSON()
// 	}
// 	return card.Sign("VERIFIED")
// }
// ```
//
// ----
// # Barkeep
//
// **VERIFIED**
//
// > A tiny tavern counter: read the menu, place an order\. Example of a realm hanging out its Shingle\.
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Menu | read | Menu\(\) |
// | Order | write, you sign | Order\(item string\) |
// | Recent orders | read | Orders\(\) |
//
// Orders today: 2
//
// Most ordered: ale (1)
//
// ## How to adopt Shingle
//
// Import the package, build a card in `init`, render `:agent-card`:
//
// ```go
// import "gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
//
// var card *shingle.Card
//
// func init() {
// 	card = shingle.NewCard("Barkeep", "A tiny tavern counter.", "0.1.0",
// 		"gno.land/r/<you>/barkeep", "gnoland-1", "https://shingle-tavern.fly.dev")
// 	card.AddSkill(shingle.Skill{ID: "menu", Name: "Menu", Kind: shingle.Read, Function: "Menu",
// 		Description: "List what the tavern serves."})
// 	card.AddSkill(shingle.Skill{ID: "order", Name: "Order", Kind: shingle.Write, Function: "Order",
// 		Description: "Order one item from the menu.",
// 		Params:      []shingle.Param{{Name: "item", Type: "string"}}})
// }
//
// func Render(path string) string {
// 	if path == "agent-card" {
// 		return card.JSON()
// 	}
// 	return card.Sign("VERIFIED")
// }
// ```
//
// ----
// [{"caller":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","item":"stew","height":123},{"caller":"g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh","item":"ale","height":123}]
// next day resets count: true
// day 2 count: true
// day 2 most ordered: true
