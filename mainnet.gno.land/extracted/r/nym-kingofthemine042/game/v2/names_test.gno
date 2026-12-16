package game

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-kingofthemine042/players"
)

func TestFirstNames(cur realm, t *testing.T) {
	setup()
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	ana := testutils.TestAddress("name_ana")
	ben := testutils.TestAddress("name_ben")
	RecordMatch(cross(cur), 31, 0, 0, 0, -1, 1_000_000, 1_000_180, seatXP(ana, 0, 3, 2, 2, 160)+seatXP(ben, 1, 0, 1, 1, 160), "")
	anaID, _ := players.PlayerIDOf(ana)
	benID, _ := players.PlayerIDOf(ben)

	// Below NameLevel, a player keeps their number.
	testing.SetRealm(testing.NewUserRealm(ana))
	uassert.AbortsWithMessage(t, cur, "game: reach level 5 to choose your name", func() { SetName(cross(cur), "ana") })

	// At NameLevel, a player names themselves once.
	reach(ana, 500)
	SetName(cross(cur), "ana")
	info, _ := players.Player(anaID)
	uassert.Equal(t, "ana", info.Name)
	uassert.AbortsWithMessage(t, cur, "players: this player has a name already; a new one is bought in the shop", func() {
		SetName(cross(cur), "queen")
	})

	// The game server names a player who saved their card in the app, with the same checks.
	uassert.AbortsWithMessage(t, cur, "game: only the game server saves a card", func() { SetNameFor(cross(cur), ben, "ben") })
	testing.SetRealm(testing.NewUserRealm(serverAddr))
	uassert.AbortsWithMessage(t, cur, "game: reach level 5 to choose your name", func() { SetNameFor(cross(cur), ben, "ben") })
	reach(ben, 500)
	uassert.AbortsWithMessage(t, cur, "players: this name is taken", func() { SetNameFor(cross(cur), ben, "ana") })
	SetNameFor(cross(cur), ben, "ben")
	info, _ = players.Player(benID)
	uassert.Equal(t, "ben", info.Name)

	uassert.AbortsWithMessage(t, cur, "game: sign in to choose a name", func() {
		SetNameFor(cross(cur), testutils.TestAddress("name_nobody"), "nobody")
	})
}
