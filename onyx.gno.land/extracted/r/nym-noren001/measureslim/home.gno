// Package home is a Noren page (暖簾): one person's page on gno.land, shown at
// gno.land/u/<name>. Its logic lives in gno.land/p/nym-noren001/page/v0,
// stored on chain once for every page; this realm holds only the owner, the
// content and the entry points. The Noren hub supplies the tips, goal,
// wishlist, supporters, reactions, ema wall and seals.
//
// The Noren app fills in the module path, the owner and the first content,
// and deploys it as a private realm the owner can update.
package measureslim

import (
	"gno.land/p/nym-noren001/page/v0"

	"gno.land/r/nym-noren001/hub/v2"
)

// homePath is this realm's package path. The template generator replaces it.
const homePath = "gno.land/r/nym-noren001/measureslim"

// owner is the only address that can edit this page. The template generator
// writes it into the source, so ownership never depends on who called init.
var owner = address("g176nfw8ucuyrv7kpdzjqugx4zvuj8g2f8dwud5d") // noren:owner

// pg is never returned or exported: only this realm can reach it.
var pg page.Page

func init() {
	// noren:content-begin
	pg = page.New(owner, homePath, "Noren 暖簾", "Little pages on gno.land: links, tips, goals and a wall of wishes.", "", "sakura", "Noren hub\thttps://gno.land/r/nym-noren001/hub/v2")
	// noren:content-end
}

// Set changes one field of the page: name, bio, avatar, theme or links.
// Links are one per line, the label and URL separated by a tab.
func Set(cur realm, key, value string) {
	pg.Set(callerOf(0, cur), key, value)
}

// Publish replaces the whole page in one transaction. This is what the Noren
// editor calls.
func Publish(cur realm, name, bio, avatar, theme, links string) {
	pg.Publish(callerOf(0, cur), name, bio, avatar, theme, links)
}

// callerOf returns who called the crossing function rlm belongs to, after
// checking that rlm is that function's live realm.
func callerOf(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	return rlm.Previous().Address()
}

// Fields returns the page's stored content, for the Noren editor.
func Fields() (name, bio, avatar, theme, links string) {
	return pg.Fields()
}

// Manifest lists every field with the SHA-256 of its value, so the editor
// knows what to push after a redeploy.
func Manifest() string {
	return pg.Manifest()
}

// Owner returns the page owner's address.
func Owner() string {
	return owner.String()
}

// Card returns a compact card of this page for other realms to show.
func Card() string {
	return pg.Card()
}

// Render shows the page. "edit" shows the owner's edit form, which posts
// straight to this realm.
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
