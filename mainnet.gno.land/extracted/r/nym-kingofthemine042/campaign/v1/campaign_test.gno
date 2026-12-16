package campaign

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	adminAddr = testutils.TestAddress("admin")
	stranger  = testutils.TestAddress("stranger")
)

// reset empties the campaign. testing.SetRealm applies to the frame that
// calls it, so each test calls it directly rather than through a helper.
func reset() {
	admin = adminAddr
	pendingAdmin = ""
	chapters = nil
	levels = nil
}

// settings writes the settings of a plain level of chapter 1, with pairs
// ("key=value") in place of its own.
func settings(pairs ...string) string {
	out := []string{}
	for _, plain := range []string{"chapter=1", "name=Plain", "seconds=120", "stars=1,2,3"} {
		key := plain[:strings.IndexByte(plain, '=')+1]
		replaced := false
		for _, pair := range pairs {
			replaced = replaced || strings.HasPrefix(pair, key)
		}
		if !replaced {
			out = append(out, plain)
		}
	}
	return strings.Join(append(out, pairs...), ";")
}

func itoa(value int64) string { return strconv.FormatInt(value, 10) }

const firstSwing = "chapter=1;name=First Swing;line=The crystal hums. Give it a tap.;seconds=120;stock=100000;" +
	"goal=1;target=120000;stars=200000,260000,320000;nuggets=10"

func TestOnlyTheAdmin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		AddChapter(cross(cur), "The Crystal")
	})
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		SetChapter(cross(cur), 1, "The Crystal")
	})
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		AddLevel(cross(cur), firstSwing)
	})
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		SetLevel(cross(cur), 1, firstSwing)
	})
	uassert.Equal(t, 0, Levels())
}

func TestAdminHandover(cur realm, t *testing.T) {
	reset()
	next := testutils.TestAddress("next_admin")
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		ProposeAdmin(cross(cur), stranger)
	})
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "campaign: invalid address", func() {
		ProposeAdmin(cross(cur), "nope")
	})
	ProposeAdmin(cross(cur), next)
	uassert.Equal(t, adminAddr, Admin(), "the admin stays until the next one accepts")
	uassert.Equal(t, next, PendingAdmin())
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "campaign: no admin handover pending for this address", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(next))
	AcceptAdmin(cross(cur))
	uassert.Equal(t, next, Admin())
	uassert.Equal(t, address(""), PendingAdmin())
	AddChapter(cross(cur), "The Crystal")
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "campaign: only the admin can do this", func() {
		AddChapter(cross(cur), "Rats")
	})
}

func TestChapters(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	uassert.AbortsWithMessage(t, cur, "campaign: no such chapter", func() {
		AddLevel(cross(cur), firstSwing)
	})
	AddChapter(cross(cur), "The Crystal")
	SetChapter(cross(cur), 1, "The Old Crystal")
	uassert.AbortsWithMessage(t, cur, "campaign: no such chapter", func() {
		SetChapter(cross(cur), 2, "Rats")
	})
	uassert.AbortsWithMessage(t, cur, "campaign: a chapter name holds letters, digits, spaces and ! ? , . - ' : only", func() {
		AddChapter(cross(cur), "Rats; and more")
	})
	for len(chapters) < MaxChapters {
		AddChapter(cross(cur), "Chapter "+strconv.Itoa(len(chapters)+1))
	}
	uassert.AbortsWithMessage(t, cur, "campaign: at most 16 chapters", func() {
		AddChapter(cross(cur), "One more")
	})
	uassert.True(t, strings.HasPrefix(LevelsJSON(), `{"chapters":["The Old Crystal","Chapter 2",`))
}

// A level is its settings, listed again by LevelsJSON under the same keys;
// what the settings leave out is neutral.
func TestAddLevel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	AddLevel(cross(cur), firstSwing)
	uassert.Equal(t, 1, Levels())
	uassert.Equal(t, `{"chapters":["The Crystal"],"levels":[{"n":1,"chapter":1,"name":"First Swing",`+
		`"line":"The crystal hums. Give it a tap.","race":0,"bot":0,"seconds":120,"stock":100000,"open":0,`+
		`"attacks":0,"botAttacks":0,"trolls":0,"goal":1,"target":120000,"stars":[200000,260000,320000],`+
		`"nuggets":10,"title":"","you":-1,"tapBP":10000,"buildBP":10000,"prodBP":10000,"botProdBP":10000,`+
		`"botStock":100000,"flags":0,"goal2":-1,"target2":0}]}`, LevelsJSON())

	// The keys come in any order.
	AddLevel(cross(cur), "title=crystal-keeper;nuggets=20;stars=700000,900000,1200000;goal=0;open="+itoa(openProspector|OpenHeroes)+
		";stock=100000;seconds=180;bot=0;race=0;name=Pip the Grower;chapter=1")
	levelsJSON := LevelsJSON()
	uassert.True(t, strings.Contains(levelsJSON, `{"n":2,"chapter":1,"name":"Pip the Grower","line":"",`))
	uassert.True(t, strings.Contains(levelsJSON, `"open":1026,`)) // the Prospector and the heroes
	uassert.True(t, strings.Contains(levelsJSON, `"title":"crystal-keeper","you":-1,`))
	for len(levels) < MaxLevels {
		AddLevel(cross(cur), firstSwing)
	}
	uassert.AbortsWithMessage(t, cur, "campaign: at most 64 levels", func() {
		AddLevel(cross(cur), firstSwing)
	})
}

