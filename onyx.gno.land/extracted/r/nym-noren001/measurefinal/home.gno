// Package home is a Noren page (暖簾), shown at gno.land/u/<name>. Its logic
// is in gno.land/p/nym-noren001/page/v0, stored once for every page; the
// Noren hub supplies the tips, goal, wishlist, supporters, ema wall and seals.
package measurefinal

import (
	"gno.land/p/nym-noren001/page/v0"

	"gno.land/r/nym-noren001/hub/v2"
)

const homePath = "gno.land/r/nym-noren001/measurefinal"

var owner = address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d") // noren:owner

// pg is never returned: only this realm can change it. Read it with
// vm/qeval "pg.Fields()".
var pg page.Page

func init() {
	// noren:content-begin
	pg = page.New(owner, homePath, "Noren 暖簾", "Little pages on gno.land: links, tips, goals and a wall of wishes.", "", "sakura", "Noren hub\thttps://gno.land/r/nym-noren001/hub/v2")
	// noren:content-end
}

// Set changes one field: name, bio, avatar, theme or links (owner only).
func Set(cur realm, key, value string) {
	pg.Set(callerOf(0, cur), key, value)
}

// Publish replaces the whole page (owner only). The Noren editor calls it.
func Publish(cur realm, name, bio, avatar, theme, links string) {
	pg.Publish(callerOf(0, cur), name, bio, avatar, theme, links)
}

func callerOf(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	return rlm.Previous().Address()
}

// Render shows the page; "edit" shows the owner's edit form.
func Render(path string) string {
	if path == "edit" {
		return pg.EditForm()
	}
	blocks := hub.PageBlocks(owner.String())
	if seals := hub.SealsOf(owner.String()); seals != "" {
		blocks += "\n" + seals
	}
	return pg.Render(blocks)
}
