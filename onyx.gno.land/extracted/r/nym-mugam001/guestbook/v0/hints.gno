package guestbook

import "gno.land/p/nym-mugam001/hints/v0"

// guestbookHints is built once, when the realm is deployed. hints.New panics
// on a broken hint, so bad hints stop the deploy instead of reaching a client.
var guestbookHints = hints.New(
	hints.Func{
		Name:        "Sign",
		Label:       "Sign the guestbook",
		Description: "Adds your message to the guestbook. Sending GNOT is optional: whatever you send is kept as a tip for the owner.",
		Send:        hints.GNOT(),
		Params: []hints.Param{{
			Name:        "message",
			Label:       "Message",
			Description: "What you want to say, 1 to 280 characters on one line.",
			Example:     "gm from the Mugam guestbook",
			MaxLen:      280,
		}},
	},
	hints.Func{
		Name:        "Withdraw",
		Label:       "Withdraw tips",
		Description: "Sends every tip not yet withdrawn to the owner. Only the owner can call it, directly from their own account.",
	},
	hints.Func{
		Name:        "Entry",
		Label:       "Read one entry",
		Description: "Returns an entry's author, message, tip in ugnot and block height.",
		Params: []hints.Param{{
			Name:        "id",
			Label:       "Entry number",
			Description: "The number Sign returned. Entries are numbered from 1.",
			Example:     "1",
			Min:         "1",
		}},
	},
)

// MugamHints returns this realm's hints as JSON, format version 1 of
// gno.land/p/nym-mugam001/hints/v0: labels, descriptions and examples for
// Sign, Withdraw and Entry, and the coin Sign accepts. Clients read it with
// vm/qeval and match each hint to a function or parameter by name.
func MugamHints() string {
	return guestbookHints.JSON()
}
