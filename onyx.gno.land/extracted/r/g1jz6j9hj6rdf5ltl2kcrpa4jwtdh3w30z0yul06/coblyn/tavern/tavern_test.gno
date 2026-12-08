package tavern

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	eco "gno.land/p/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/miner/v2"
	miner "gno.land/r/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/miner/v2"
)

var (
	admin = address("g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06")
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func TestTitlesCoverEveryBadge(t *testing.T) {
	uassert.Equal(t, len(eco.Badges), len(Titles))
	seen := map[string]bool{}
	for i, b := range eco.Badges {
		uassert.Equal(t, Titles[i], TitleOf(b.Name))
		uassert.False(t, seen[Titles[i]], "duplicate title "+Titles[i])
		seen[Titles[i]] = true
	}
	uassert.Equal(t, Newcomer, TitleOf(""))
	uassert.Equal(t, Newcomer, TitleOf("Nonsense"))
}

func TestField(t *testing.T) {
	js := `{"season":3,"projection":1234,"badge":"Silver","final":false}`
	uassert.Equal(t, "3", field(js, "season"))
	uassert.Equal(t, "1234", field(js, "projection"))
	uassert.Equal(t, `"Silver"`, field(js, "badge"))
	uassert.Equal(t, "false", field(js, "final"))
	uassert.Equal(t, "", field(js, "missing"))
}

// The tavern reads the live Coblyn realm: a season is opened, alice joins,
// and her result and title come from miner.PlayerSeason.
func TestReadsCoblyn(cur realm, t *testing.T) {
	uassert.Equal(t, "", Title(alice))
	uassert.True(t, strings.Contains(Render(alice.String()), "Not a Coblyn player yet"))

	testing.SetRealm(testing.NewUserRealm(admin))
	miner.Start(cross(cur), time.Now().UnixMilli()+1000)
	testing.SkipHeights(2)

	testing.SetRealm(testing.NewUserRealm(alice))
	miner.Join(cross(cur))

	r, ok := ResultOf(alice)
	uassert.True(t, ok)
	uassert.Equal(t, 1, r.Season)
	uassert.False(t, r.Final)
	uassert.Equal(t, `{"season":1,"projection":`+itoa64(r.Projection)+`,"badge":"`+r.Badge+`","final":false`,
		miner.PlayerSeason(alice)[:len(`{"season":1,"projection":`+itoa64(r.Projection)+`,"badge":"`+r.Badge+`","final":false`)])
	uassert.Equal(t, TitleOf(r.Badge), Title(alice))

	page := Render("")
	uassert.True(t, strings.Contains(page, "## Season 1"), page)
	uassert.True(t, strings.Contains(page, "1 farms"), page)
	uassert.True(t, strings.Contains(page, "The wall is waiting"), page)
	uassert.True(t, strings.Contains(Render(alice.String()), "Coblyn season 1"))
	uassert.True(t, strings.Contains(Render("nope"), "Not an address"))

	// A player without a badge cannot sign; a stranger neither.
	if r.Badge == "" {
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsContains(t, cur, "a badge is needed", func() { Sign(cross(cur)) })
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "play Coblyn first", func() { Sign(cross(cur)) })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/proxy"))
	uassert.AbortsContains(t, cur, "directly from a wallet", func() { Sign(cross(cur)) })
	uassert.Equal(t, 0, Signatures())
}

// The wall lists signers newest first with their live titles (the entries
// are put in directly: signing needs a badge, tested above).
func TestWallRender(cur realm, t *testing.T) {
	signed = nil
	wall.Set(alice.String(), 0)
	signed = append(signed, alice)
	wall.Set(bob.String(), 1)
	signed = append(signed, bob)
	page := Render("")
	ia := strings.Index(page, "[g1v9kxjc")
	ib := strings.Index(page, "[g1vfhkyh")
	uassert.True(t, ia > 0 && ib > 0 && ib < ia, page)
	uassert.True(t, strings.Contains(page, "| "+Newcomer+" |"), page)
	uassert.True(t, strings.Contains(page, "2 signatures."), page)
	uassert.True(t, Signed(alice))
	uassert.True(t, strings.Contains(Render(alice.String()), "On the tavern wall."))
}

func itoa64(x int64) string {
	if x == 0 {
		return "0"
	}
	s := ""
	neg := x < 0
	if neg {
		x = -x
	}
	for x > 0 {
		s = string(rune('0'+x%10)) + s
		x /= 10
	}
	if neg {
		s = "-" + s
	}
	return s
}