func TestSetLevel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	AddLevel(cross(cur), firstSwing)
	SetLevel(cross(cur), 1, strings.Replace(firstSwing, "target=120000", "target=150000", 1))
	uassert.True(t, strings.Contains(LevelsJSON(), `"goal":1,"target":150000,`))
	uassert.AbortsWithMessage(t, cur, "campaign: no such level", func() {
		SetLevel(cross(cur), 2, firstSwing)
	})
	uassert.AbortsWithMessage(t, cur, "campaign: unknown race", func() {
		SetLevel(cross(cur), 1, settings("race=4"))
	})
	uassert.True(t, strings.Contains(LevelsJSON(), `"target":150000,`), "a refused setting changes nothing")
}

// The settings are read strictly: a key the realm does not know, or given
// twice, or a value that is not a number, is refused.
func TestLevelSettings(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	cases := []struct{ settings, message string }{
		{"", `campaign: a setting is key=value, not ""`},
		{firstSwing + ";", `campaign: a setting is key=value, not ""`},
		{settings("bot"), `campaign: a setting is key=value, not "bot"`},
		{settings("color=red"), `campaign: unknown setting "color"`},
		{settings(" bot=1"), `campaign: unknown setting " bot"`},
		{settings("bot=1", "bot=2"), "campaign: bot is given twice"},
		{settings("bot=one"), `campaign: bot is a number, not "one"`},
		{settings("bot="), `campaign: bot is a number, not ""`},
		{settings("stock=1e5"), `campaign: stock is a number, not "1e5"`},
		{settings("stars=1,2"), "campaign: stars are three thresholds, separated by commas"},
		{settings("stars=1,2,3,4"), "campaign: stars are three thresholds, separated by commas"},
		{settings("stars=1,2,x"), `campaign: stars is a number, not "x"`},
	}
	for _, testCase := range cases {
		uassert.AbortsWithMessage(t, cur, testCase.message, func() { AddLevel(cross(cur), testCase.settings) }, testCase.settings)
	}
	// A level with only what it needs: the plain settings.
	AddLevel(cross(cur), settings())
	uassert.True(t, strings.Contains(LevelsJSON(), `"name":"Plain","line":"","race":0,"bot":0,"seconds":120,"stock":0,`))
}

// What a level may hold: each refused setting, with the reason.
func TestRefusedLevels(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	cases := []struct{ settings, message string }{
		{settings("chapter=2"), "campaign: no such chapter"},
		{settings("name="), "campaign: a level name is 1 to 32 characters"},
		{settings(`name=Bad "name"`), "campaign: a level name holds letters, digits, spaces and ! ? , . - ' : only"},
		{settings("line=" + strings.Repeat("a", maxLineLen+1)), "campaign: a level line is 1 to 96 characters"},
		{settings("race=4"), "campaign: unknown race"},
		{settings("race=-1"), "campaign: unknown race"},
		{settings("bot=3"), "campaign: unknown bot level"},
		{settings("seconds=30"), "campaign: a level lasts 60 to 900 seconds"},
		{settings("stock=-1"), "campaign: the starting stock is 0 to 1000000000 milli-gems"},
		{settings("open=" + itoa(openAll+1)), "campaign: unknown bits in open"},
		{settings("attacks=" + itoa(attacksAll+1)), "campaign: unknown attack kinds"},
		{settings("botAttacks=-1"), "campaign: unknown attack kinds"},
		{settings("trolls=3"), "campaign: at most 2 trolls"},
		{settings("goal=" + strconv.Itoa(NumGoals)), "campaign: unknown goal"},
		{settings("target=" + itoa(MaxGems+1)), "campaign: the goal is 0 to 1000000000 milli-gems"},
		{settings("stars=3,2,1"), "campaign: the star thresholds must grow, from above 0"},
		{settings("stars=0,1,2"), "campaign: the star thresholds must grow, from above 0"},
		{settings("stars=1,2," + itoa(MaxGems+1)), "campaign: a star threshold is 0 to 1000000000 milli-gems"},
		{settings("nuggets=1001"), "campaign: a level gives 0 to 1000 nuggets"},
		{settings("title=Bad Title"), "campaign: a title is 1 to 32 lowercase letters, digits and hyphens"},
		{settings("you=4"), "campaign: unknown race"},
		{settings("you=-2"), "campaign: unknown race"},
		{settings("prodBP=2000"), "campaign: a multiplier is 2500 to 40000 basis points"},
		{settings("tapBP=40001"), "campaign: a multiplier is 2500 to 40000 basis points"},
		{settings("botStock=-1"), "campaign: the bot's starting stock is 0 to 1000000000 milli-gems"},
		{settings("flags=4"), "campaign: unknown flags"},
		{settings("goal2=0"), "campaign: the second goal is NoGoal or another goal"},
		{settings("goal2=" + strconv.Itoa(NumGoals)), "campaign: the second goal is NoGoal or another goal"},
		{settings("goal2=3", "target2=-1"), "campaign: the second goal is 0 to 1000000000 milli-gems"},
	}
	for _, testCase := range cases {
		uassert.AbortsWithMessage(t, cur, testCase.message, func() { AddLevel(cross(cur), testCase.settings) }, testCase.settings)
	}
	uassert.Equal(t, 0, Levels())
}

