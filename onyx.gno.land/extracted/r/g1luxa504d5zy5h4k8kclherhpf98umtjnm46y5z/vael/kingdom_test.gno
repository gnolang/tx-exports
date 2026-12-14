// These tests play the kingdom from outside, the way a wallet does: every
// call crosses into the realm from a user.
package vael_test

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/halls"
	"gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dan   = testutils.TestAddress("dan")
	boss  = address("g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z")
	hippo = "gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/hippodrome"
)

// skip moves the clock forward by secs (5 s a block). testing.SetRealm only
// holds for the frame that calls it, so each test sets its caller inline.
func skip(secs int64) {
	ctx := testing.GetContext()
	ctx.Height += secs/5 + 1
	ctx.Time = ctx.Time.Add(time.Duration(secs+5) * time.Second)
	testing.SetContext(ctx)
}

// field reads a number or string field from one of the realm's JSON views.
func field(json, key string) string {
	i := strings.Index(json, `"`+key+`":`)
	if i < 0 {
		panic("no field " + key + " in " + json)
	}
	rest := json[i+len(key)+3:]
	if strings.HasPrefix(rest, `"`) {
		return rest[1 : 1+strings.Index(rest[1:], `"`)]
	}
	end := strings.IndexAny(rest, ",}")
	return rest[:end]
}

func num(json, key string) int64 {
	n, err := strconv.ParseInt(field(json, key), 10, 64)
	if err != nil {
		panic(err)
	}
	return n
}

func seedOf(id int) uint32 { return uint32(num(vael.RoundJSON(id), "seed")) }

func dice(id int) []int {
	s := field(vael.RoundJSON(id), "dice")
	out := make([]int, 5)
	for i := range out {
		out[i] = int(s[i] - '0')
	}
	return out
}

func count(d []int, face int) int {
	n := 0
	for _, x := range d {
		if x == face {
			n++
		}
	}
	return n
}

func digits(b []byte) string {
	out := make([]byte, len(b))
	for i, x := range b {
		out[i] = '0' + x
	}
	return string(out)
}

func commitOf(secret string) string {
	s := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(s[:])
}

func books(t *testing.T) {
	held, owed := vael.Solvency()
	uassert.Equal(t, held, owed, "the kingdom's books")
}

func TestMint(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.Equal(t, int64(vael.FirstGold), vael.Claim(cross(cur)))
	urequire.Equal(t, int64(vael.FirstGold), vael.BalanceOf(alice))
	urequire.AbortsContains(t, cur, "the Mint is shut", func() { vael.Claim(cross(cur)) })
	skip(20 * 3600)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.Equal(t, int64(vael.DailyGold), vael.Claim(cross(cur)))
	urequire.Equal(t, "GOLD", vael.Symbol())
	for _, who := range []address{bob, carol, dan} {
		testing.SetRealm(testing.NewUserRealm(who))
		vael.Claim(cross(cur))
	}
	books(t)
}

func TestOnlyWallets(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/bot"))
	urequire.AbortsContains(t, cur, "straight from your wallet", func() { vael.Claim(cross(cur)) })
}

func TestNamesAndHouses(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "a-z, 0-9", func() { vael.SetName(cross(cur), "Alice!") })
	vael.SetName(cross(cur), "alice")
	urequire.AbortsContains(t, cur, "join a house first", func() { vael.Enter(cross(cur), halls.Cups) })
	urequire.AbortsContains(t, cur, "eight houses", func() { vael.Join(cross(cur), 8) })
	vael.Join(cross(cur), 2) // Velmont
	urequire.AbortsContains(t, cur, "already serve", func() { vael.Join(cross(cur), 3) })
	testing.SetRealm(testing.NewUserRealm(bob))
	vael.SetName(cross(cur), "bob")
	vael.Join(cross(cur), 0) // Ashveil
	testing.SetRealm(testing.NewUserRealm(carol))
	vael.Join(cross(cur), 2)
	urequire.Equal(t, int64(2), num(vael.PlayerJSON(carol), "house"))
}

