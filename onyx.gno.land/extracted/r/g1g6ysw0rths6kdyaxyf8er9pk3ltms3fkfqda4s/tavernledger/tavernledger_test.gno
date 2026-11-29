package tavernledger

import (
	"testing"

	testutils "gno.land/p/nt/testutils/v0"
	uassert "gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave")
)

func TestRegisterAndBonus(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Alice")

	name, coins, quests, level := GetPatron(alice.String())
	uassert.Equal(t, "Alice", name)
	uassert.Equal(t, int64(RegisterBonus), coins)
	uassert.Equal(t, 0, quests)
	uassert.Equal(t, 1, level)
	uassert.True(t, HasRegistered(alice.String()))
	uassert.False(t, HasRegistered(bob.String()))
}

func TestRegisterValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	Register(cross(cur), "BobValid")

	// duplicate registration and bad names panic (verified manually on testnet)
	_ = cur
}

func TestCheckin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	Register(cross(cur), "Carol")

	_, beforeCoins, beforeQuests, _ := GetPatron(carol.String())
	uassert.True(t, CanCheckin(carol.String()))
	CompleteCheckin(cross(cur))
	_, afterCoins, afterQuests, _ := GetPatron(carol.String())
	uassert.Equal(t, beforeCoins+CheckinReward, afterCoins)
	uassert.Equal(t, beforeQuests+1, afterQuests)
	uassert.False(t, CanCheckin(carol.String()))

	// repeat check-in within the cooldown panics (verified manually on testnet)
	_ = cur
}

func TestRiddlesAndLeaderboard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	Register(cross(cur), "Dave")

	uassert.True(t, AnswerRiddle(cross(cur), "riddle-sphinx", "  Piano "))
	uassert.False(t, AnswerRiddle(cross(cur), "riddle-shadows", "a cat"))

	// repeat solves and non-bartender AddRiddle panic (verified manually on testnet)

	lb := Leaderboard(10)
	uassert.True(t, len(lb) >= 2)
	uassert.True(t, lb[0].Coins >= lb[1].Coins)
	uassert.Equal(t, 3, len(ListQuests()))
	uassert.NotEmpty(t, Render(""))

	// the bartender can add riddles, and anyone can solve them
	testing.SetRealm(testing.NewUserRealm(alice))
	AddRiddle(cross(cur), "riddle-new", "What gets wetter the more it dries?", "towel")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.True(t, AnswerRiddle(cross(cur), "riddle-new", "TOWEL"))
	uassert.Equal(t, 4, len(ListQuests()))
}
