package tavernbrawl

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// Tests share package state and run in file order.

func TestMintHero(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := MintHero(cross(cur), "Grimbold")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, HeroCount())
	uassert.Equal(t, 1, HeroIDOf(alice))

	h := getHero(id)
	urequire.True(t, h != nil, "hero stored")
	uassert.Equal(t, "Grimbold", h.Name)
	uassert.Equal(t, StartRating, h.Rating)
	uassert.True(t, h.Stats.HP >= 80 && h.Stats.HP <= 120, "HP in range")
	uassert.True(t, h.Stats.Attack >= 10 && h.Stats.Attack <= 20, "ATK in range")
	uassert.True(t, h.Stats.Defense >= 5 && h.Stats.Defense <= 15, "DEF in range")
	uassert.True(t, h.Stats.Speed >= 1 && h.Stats.Speed <= 10, "SPD in range")

	// The GRC721 ledger agrees on ownership.
	owner, err := NFT().OwnerOf("1")
	urequire.NoError(t, err)
	uassert.Equal(t, alice, owner)
	bal, _ := NFT().BalanceOf(alice)
	uassert.Equal(t, int64(1), bal)
}

func TestMintRules(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "you already own a hero", func() {
		MintHero(cross(cur), "Again")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "invalid name: use 1-20 letters, digits, spaces, '-' or '_'", func() {
		MintHero(cross(cur), "<script>")
	})
	uassert.AbortsWithMessage(t, cur, "invalid name: use 1-20 letters, digits, spaces, '-' or '_'", func() {
		MintHero(cross(cur), "")
	})
	uassert.Equal(t, 2, MintHero(cross(cur), "Bram_the_Bold"))
}

func TestSimulateDeterministic(t *testing.T) {
	a := Stats{HP: 100, Attack: 15, Defense: 10, Speed: 5}
	b := Stats{HP: 110, Attack: 12, Defense: 12, Speed: 7}
	r1, w1 := Simulate(a, b, 42)
	r2, w2 := Simulate(a, b, 42)
	uassert.Equal(t, w1, w2)
	urequire.Equal(t, len(r1), len(r2))
	for i := range r1 {
		uassert.True(t, r1[i] == r2[i], "round mismatch")
	}
	// Faster defender strikes first.
	uassert.Equal(t, 1, r1[0].Attacker)
	// Fight ends with the loser at 0 HP or at the round cap.
	last := r1[len(r1)-1]
	uassert.True(t, last.HPLeft[1-w1] == 0 || len(r1) == MaxRounds, "fight ended properly")
}

func TestSimulateStrongerUsuallyWins(t *testing.T) {
	strong := Stats{HP: 120, Attack: 20, Defense: 15, Speed: 10}
	weak := Stats{HP: 80, Attack: 10, Defense: 5, Speed: 1}
	wins := 0
	for seed := uint64(1); seed <= 20; seed++ {
		if _, w := Simulate(strong, weak, seed); w == 0 {
			wins++
		}
	}
	uassert.Equal(t, 20, wins)
}

func TestChallenge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "mint a hero first", func() {
		Challenge(cross(cur), 1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "you cannot fight yourself", func() {
		Challenge(cross(cur), 1)
	})
	uassert.AbortsWithMessage(t, cur, "opponent hero not found", func() {
		Challenge(cross(cur), 99)
	})

	testing.SkipHeights(ChallengeCooldown)
	bid := Challenge(cross(cur), 2)
	uassert.Equal(t, 1, bid)
	uassert.Equal(t, 1, BattleCount())

	bt := getBattle(bid)
	urequire.True(t, bt != nil, "battle stored")
	uassert.True(t, bt.WinnerID == 1 || bt.WinnerID == 2, "winner is a participant")
	uassert.True(t, VerifyBattle(bid), "battle replays identically")

	a, b := getHero(1), getHero(2)
	uassert.Equal(t, 1, a.Wins+a.Losses)
	uassert.Equal(t, 1, b.Wins+b.Losses)
	uassert.Equal(t, 2*StartRating, a.Rating+b.Rating) // zero-sum rating

	// Cooldown: Alice cannot immediately challenge again.
	uassert.AbortsWithMessage(t, cur, "your hero is catching their breath, wait a few blocks", func() {
		Challenge(cross(cur), 2)
	})
	testing.SkipHeights(ChallengeCooldown)
	uassert.Equal(t, 2, Challenge(cross(cur), 2))
}

