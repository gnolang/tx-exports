// Package home is a Phase 0 spike for Noren (tests T-3, T-4 and T-6): a private
// home realm under a registered nym name that stores its content as slots and
// renders the hub's tip block as a string.
package home

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/nym-noren001/spike/tiphub"
)

// owner is written into the generated source, so ownership never depends on
// who called init.
var owner = address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d")

// version changes between deploys so a redeploy is visible in Render.
const version = "1"

// slots holds the page content; it is reset by a redeploy.
var slots avl.Tree

// Set stores one slot. Only the owner may call it.
func Set(cur realm, key, value string) {
	if cur.Previous().Address() != owner {
		panic("only the page owner can edit this page")
	}
	slots.Set(key, value)
}

func slot(key, fallback string) string {
	if v := slots.Get(key); v != nil {
		return v.(string)
	}
	return fallback
}

// Render shows the page: content from slots, money blocks from the hub.
func Render(_ string) string {
	return ufmt.Sprintf("# %s\n\n%s\n\n_home version %s_", slot("name", "(no name yet)"), tiphub.PageBlocks(owner.String()), version)
}
