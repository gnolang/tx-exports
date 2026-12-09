// Does not cover the hints package's own rules or escaping (its own tests do); it checks what this realm publishes.

package guestbook

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
	"gno.land/p/onbloc/json/v0"
)

// wantHints is written by hand from the format in the hints README, not
// copied from the output.
const wantHints = `{"version":1,"funcs":[` +
	`{"name":"Sign","label":"Sign the guestbook","description":"Adds your message to the guestbook. Sending GNOT is optional: whatever you send is kept as a tip for the owner.","send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[{"name":"message","label":"Message","description":"What you want to say: up to 280 characters, on one line.","example":"gm from the Mugam guestbook"}]},` +
	`{"name":"Withdraw","label":"Withdraw tips","description":"Sends every tip not yet withdrawn to the owner. Only the owner can call it, directly from their own account."},` +
	`{"name":"Sweep","label":"Sweep stray coins","description":"Sends the owner any GNOT that reached the guestbook without a Sign call, such as a plain transfer. Tips are never touched. Only the owner can call it, directly from their own account."},` +
	`{"name":"Entry","label":"Read one entry","description":"Returns an entry's author, message, tip in ugnot and block height.","params":[{"name":"id","label":"Entry number","description":"The number Sign returned. Entries are numbered from 1.","example":"1","min":"1"}]}` +
	`]}`

func key(t *testing.T, n *json.Node, k string) *json.Node {
	t.Helper()
	v, err := n.GetKey(k)
	urequire.NoError(t, err, k)
	return v
}

func text(t *testing.T, n *json.Node) string {
	t.Helper()
	s, err := n.GetString()
	urequire.NoError(t, err)
	return s
}

func TestMugamHintsParsesAndNamesFuncs(t *testing.T) {
	root, err := json.Unmarshal([]byte(MugamHints()))
	urequire.NoError(t, err)
	urequire.True(t, root.IsObject())

	version, err := key(t, root, "version").GetNumeric()
	urequire.NoError(t, err)
	uassert.Equal(t, float64(1), version)

	funcs, err := key(t, root, "funcs").GetArray()
	urequire.NoError(t, err)
	var names []string
	for _, f := range funcs {
		names = append(names, text(t, key(t, f, "name")))
	}
	uassert.Equal(t, "Sign Withdraw Sweep Entry", strings.Join(names, " "))

	sign := funcs[0]
	uassert.Equal(t, "ugnot", text(t, key(t, key(t, sign, "send"), "base")))
	signParams, err := key(t, sign, "params").GetArray()
	urequire.NoError(t, err)
	uassert.Equal(t, "message", text(t, key(t, signParams[0], "name")))
	uassert.True(t, strings.Contains(text(t, key(t, sign, "description")), "optional"))

	uassert.True(t, strings.Contains(text(t, key(t, funcs[1], "description")), "Only the owner"))

	uassert.Equal(t, "Sweep stray coins", text(t, key(t, funcs[2], "label")))
	sweepDesc := text(t, key(t, funcs[2], "description"))
	uassert.True(t, strings.Contains(sweepDesc, "Only the owner"), sweepDesc)
	uassert.True(t, strings.Contains(sweepDesc, "Tips are never touched"), sweepDesc)

	entryParams, err := key(t, funcs[3], "params").GetArray()
	urequire.NoError(t, err)
	uassert.Equal(t, "id", text(t, key(t, entryParams[0], "name")))
	uassert.Equal(t, "1", text(t, key(t, entryParams[0], "min")))
}

// maxLen counts bytes, so a client enforcing it would refuse a valid message
// of 280 characters that take more than one byte each.
func TestMugamHintsMessageHasNoMaxLen(t *testing.T) {
	root, err := json.Unmarshal([]byte(MugamHints()))
	urequire.NoError(t, err)
	funcs, err := key(t, root, "funcs").GetArray()
	urequire.NoError(t, err)
	params, err := key(t, funcs[0], "params").GetArray()
	urequire.NoError(t, err)
	message := params[0]
	uassert.Equal(t, "message", text(t, key(t, message, "name")))
	_, err = message.GetKey("maxLen")
	uassert.Error(t, err, "the message hint must not carry maxLen")
	uassert.False(t, strings.Contains(MugamHints(), "maxLen"))
	uassert.True(t, strings.Contains(text(t, key(t, message, "description")), "up to 280 characters"))
}

func TestMugamHintsGolden(t *testing.T) {
	uassert.Equal(t, wantHints, MugamHints())
}