func TestCupsJudgedOnChain(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := vael.BalanceOf(alice)
	id := vael.Enter(cross(cur), halls.Cups)
	urequire.Equal(t, "true", field(vael.RoundJSON(id), "judged"))
	urequire.Equal(t, before-20, vael.BalanceOf(alice))
	urequire.Equal(t, int64(18), num(vael.RealmJSON(), "pot")) // a tenth melted
	urequire.Equal(t, int64(20), vael.HouseFavour(2))
	// Claiming a win with the wrong moves gets nothing.
	wrong := halls.Solve(halls.Cups, seedOf(id))
	wrong[0] = (wrong[0] + 1) % 3
	urequire.False(t, vael.Finish(cross(cur), id, true, 100, digits(wrong)))
	urequire.Equal(t, int64(20), vael.HouseFavour(2))
	// Perfect play is proven and earns entry * grade / 100 more favour.
	id = vael.Enter(cross(cur), halls.Cups)
	urequire.True(t, vael.Finish(cross(cur), id, false, 0, digits(halls.Solve(halls.Cups, seedOf(id)))))
	urequire.Equal(t, int64(60), vael.HouseFavour(2))
	urequire.Equal(t, int64(60), vael.FavourOf(alice))
	urequire.Equal(t, int64(1), num(vael.RealmJSON(), "provenWins"))
	urequire.AbortsContains(t, cur, "no open round", func() { vael.Finish(cross(cur), id, true, 100, "") })
	books(t)
}

func TestSignalsAndLateRounds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	id := vael.Enter(cross(cur), halls.Signals)
	seed := seedOf(id)
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.AbortsContains(t, cur, "isn't yours", func() { vael.Finish(cross(cur), id, true, 100, "") })
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.True(t, vael.Finish(cross(cur), id, false, 0, digits(halls.Solve(halls.Signals, seed))))
	urequire.Equal(t, int64(40), vael.HouseFavour(0))
	// A round left open an hour may be closed by anyone, as lost.
	id = vael.Enter(cross(cur), halls.Signals)
	seed = seedOf(id)
	skip(3601)
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.False(t, vael.Finish(cross(cur), id, true, 100, digits(halls.Solve(halls.Signals, seed))))
	urequire.Equal(t, int64(60), vael.HouseFavour(0)) // the entry's favour only
	books(t)
}

func TestUnjudgedHallsTakeYourWord(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	fav := vael.HouseFavour(2)
	id := vael.Enter(cross(cur), 1) // the Axe Yard
	urequire.Equal(t, "false", field(vael.RoundJSON(id), "judged"))
	urequire.True(t, vael.Finish(cross(cur), id, true, 250, ""))
	urequire.Equal(t, fav+20, vael.HouseFavour(2), "the entry is favour; the word-of-honour win is not")
	urequire.Equal(t, int64(2), num(vael.PlayerJSON(carol), "hallsWon"))
}

func TestLibrary(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "stake 10 to 500", func() { vael.Stake(cross(cur), 5, commitOf("x")) })
	urequire.AbortsContains(t, cur, "64 hex", func() { vael.Stake(cross(cur), 100, "abc") })
	urequire.Equal(t, int64(1588), vael.Pays(1000, 1)) // 1000 * 7776/4651, less 5%
	urequire.Equal(t, int64(7387200), vael.Pays(1000, 5))
	wins := 0
	for i := 0; i < 12; i++ {
		secret := "alice-secret-" + strconv.Itoa(i)
		before := vael.BalanceOf(alice)
		id := vael.Stake(cross(cur), 50, commitOf(secret))
		urequire.Equal(t, before-50, vael.BalanceOf(alice))
		books(t)
		mine := dice(id)
		face := mine[0]
		have := count(mine, face)
		urequire.AbortsContains(t, cur, "later block", func() { vael.Bid(cross(cur), id, have+1, face, secret) })
		urequire.AbortsContains(t, cur, "doesn't match", func() { vael.Bid(cross(cur), id, have+1, face, "nope") })
		skip(5)
		testing.SetRealm(testing.NewUserRealm(alice))
		if vael.Bid(cross(cur), id, have+1, face, secret) {
			wins++
			urequire.Equal(t, before-50+vael.Pays(50, 1), vael.BalanceOf(alice))
		} else {
			urequire.Equal(t, before-50, vael.BalanceOf(alice))
		}
		books(t)
	}
	t.Logf("easy bids won: %d of 12", wins)
	// Walking out loses the wager to the bank.
	id := vael.Stake(cross(cur), 20, commitOf("walk"))
	bank := num(vael.RealmJSON(), "bank")
	urequire.False(t, vael.Finish(cross(cur), id, false, 0, ""))
	urequire.Equal(t, bank+19, num(vael.RealmJSON(), "bank"))
	books(t)
}

