package day100

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	"gno.land/p/nym-finney001/milestone"
)

var ownerAddr = address("g1z98djfjxyccp6hnlhehuprqq4xwtjkrlwqnkz0")

// Each test sets the calling wallet with testing.SetRealm in the test body,
// right before the call, the same way gno.land's own realm tests do.

func TestSelfPath(t *testing.T) {
	uassert.True(t, strings.HasPrefix(selfPath, "gno.land/r/"), selfPath)
	uassert.True(t, strings.HasSuffix(selfPath, "/day100"), selfPath)
	uassert.True(t, strings.HasPrefix(milestonePath(), "gno.land/p/"), milestonePath())
	uassert.True(t, strings.HasSuffix(milestonePath(), "/milestone"), milestonePath())
}

func TestClaim(cur realm, t *testing.T) {
	before := TotalBadges()
	alice := testutils.TestAddress("alice")
	uassert.False(t, HasBadge(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "")
	})

	uassert.True(t, HasBadge(alice))
	serial, _, ok := BadgeOf(alice)
	uassert.True(t, ok)
	uassert.Equal(t, before+1, serial)
	uassert.Equal(t, before+1, TotalBadges())
}

func TestClaim_Twice(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "")
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	uassert.AbortsWithMessage(t, cur, milestone.ErrAlreadyClaimed.Error(), func() {
		Claim(cross(cur), "gno.land/r/demo/boards2/v1")
	})
}

func TestClaim_NotFromWallet(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNonUserCall.Error(), func() {
		Claim(cross(cur), "")
	})
}

func TestBadgeOf_Missing(t *testing.T) {
	_, _, ok := BadgeOf(testutils.TestAddress("nobody"))
	uassert.False(t, ok)
}

func TestCleanFavorite(t *testing.T) {
	const app = "gno.land/r/demo/boards2/v1"
	good := map[string]string{
		"":                                    "",
		"   ":                                 "",
		app:                                   app,
		"  " + app + "/  ":                    app,
		"/r/demo/boards2/v1":                  app,
		"https://gno.land/r/demo/boards2/v1":  app,
		"gno.land/r/demo/boards2/v1:board/1":  app,
		"gno.land/r/demo/boards2/v1$help":     app,
		"gno.land/r/demo/boards2/v1?page=2":   app,
		"gno.land/r/nym-alice123/my_app":      "gno.land/r/nym-alice123/my_app",
	}
	for in, want := range good {
		got, err := cleanFavorite(in)
		uassert.NoError(t, err, in)
		uassert.Equal(t, want, got, in)
	}

	bad := []string{
		"gno.land/p/nt/avl/v0",       // a package, not a realm
		"gno.land/r/",                // no app
		"gno.land/r/onlyns",          // a namespace, not an app
		"gno.land/r/Demo/App",        // upper case
		"javascript:alert(1)",        // not a path
		"[x](https://evil.example)",  // markdown
		"gno.land/r/demo/" + strings.Repeat("a", maxPathLen),
	}
	for _, in := range bad {
		_, err := cleanFavorite(in)
		uassert.ErrorIs(t, err, ErrBadFavorite, in)
	}

	_, err := cleanFavorite(selfPath)
	uassert.ErrorIs(t, err, ErrSelfVote)
}

func TestClaim_VoteIsCounted(cur realm, t *testing.T) {
	const app = "gno.land/r/votetest/app"
	inputs := []string{
		"https://gno.land/r/votetest/app:home$help",
		"/r/votetest/app",
		"  gno.land/r/votetest/app/  ",
	}
	for i, in := range inputs {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("voter" + strconv.Itoa(i))))
		testing.SetOriginCaller(testutils.TestAddress("voter" + strconv.Itoa(i)))
		urequire.NotPanics(t, cur, func() {
			Claim(cross(cur), in)
		})
	}
	uassert.Equal(t, 3, VotesFor(app))
}

