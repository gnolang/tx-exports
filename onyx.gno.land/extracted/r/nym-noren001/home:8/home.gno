// Package home is a Noren page (暖簾), shown at gno.land/u/<name>. Its logic
// is in gno.land/p/nym-noren001/page/v3, stored once for every page; the
// Noren hub supplies the tips, goal, wishlist, supporters, ema wall and seals.
package home

import (
	"gno.land/p/nym-noren001/page/v3"

	"gno.land/r/nym-noren001/hub/v4"
)

const homePath = "gno.land/r/nym-noren001/home"

var owner = address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d") // noren:owner

// pg is never returned, and its edit methods check the live caller
// themselves. Read it with vm/qeval "pg.Fields()".
var pg page.Page

func init() {
	// noren:content-begin
	pg = page.New(owner, homePath, "Noren 暖簾", "Little pages on gno.land: links, tips, goals and a wall of wishes.", "", "sakura", "Noren hub\thttps://gno.land/r/nym-noren001/hub/v4", "", "")
	// noren:content-end
}

// Set changes one field: name, bio, avatar, theme, links, social or layout
// (owner only).
func Set(cur realm, key, value string) {
	pg.Set(0, cur, key, value)
}

// Publish replaces the whole page (owner only). The Noren editor calls it.
func Publish(cur realm, name, bio, avatar, theme, links, social, layout string) {
	pg.Publish(0, cur, name, bio, avatar, theme, links, social, layout)
}

// Card is a compact card of this page (photo, name, curtain, bio, social
// links and a link to the page), for clients reading it with vm/qeval. This
// realm is private, so other realms cannot import it: they show the same card
// from the Noren hub, hub.Card(<owner address>).
func Card() string {
	return pg.Card()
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
