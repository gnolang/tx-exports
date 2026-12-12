// Package home is a Noren page (暖簾), shown at gno.land/u/<name>. Its logic
// is in gno.land/p/nym-noren001/page/v4, stored once for every page; the
// Noren hub supplies the tips, goal, wishlist, supporters, ema wall and seals.
package home

import (
	"chain/runtime/unsafe"

	"gno.land/p/nym-noren001/blocks/v1"
	"gno.land/p/nym-noren001/page/v4"

	"gno.land/r/nym-noren001/hub/v6"
)

const homePath = "gno.land/r/nym-norenfan001/home"

var owner = address("g15xvy5ahp06k54q3acne7z4vlsee9h6ec2yf8ey") // noren:owner

// pg is never returned, and its edit methods check the live caller
// themselves. Read it with vm/qeval "pg.Fields()".
var pg page.Page

// hide lists the hub blocks this page does not show, such as "goal,ema"
// (blocks.Keys). Their data stays on the hub. Read it with vm/qeval "hide".
var hide string

func init() {
	// Only the owner brings their page to life, and only at its own path. A page
	// naming someone else as its owner would show that person's supporters and
	// seals beside the deployer's links (audit PAGE-1). init runs as the
	// deployer, including when a parked package is enabled later (gno.land ADR
	// pr6088, section 4; onyx's release, keeper_inert.go). The caller is empty
	// only when no transaction deploys the package at all: the test runner.
	if caller := unsafe.OriginCaller(); caller != "" && caller != owner {
		panic("a Noren page is deployed by its owner")
	}
	if unsafe.CurrentRealm().PkgPath() != homePath {
		panic("a Noren page lives at its owner's home path")
	}
	// noren:content-begin
	pg = page.New(owner, homePath, "Noren demo page", "Tiny gnomes, drawn weekly. Quick edit at 09:06 UTC.", "", "matcha", "Noren on gno.land\thttps://onyx.testnets.gno.land/u/nym-noren001\ngno.land docs\thttps://docs.gno.land\tLearn\t\nAdena wallet\thttps://adena.app\tLearn\t", "github\thttps://github.com/gnolang", "cards")
	hide = "reacts,ema"
	// noren:content-end
	// The hidden list is checked here as SetBlocks checks it later (audit PAGE-4).
	if _, err := blocks.Parse(hide); err != nil {
		panic("blocks: " + err.Error())
	}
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

// SetBlocks chooses which hub blocks the page hides (owner only): block keys
// separated by commas, or "" to show them all.
func SetBlocks(cur realm, list string) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if cur.Previous().Address() != pg.Owner() {
		panic(page.ErrNotOwner)
	}
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic(page.ErrCoins)
	}
	if _, err := blocks.Parse(list); err != nil {
		panic("blocks: " + err.Error())
	}
	hide = list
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
	md := hub.PageBlocks(owner.String())
	if seals := hub.SealsOf(owner.String()); seals != "" {
		md += "\n" + seals
	}
	return pg.Render(blocks.Filter(md, hide))
}
