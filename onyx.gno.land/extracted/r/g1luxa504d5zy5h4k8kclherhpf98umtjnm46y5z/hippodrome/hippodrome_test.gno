package hippodrome_test

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/chariot"
	"gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/hippodrome"
	"gno.land/r/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	boss  = address("g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z")
)

// skip moves the clock forward (5 s a block).
func skip(d time.Duration) {
	ctx := testing.GetContext()
	ctx.Height += int64(d/(5*time.Second)) + 1
	ctx.Time = ctx.Time.Add(d)
	testing.SetContext(ctx)
}

func books(t *testing.T) {
	h, o := vael.Solvency()
	urequire.Equal(t, h, o, "the kingdom's books")
	h, o = hippodrome.Solvency()
	urequire.Equal(t, h, o, "the Hippodrome's books")
}

func TestSetup(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	vael.Claim(cross(cur))
	vael.Join(cross(cur), 2)
	testing.SetRealm(testing.NewUserRealm(bob))
	vael.Claim(cross(cur))
	vael.Join(cross(cur), 5)
	testing.SetRealm(testing.NewUserRealm(carol))
	vael.Claim(cross(cur))
}

func TestARace(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	n := hippodrome.CallRace(cross(cur))
	urequire.Equal(t, 0, n)
	urequire.AbortsContains(t, cur, "isn't settled", func() { hippodrome.CallRace(cross(cur)) })
	urequire.AbortsContains(t, cur, "least bet", func() { hippodrome.Bet(cross(cur), n, 2, 5) })
	for h := 0; h < 8; h++ {
		hippodrome.Bet(cross(cur), n, h, 50) // alice backs every team: she can't lose it all
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	hippodrome.Bet(cross(cur), n, 5, 200)
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.AbortsContains(t, cur, "still open", func() { hippodrome.StartRace(cross(cur), n) })
	books(t)

	skip(91 * time.Second)
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.AbortsContains(t, cur, "betting has closed", func() { hippodrome.Bet(cross(cur), n, 1, 50) })
	seed := hippodrome.StartRace(cross(cur), n)
	urequire.AbortsContains(t, cur, "bet on the race", func() { hippodrome.Whip(cross(cur), n, 1) })
	urequire.AbortsContains(t, cur, "has started", func() { hippodrome.StartRace(cross(cur), n) })

	skip(2 * time.Second)
	testing.SetRealm(testing.NewUserRealm(bob))
	favBefore := vael.FavourOf(bob)
	tick := hippodrome.Whip(cross(cur), n, 5)
	urequire.True(t, tick >= 20 && tick <= 30, "two seconds in is about tick 21")
	urequire.Equal(t, favBefore+10, vael.FavourOf(bob), "a whip is favour")
	hippodrome.Whip(cross(cur), n, 5)
	hippodrome.Whip(cross(cur), n, 5)
	urequire.AbortsContains(t, cur, "three whips", func() { hippodrome.Whip(cross(cur), n, 5) })
	urequire.AbortsContains(t, cur, "still running", func() { hippodrome.Settle(cross(cur), n) })
	books(t)

	skip(41 * time.Second)
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.AbortsContains(t, cur, "too late", func() { hippodrome.Whip(cross(cur), n, 5) })
	win := hippodrome.Settle(cross(cur), n)
	urequire.AbortsContains(t, cur, "is settled", func() { hippodrome.Settle(cross(cur), n) })
	books(t)

	// Anyone can run the race again from the seed and whips and get the same result.
	race := hippodrome.RaceJSON(n)
	again := chariot.Run(seed, hippodrome.LapsOf(n), parseWhips(race))
	urequire.Equal(t, win, again.Order[0])
	urequire.True(t, strings.Contains(race, `"settled":true`))

	// Alice backed every team, so she always has a winning ticket.
	testing.SetRealm(testing.NewUserRealm(alice))
	before := vael.BalanceOf(alice)
	paid := hippodrome.ClaimRace(cross(cur), n)
	urequire.True(t, paid > 0)
	urequire.Equal(t, before+paid, vael.BalanceOf(alice))
	urequire.AbortsContains(t, cur, "nothing to claim", func() { hippodrome.ClaimRace(cross(cur), n) })
	if win != 5 {
		testing.SetRealm(testing.NewUserRealm(bob))
		urequire.AbortsContains(t, cur, "didn't win", func() { hippodrome.ClaimRace(cross(cur), n) })
	}
	books(t)
	urequire.True(t, num(vael.PlayerJSON(bob), "raced"))
	t.Log(hippodrome.Render(""))
}

func TestNextRaceAndNobodyOnTheWinner(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	n := hippodrome.CallRace(cross(cur))
	urequire.Equal(t, 1, n)
	urequire.Equal(t, 2, hippodrome.LapsOf(n))
	skip(91*time.Second + 41*time.Second)
	testing.SetRealm(testing.NewUserRealm(carol))
	hippodrome.Settle(cross(cur), n) // nobody bet: settle starts it and runs it
	urequire.True(t, strings.Contains(hippodrome.RaceJSON(n), `"payout":0`))
	books(t)
	urequire.True(t, strings.Contains(hippodrome.Render("race/1"), "wins."))
}

// parseWhips reads the "whips":[[tick,house],...] list from RaceJSON.
func parseWhips(json string) []chariot.Whip {
	i := strings.Index(json, `"whips":[`)
	rest := json[i+9:]
	rest = rest[:strings.Index(rest, "]]")+1]
	var out []chariot.Whip
	for _, pair := range strings.Split(strings.Trim(rest, "[]"), "],[") {
		if pair == "" {
			continue
		}
		parts := strings.Split(pair, ",")
		out = append(out, chariot.Whip{Tick: atoi(parts[0]), House: atoi(parts[1])})
	}
	return out
}

func atoi(s string) int {
	n := 0
	for i := 0; i < len(s); i++ {
		n = n*10 + int(s[i]-'0')
	}
	return n
}

func num(json, key string) bool {
	return strings.Contains(json, `"`+key+`":true`)
}

func TestFeed(t *testing.T) {
	f := hippodrome.FeedJSON()
	urequire.True(t, strings.HasPrefix(f, `[{"kind":"bet"`), f)
	urequire.True(t, strings.Contains(f, `"kind":"whip"`))
	urequire.True(t, strings.Contains(f, `"kind":"claim"`))
	b := vael.BoardJSON(1)
	urequire.True(t, strings.Contains(b, `"players":[{"address":"`+bob.String()), b)
}