func TestClaim_BadVoteLeavesNoBadge(cur realm, t *testing.T) {
	picky := testutils.TestAddress("picky")
	testing.SetRealm(testing.NewUserRealm(picky))
	testing.SetOriginCaller(picky)
	uassert.AbortsWithMessage(t, cur, ErrBadFavorite.Error(), func() {
		Claim(cross(cur), "gno.land/p/nt/avl/v0")
	})
	testing.SetRealm(testing.NewUserRealm(picky))
	testing.SetOriginCaller(picky)
	uassert.AbortsWithMessage(t, cur, ErrSelfVote.Error(), func() {
		Claim(cross(cur), selfPath)
	})
	uassert.False(t, HasBadge(picky))
}

func TestTopApps(cur realm, t *testing.T) {
	a := "gno.land/r/toptest/alpha"
	b := "gno.land/r/toptest/beta"
	c := "gno.land/r/toptest/gamma"
	plan := []string{b, b, b, c, c, a}
	for i, path := range plan {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("top" + strconv.Itoa(i))))
		testing.SetOriginCaller(testutils.TestAddress("top" + strconv.Itoa(i)))
		urequire.NotPanics(t, cur, func() {
			Claim(cross(cur), path)
		})
	}

	var ours []AppVotes
	for _, row := range TopApps(100) {
		if strings.HasPrefix(row.Path, "gno.land/r/toptest/") {
			ours = append(ours, row)
		}
	}
	urequire.Equal(t, 3, len(ours))
	uassert.Equal(t, b, ours[0].Path)
	uassert.Equal(t, 3, ours[0].Votes)
	uassert.Equal(t, c, ours[1].Path)
	uassert.Equal(t, 2, ours[1].Votes)
	uassert.Equal(t, a, ours[2].Path)
	uassert.Equal(t, 1, ours[2].Votes)

	uassert.Equal(t, 0, len(TopApps(0)))
	uassert.Equal(t, 1, len(TopApps(1)))
}

func TestPause(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	testing.SetOriginCaller(testutils.TestAddress("stranger"))
	uassert.AbortsWithMessage(t, cur, "ownable: caller is not owner", func() {
		SetPaused(cross(cur), true)
	})

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	urequire.NotPanics(t, cur, func() {
		SetPaused(cross(cur), true)
	})

	late := testutils.TestAddress("late")
	testing.SetRealm(testing.NewUserRealm(late))
	testing.SetOriginCaller(late)
	uassert.AbortsWithMessage(t, cur, ErrPaused.Error(), func() {
		Claim(cross(cur), "")
	})
	uassert.True(t, strings.Contains(Render(""), "Claims are paused"))

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	urequire.NotPanics(t, cur, func() {
		SetPaused(cross(cur), false)
	})
	testing.SetRealm(testing.NewUserRealm(late))
	testing.SetOriginCaller(late)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "")
	})
	uassert.True(t, HasBadge(late))
}

func TestSetSiteURL(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("stranger")))
	testing.SetOriginCaller(testutils.TestAddress("stranger"))
	uassert.AbortsWithMessage(t, cur, "ownable: caller is not owner", func() {
		SetSiteURL(cross(cur), "https://example.com")
	})

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	urequire.NotPanics(t, cur, func() {
		SetSiteURL(cross(cur), "https://day100.example.com/story")
	})
	uassert.True(t, strings.Contains(Render(""), "https://day100.example.com/story"))

	bad := []string{"http://insecure.example", "https://x.example/a b", "https://x.example/)(", "javascript:alert(1)"}
	for _, url := range bad {
		testing.SetRealm(testing.NewUserRealm(ownerAddr))
		testing.SetOriginCaller(ownerAddr)
		uassert.AbortsWithMessage(t, cur, ErrBadSiteURL.Error(), func() {
			SetSiteURL(cross(cur), url)
		})
	}

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	testing.SetOriginCaller(ownerAddr)
	urequire.NotPanics(t, cur, func() {
		SetSiteURL(cross(cur), "")
	})
	uassert.False(t, strings.Contains(Render(""), "day100.example.com"))
}

