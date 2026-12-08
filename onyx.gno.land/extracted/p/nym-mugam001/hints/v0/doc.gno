// Package hints lets a realm describe its functions for people: a label and
// a description for each function and parameter, the coin a function
// accepts, the unit an amount is shown in, the allowed values, an example,
// and bounds. The chain's own function docs (vm/qdoc) carry none of this.
//
// A realm builds its hints once, in a package variable, and publishes them
// from a MugamHints function that any client can read with vm/qeval:
//
//	import "gno.land/p/nym-mugam001/hints/v0"
//
//	var h = hints.New(
//		hints.Func{
//			Name:  "Sign",
//			Label: "Sign the guestbook",
//			Send:  hints.GNOT(),
//			Params: []hints.Param{
//				{Name: "message", Label: "Message", Example: "gm from Mugam", MaxLen: 280},
//			},
//		},
//	)
//
//	func MugamHints() string { return h.JSON() }
//
// New panics on any hint that breaks a rule, so a realm with bad hints fails
// at deploy. Hints change only what people see. They never pick the realm,
// the function, the order of arguments or which coins are sent: a client
// takes those from the chain and matches hints to them by name.
//
// Status: v0, unaudited.
package hints