func TestSeals(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "won't seal", func() { vael.Seal(cross(cur), vael.SealMint) })
	vael.Seal(cross(cur), vael.SealGate)
	vael.Seal(cross(cur), vael.SealMint)
	vael.Seal(cross(cur), vael.SealBridge) // she won at the Cups
	urequire.AbortsContains(t, cur, "won't seal", func() { vael.Seal(cross(cur), vael.SealLighthouse) })
	urequire.AbortsContains(t, cur, "won't seal", func() { vael.Seal(cross(cur), vael.SealHippodrome) })
	urequire.AbortsContains(t, cur, "already", func() { vael.Seal(cross(cur), vael.SealGate) })
	urequire.Equal(t, int64(7), num(vael.PlayerJSON(alice), "seals"))
	books(t)
}

func TestOwnerAndHippodrome(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.AbortsContains(t, cur, "only the Hippodrome", func() { vael.MarkRaced(cross(cur), alice) })
	urequire.AbortsContains(t, cur, "only the Hippodrome", func() { vael.Collect(cross(cur), bob, 10) })
	urequire.AbortsContains(t, cur, "owner", func() { vael.SetEntry(cross(cur), 0, 1) })
	testing.SetRealm(testing.NewUserRealm(boss))
	vael.SetEntry(cross(cur), 0, 30)
	vael.SetHippodrome(cross(cur), hippo)
	urequire.AbortsContains(t, cur, "set already", func() { vael.SetHippodrome(cross(cur), "gno.land/r/x/y") })
	testing.SetRealm(testing.NewCodeRealm(hippo))
	vael.MarkRaced(cross(cur), bob)
	urequire.Equal(t, "true", field(vael.PlayerJSON(bob), "raced"))
}

func TestSeasonAndCrown(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dan))
	urequire.AbortsContains(t, cur, "season runs until", func() { vael.EndSeason(cross(cur)) })
	velmont := vael.HouseFavour(2)
	urequire.True(t, velmont > vael.HouseFavour(0))
	aliceFav := vael.FavourOf(alice)
	vael.AddToPot(cross(cur), 100)
	pot := num(vael.RealmJSON(), "pot")
	skip(72 * 3600)
	testing.SetRealm(testing.NewUserRealm(dan))
	urequire.Equal(t, 2, vael.EndSeason(cross(cur)))
	urequire.Equal(t, 2, vael.CurrentSeason())
	urequire.Equal(t, int64(0), num(vael.RealmJSON(), "pot"))
	books(t)
	// Alice and Carol share Velmont's crown by favour; Bob (Ashveil) gets nothing.
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.AbortsContains(t, cur, "no favour", func() { vael.ClaimCrown(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(alice))
	a := vael.ClaimCrown(cross(cur), 1)
	urequire.Equal(t, pot*aliceFav/velmont, a)
	urequire.AbortsContains(t, cur, "already", func() { vael.ClaimCrown(cross(cur), 1) })
	testing.SetRealm(testing.NewUserRealm(carol))
	c := vael.ClaimCrown(cross(cur), 1)
	urequire.True(t, a+c <= pot && a+c >= pot-1)
	books(t)
	// A new season: everyone swears again.
	urequire.AbortsContains(t, cur, "join a house first", func() { vael.Enter(cross(cur), 2) })
}

func TestPages(cur realm, t *testing.T) {
	home := vael.Render("")
	urequire.True(t, strings.Contains(home, "# The Kingdom of Vael"))
	urequire.True(t, strings.Contains(home, "Velmont takes the Ashen Throne"))
	urequire.True(t, strings.Contains(home, "balanced"))
	urequire.True(t, strings.Contains(vael.Render("player/"+alice.String()), "Bridge"))
	urequire.True(t, strings.Contains(vael.Render("season/1"), "House Velmont"))
	urequire.True(t, strings.Contains(vael.Render("house/2"), "House Velmont"))
	urequire.True(t, strings.Contains(vael.Render("house/99"), "No such house"))
	urequire.True(t, strings.Contains(vael.PlayerJSON(alice), `"name":"alice"`))
	urequire.True(t, strings.Contains(vael.CrownJSON(1, alice), `"claimed":true`))
	t.Log(home)
}