func TestDayOf(t *testing.T) {
	wat := time.FixedZone("WAT", 60*60) // Nigeria, UTC+1
	cases := []struct {
		when time.Time
		want int
	}{
		{time.Date(2026, 9, 12, 0, 0, 0, 0, time.UTC), 0},
		{time.Date(2026, 9, 12, 15, 0, 0, 0, time.UTC), 0},
		{time.Date(2026, 9, 11, 23, 59, 59, 0, time.UTC), -1},
		{time.Date(2026, 12, 21, 0, 0, 0, 0, time.UTC), 100},
		{time.Date(2026, 12, 21, 23, 59, 59, 0, time.UTC), 100},
		{time.Date(2026, 12, 22, 0, 0, 0, 0, time.UTC), 101},
		{time.Date(2026, 12, 21, 0, 30, 0, 0, wat), 99}, // still Dec 20 in UTC
		{time.Date(2027, 9, 12, 0, 0, 0, 0, time.UTC), 365},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, DayOf(c.when), c.when.String())
	}
}

func TestCountdown(t *testing.T) {
	uassert.True(t, strings.Contains(countdown(91), "Day 91"))
	uassert.True(t, strings.Contains(countdown(91), "9 days to go"))
	uassert.True(t, strings.Contains(countdown(99), "1 day to go"))
	uassert.True(t, strings.Contains(countdown(100), "Today is Day 100"))
	uassert.True(t, strings.Contains(countdown(103), "3 days ago"))
	uassert.True(t, strings.Contains(countdown(101), "1 day ago"))
	uassert.True(t, strings.Contains(countdown(-2), "hasn't started"))
}

func TestPixelText(t *testing.T) {
	want := "" +
		"  ██    ██████  ██████\n" +
		"████    ██  ██  ██  ██\n" +
		"  ██    ██  ██  ██  ██\n" +
		"  ██    ██  ██  ██  ██\n" +
		"██████  ██████  ██████\n"
	uassert.Equal(t, want, pixelText("100"))
}

func TestCommas(t *testing.T) {
	uassert.Equal(t, "0", commas(0))
	uassert.Equal(t, "999", commas(999))
	uassert.Equal(t, "1,000", commas(1000))
	uassert.Equal(t, "1,234,567", commas(1234567))
	uassert.Equal(t, "-1,234", commas(-1234))
}

func TestDayLabel(t *testing.T) {
	uassert.Equal(t, "Day 0", dayLabel(0))
	uassert.Equal(t, "Day 17", dayLabel(17))
	uassert.Equal(t, "Before launch", dayLabel(-1))
}

func TestRender(cur realm, t *testing.T) {
	dami := testutils.TestAddress("dami")
	testing.SetRealm(testing.NewUserRealm(dami))
	testing.SetOriginCaller(dami)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "gno.land/r/demo/boards2/v1")
	})
	serial, _, _ := BadgeOf(dami)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Day 100"))
	uassert.True(t, strings.Contains(home, "Claim your free Day 100 badge"))
	uassert.True(t, strings.Contains(home, "gno.land/r/demo/boards2/v1"))
	uassert.True(t, strings.Contains(home, "Top apps of the first 100 days"))
	uassert.True(t, strings.Contains(home, "]("+homeURL()+"$help&func=Claim&favorite=)"), "the claim link names this realm")
	uassert.False(t, strings.Contains(home, "|\n#") || strings.Contains(home, "|\n["), "a blank line ends every table")
	uassert.True(t, strings.Contains(home, "You're on a test network"), "tests don't run on mainnet")
	uassert.True(t, strings.Contains(home, "](/r/nym-finney001/tavern)"), "the home page links the holders-only tavern")

	badge := Render("badge/" + dami.String())
	uassert.True(t, strings.Contains(badge, "# Day 100 badge #"+strconv.Itoa(serial)), badge)
	uassert.True(t, strings.Contains(badge, "](data:image/svg+xml;base64,"), "the badge page shows its artwork")
	uassert.Equal(t, IsFounding(dami), strings.Contains(badge, "This is a **Founding badge**"))
	uassert.True(t, strings.Contains(home, "Founding badge"), "the home page explains Founding badges")
	uassert.True(t, strings.Contains(home, "day100.IsFounding(addr)"), "builders see how to check it")
	uassert.True(t, strings.Contains(badge, "gno.land/r/demo/boards2/v1"))

	uassert.True(t, strings.Contains(Render("badge/"+testutils.TestAddress("ghost").String()), "No badge yet"))
	uassert.True(t, strings.Contains(Render("badge/not-a-user"), "Unknown address"))
	uassert.True(t, strings.Contains(Render("badge/`oops`"), "'oops'"), "backticks can't break the page")
	uassert.True(t, strings.Contains(Render("wall"), "# The Day 100 wall"))
	uassert.True(t, strings.Contains(Render("wall?page=999"), "Page "))
	uassert.True(t, strings.Contains(Render("nope"), "Page not found"))
}

