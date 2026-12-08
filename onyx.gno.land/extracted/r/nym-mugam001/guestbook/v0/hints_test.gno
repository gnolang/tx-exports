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
	`{"name":"Sign","label":"Sign the guestbook","description":"Adds your message to the guestbook. Sending GNOT is optional: whatever you send is kept as a tip for the owner.","send":{"display":"GNOT","base":"ugnot","decimals":6},"params":[{"name":"message","label":"Message","description":"What you want to say, 1 to 280 characters on one line.","example":"gm from the Mugam guestbook","maxLen":280}]},` +
	`{"name":"Withdraw","label":"Withdraw tips","description":"Sends every tip not yet withdrawn to the owner. Only the owner can call it, directly from their own account."},` +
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
	uassert.Equal(t, "Sign Withdraw Entry", strings.Join(names, " "))

	sign := funcs[0]
	uassert.Equal(t, "ugnot", text(t, key(t, key(t, sign, "send"), "base")))
	signParams, err := key(t, sign, "params").GetArray()
	urequire.NoError(t, err)
	uassert.Equal(t, "message", text(t, key(t, signParams[0], "name")))
	maxLen, err := key(t, signParams[0], "maxLen").GetNumeric()
	urequire.NoError(t, err)
	uassert.Equal(t, float64(280), maxLen)
	uassert.True(t, strings.Contains(text(t, key(t, sign, "description")), "optional"))

	uassert.True(t, strings.Contains(text(t, key(t, funcs[1], "description")), "Only the owner"))

	entryParams, err := key(t, funcs[2], "params").GetArray()
	urequire.NoError(t, err)
	uassert.Equal(t, "id", text(t, key(t, entryParams[0], "name")))
	uassert.Equal(t, "1", text(t, key(t, entryParams[0], "min")))
}

func TestMugamHintsGolden(t *testing.T) {
	uassert.Equal(t, wantHints, MugamHints())
}