func TestLeaderboard(t *testing.T) {
	top := Leaderboard(10)
	urequire.Equal(t, 2, len(top))
	uassert.True(t, top[0].Rating >= top[1].Rating, "sorted by rating")
}

func TestRender(t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "data:image/svg+xml;base64,"), "banner svg")
	uassert.True(t, strings.Contains(home, "Leaderboard"), "leaderboard heading")
	uassert.True(t, strings.Contains(home, "Grimbold"), "hero listed")
	uassert.True(t, strings.Contains(home, "Bram\\_the\\_Bold"), "underscores escaped")
	uassert.True(t, strings.Contains(home, `<gno-form exec="MintHero">`), "mint form")

	hero := Render("hero/1")
	uassert.True(t, strings.Contains(hero, "# Grimbold"), "hero page")
	uassert.True(t, strings.Contains(hero, "data:image/svg+xml;base64,"), "hero card svg")

	battle := Render("battle/1")
	uassert.True(t, strings.Contains(battle, "replay verified"), "battle verified")

	uassert.True(t, strings.Contains(Render("hero/999"), "Hero not found"), "missing hero")
	uassert.True(t, strings.Contains(Render("nope"), "Not found"), "unknown path")
}

func TestHeroJSON(t *testing.T) {
	h := getHero(1)
	js := HeroJSON(1)
	uassert.True(t, strings.HasPrefix(js, `{"ID":1,"Name":"Grimbold","Class":"`+h.Class+`","Owner":"`+alice.String()+`"`), "hero header: "+js)
	uassert.True(t, strings.Contains(js, `"Stats":{"HP":`+strconv.Itoa(h.Stats.HP)+`,"Attack":`+strconv.Itoa(h.Stats.Attack)+
		`,"Defense":`+strconv.Itoa(h.Stats.Defense)+`,"Speed":`+strconv.Itoa(h.Stats.Speed)+`}`), "stats")
	uassert.True(t, strings.Contains(js, `"Wins":`+strconv.Itoa(h.Wins)+`,"Losses":`+strconv.Itoa(h.Losses)+`,"Rating":`+strconv.Itoa(h.Rating)), "record")
	uassert.True(t, strings.HasSuffix(js, "}"), "closed object")
	uassert.Equal(t, "", HeroJSON(999))
	uassert.Equal(t, "", HeroJSON(0))
}

func TestBattleJSON(t *testing.T) {
	b := getBattle(1)
	js := BattleJSON(1)
	uassert.True(t, strings.HasPrefix(js, `{"id":1,"height":`), "battle header: "+js)
	uassert.True(t, strings.Contains(js, `"seed":"`+strconv.FormatUint(b.Seed, 10)+`"`), "seed as decimal string")
	uassert.True(t, strings.Contains(js, `"challengerId":1,"defenderId":2,"snapshot":[{"HP":`), "ids + snapshot")
	uassert.True(t, strings.Contains(js, `"winnerId":`+strconv.Itoa(b.WinnerID)), "winnerId")
	uassert.True(t, strings.Contains(js, `"ratingDelta":`+strconv.Itoa(b.RatingDelta)), "ratingDelta")
	uassert.True(t, strings.Contains(js, `"rounds":[{"attacker":`), "rounds")
	uassert.Equal(t, len(b.Rounds), strings.Count(js, `"attacker":`))
	uassert.True(t, strings.HasSuffix(js, "]}"), "closed object")
	uassert.Equal(t, "", BattleJSON(999))
}

func TestJSONString(t *testing.T) {
	uassert.Equal(t, `"plain"`, jsonString("plain"))
	uassert.Equal(t, `"a\"b\\c\nd\u0001"`, jsonString("a\"b\\c\nd\x01"))
}
