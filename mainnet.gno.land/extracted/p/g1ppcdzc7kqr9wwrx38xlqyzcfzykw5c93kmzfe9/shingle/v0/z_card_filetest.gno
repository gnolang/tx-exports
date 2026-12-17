// PKGPATH: gno.land/r/test
package test

import "gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"

func main() {
	c := shingle.NewCard(
		"Barkeep",
		"A tiny tavern \"menu\" realm | ask for the menu, or order a drink.",
		"0.1.0",
		"gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0",
		"gnoland-1",
		"https://shingle-tavern.fly.dev",
	)
	c.AddSkill(shingle.Skill{
		ID:          "menu",
		Name:        "Menu",
		Description: "List what the tavern serves today.",
		Tags:        []string{"tavern"},
		Examples:    []string{"What is on the menu?"},
		Kind:        shingle.Read,
		Function:    "Menu",
	})
	c.AddSkill(shingle.Skill{
		ID:          "order",
		Name:        "Order",
		Description: "Record an order for one item.",
		Examples:    []string{"Order an ale"},
		Kind:        shingle.Write,
		Function:    "Order",
		Params:      []shingle.Param{{Name: "item", Type: "string"}},
	})
	println(c.JSON())
	println(c.Sign("VERIFIED"))
}

// Output:
// {"name":"Barkeep","description":"A tiny tavern \"menu\" realm | ask for the menu, or order a drink.","version":"0.1.0","supportedInterfaces":[{"url":"https://shingle-tavern.fly.dev/a2a/gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":"https://github.com/safwaankira/shingle/ext/gno/v0","description":"Gno realm binding","required":false,"params":{"chainId":"gnoland-1","realmPath":"gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/barkeep/v0","functions":[{"skill":"menu","function":"Menu","kind":"read","params":[]},{"skill":"order","function":"Order","kind":"write","params":[{"name":"item","type":"string"}]}]}}]},"defaultInputModes":["application/json","text/plain"],"defaultOutputModes":["application/json","text/markdown"],"skills":[{"id":"menu","name":"Menu","description":"List what the tavern serves today.","tags":["tavern","read","gno"],"examples":["What is on the menu?"]},{"id":"order","name":"Order","description":"Record an order for one item.","tags":["write","gno"],"examples":["Order an ale"]}]}
// # Barkeep
//
// **VERIFIED**
//
// > A tiny tavern "menu" realm | ask for the menu, or order a drink\.
//
// ## Menu
//
// | Skill | Kind | Function |
// | --- | --- | --- |
// | Menu | read | Menu\(\) |
// | Order | write, you sign | Order\(item string\) |
