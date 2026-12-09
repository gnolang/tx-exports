// Package home is a Noren page (暖簾), shown at gno.land/u/<name>. Its logic
// is in gno.land/p/nym-noren001/page/v1, stored once for every page; the
// Noren hub supplies the tips, goal, wishlist, supporters, ema wall and seals.
package home

import (
	"gno.land/p/nym-noren001/page/v1"

	"gno.land/r/nym-noren001/hub/v3"
)

const homePath = "gno.land/r/nym-norenfan001/home"

var owner = address("g15xvy5ahp06k54q3acne7z4vlsee9h6ec2yf8ey") // noren:owner

// pg is never returned, and its edit methods check the live caller
// themselves. Read it with vm/qeval "pg.Fields()".
var pg page.Page

func init() {
	// noren:content-begin
	pg = page.New(owner, homePath, "Fan Test 暖簾", "Tiny gnomes, drawn weekly. Edited in J2 at 2026-12-09T20:06Z.", "https://avatars.githubusercontent.com/u/1?v=4", "matcha", "My zine 暖簾\thttps://example.com/zine\nShop\thttps://shop.example.com\nyoutube.com\thttps://youtube.com/@noren")
	// noren:content-end
}

// Set changes one field: name, bio, avatar, theme or links (owner only).
func Set(cur realm, key, value string) {
	pg.Set(0, cur, key, value)
}

// Publish replaces the whole page (owner only). The Noren editor calls it.
func Publish(cur realm, name, bio, avatar, theme, links string) {
	pg.Publish(0, cur, name, bio, avatar, theme, links)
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