// A level's rules: listed for the server, and written out on the page.
func TestLevelRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	AddLevel(cross(cur), "chapter=1;name=Golden Fingers;race=3;bot=1;seconds=240;stock=100000;open="+itoa(openGuardPost)+
		";botAttacks="+itoa(attackRats)+";goal=0;stars=800000,2600000,4100000;nuggets=25;you=2;tapBP=20000;buildBP=12500;"+
		"prodBP=5000;botProdBP=13000;botStock=300000;flags="+itoa(NoTap|NoChase)+";goal2=3;target2=12")
	uassert.True(t, strings.Contains(LevelsJSON(), `"title":"","you":2,"tapBP":20000,"buildBP":12500,"prodBP":5000,"botProdBP":13000,"botStock":300000,"flags":3,"goal2":3,"target2":12}]}`))
	uassert.True(t, strings.Contains(Render(""), "| 1 | Golden Fingers | Win the duel. Also: chase 12 rats | Spark Wisps, Normal bot | 4:00 | 800 · 2,600 · 4,100 | 25 nuggets | "+
		"you play as Rock Golems, taps x2, building prices +25%, production /2, their production +30%, their head start 300 gems, no tapping, no chasing |"))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No level yet."))

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddChapter(cross(cur), "The Crystal")
	AddLevel(cross(cur), firstSwing)
	AddLevel(cross(cur), "chapter=1;name=Pip the Grower;seconds=180;stock=100000;open="+itoa(openProspector|OpenHeroes)+
		";stars=700000,900000,1200000;nuggets=20;title=crystal-keeper")
	AddLevel(cross(cur), "chapter=1;name=Squeak;race=1;seconds=180;stock=100000;botAttacks="+itoa(attackRats)+
		";goal=3;target=8;stars=500000,1700000,2600000;nuggets=15")
	AddLevel(cross(cur), "chapter=1;name=Thieves;seconds=180;botAttacks="+itoa(attackRaid)+";goal=3;target=5;stars=1,2,3")
	AddLevel(cross(cur), "chapter=1;name=Traps;seconds=180;botAttacks="+itoa(attackTrap)+";goal=3;target=6;stars=1,2,3")
	AddLevel(cross(cur), "chapter=1;name=All of them;seconds=180;botAttacks="+itoa(attackRats|attackTrap)+";goal=3;target=40;stars=1,2,3")

	page := Render("")
	uassert.True(t, strings.Contains(page, "## Chapter 1 · The Crystal"))
	uassert.True(t, strings.Contains(page, "| 1 | First Swing | Mine 120 gems by hand | Crystal Growers, Easy bot | 2:00 | 200 · 260 · 320 | 10 nuggets | — |"))
	uassert.True(t, strings.Contains(page, "| 2 | Pip the Grower | Win the duel | Crystal Growers, Easy bot | 3:00 | 700 · 900 · 1,200 | 20 nuggets, title crystal-keeper |"))
	uassert.True(t, strings.Contains(page, "| 3 | Squeak | Chase 8 rats | Gem Slimes, Easy bot | 3:00 |"))
	uassert.True(t, strings.Contains(page, "| Catch 5 thieves |"))
	uassert.True(t, strings.Contains(page, "| Clear 6 traps |"))
	uassert.True(t, strings.Contains(page, "| Chase 40 intruders |"))
}