func TestClaim_RefusesCoins(cur realm, t *testing.T) {
	payer := testutils.TestAddress("payer")
	testing.SetRealm(testing.NewUserRealm(payer))
	testing.SetOriginCaller(payer)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsWithMessage(t, cur, ErrCoinsSent.Error(), func() {
		Claim(cross(cur), "")
	})
	testing.SetOriginSend(chain.Coins{})
	uassert.False(t, HasBadge(payer))
}

func TestFounding(cur realm, t *testing.T) {
	early := testutils.TestAddress("early")
	uassert.False(t, IsFounding(early), "no badge, not Founding")
	before := FoundingBadges()

	testing.SetRealm(testing.NewUserRealm(early))
	testing.SetOriginCaller(early)
	urequire.NotPanics(t, cur, func() {
		Claim(cross(cur), "")
	})

	// The claim's day comes from the block time, whatever the test clock says.
	want := isFoundingDay(Today())
	uassert.Equal(t, want, IsFounding(early))
	added := 0
	if want {
		added = 1
	}
	uassert.Equal(t, before+added, FoundingBadges())
}

func TestFoundingDay(t *testing.T) {
	uassert.True(t, isFoundingDay(-1), "test chains whose clocks start before launch")
	uassert.True(t, isFoundingDay(0))
	uassert.True(t, isFoundingDay(100), "Day 100 itself counts")
	uassert.False(t, isFoundingDay(101))
	uassert.False(t, isFoundingDay(365))
	uassert.True(t, strings.Contains(foundingNote(93, 12), "12 so far"))
	uassert.True(t, strings.Contains(foundingNote(101, 40), "never be more"))
}

func TestBadgeArt(t *testing.T) {
	svg := badgeSVG(7, "@ada", 93, true)
	uassert.True(t, strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg"`))
	uassert.True(t, strings.HasSuffix(svg, "</svg>"))
	uassert.True(t, strings.Contains(svg, ">#7</text>"))
	uassert.True(t, strings.Contains(svg, ">@ada</text>"))
	uassert.True(t, strings.Contains(svg, "Claimed on Day 93"))
	uassert.True(t, strings.Contains(svg, "Founding badge"))
	uassert.Equal(t, 9, strings.Count(svg, `fill="#03261c"`), "the nine day keys of the mark")

	half := badgeSVG(8, "@bo", 50, false)
	uassert.True(t, strings.Contains(half, `width="152"`), "Day 50 fills half of the 304-wide track")
	uassert.False(t, strings.Contains(half, "Founding badge"))
	uassert.True(t, strings.Contains(half, "Day 100 badge"))

	uassert.True(t, strings.Contains(badgeSVG(9, "@x", -5, true), "Claimed before launch"))
	uassert.True(t, strings.Contains(badgeSVG(1234, "@x", 1, true), `font-size="84"`), "long numbers get smaller")

	// A name can't add markup to the drawing.
	evil := badgeSVG(1, `<script>&"'`, 1, true)
	uassert.False(t, strings.Contains(evil, "<script>"))
	uassert.True(t, strings.Contains(evil, "&lt;script&gt;&amp;&quot;&apos;"))

	uassert.True(t, strings.HasPrefix(badgeImage(1, "@a", 1, true), "data:image/svg+xml;base64,PHN2Zy"))
}
