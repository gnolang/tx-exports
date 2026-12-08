// This filetest does not cover validation or escaping; it runs the README example as a realm author would write it.

package main

import "gno.land/p/nym-mugam001/hints/v0"

var h = hints.New(
	hints.Func{
		Name:  "Sign",
		Label: "Sign the guestbook",
		Send:  hints.GNOT(),
		Params: []hints.Param{
			{Name: "message", Label: "Message", Example: "gm from Mugam", MaxLen: 280},
		},
	},
)

func MugamHints() string { return h.JSON() }

func main() {
	println(MugamHints())
}

// Output:
// {"version":1,"funcs":[{"name":"Sign","label":"Sign the guestbook","send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[{"name":"message","label":"Message","example":"gm from Mugam","maxLen":280}]}]}
