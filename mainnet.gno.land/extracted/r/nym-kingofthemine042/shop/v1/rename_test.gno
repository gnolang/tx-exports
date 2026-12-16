package shop

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-kingofthemine042/players"
)

const gameRealmPath = "gno.land/r/nym-kingofthemine042/game/v2"

func TestRename(cur realm, t *testing.T) {
	reset()
	carol := testutils.TestAddress("rename_carol")
	dan := testutils.TestAddress("rename_dan")
	// Carol has a first name, which the game realm gives; Dan has none yet.
	testing.SetRealm(testing.NewCodeRealm(gameRealmPath))
	carolID := players.PlayerOf(cross(cur), carol)
	players.SetFirstName(cross(cur), carolID, "carol")
	players.PlayerOf(cross(cur), dan)

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "shop: a new name costs 400 diamonds; you have 0", func() {
		Rename(cross(cur), "queen")
	})
	credit(ownersOf(carol), 500)
	Rename(cross(cur), "queen")
	info, _ := players.Player(carolID)
	uassert.Equal(t, "queen", info.Name)
	uassert.Equal(t, int64(100), DiamondsOf(carol))

	// The game server renames a player who asked in the app, with their diamonds.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the game server can do this", func() {
		RenameFor(cross(cur), carol, "carol")
	})
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	credit(ownersOf(carol), 300)
	RenameFor(cross(cur), carol, "carol")
	info, _ = players.Player(carolID)
	uassert.Equal(t, "carol", info.Name)
	uassert.Equal(t, int64(0), DiamondsOf(carol))
	// A first name is not bought: it is chosen on the card, at the level the game realm asks for.
	credit(ownersOf(dan), 400)
	uassert.AbortsWithMessage(t, cur, "players: this player has no name yet", func() {
		RenameFor(cross(cur), dan, "dan")
	})
	uassert.AbortsWithMessage(t, cur, "shop: sign in to change your name", func() {
		RenameFor(cross(cur), testutils.TestAddress("rename_nobody"), "nobody")
	})
	uassert.AbortsWithMessage(t, cur, "shop: invalid address", func() {
		RenameFor(cross(cur), "nope", "nobody")
	})

	// The admin sets the price; 0 stops the sale.
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "shop: only the admin can do this", func() {
		SetRenamePrice(cross(cur), 100)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	SetRenamePrice(cross(cur), 0)
	uassert.True(t, strings.Contains(CatalogJSON(""), `"rename":0,`))
	uassert.True(t, strings.Contains(Render(""), "New names are not for sale right now."))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "shop: new names are not for sale", func() {
		Rename(cross(cur), "queen")
	})
}
