package kitty

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Tests for explore.gno (search, global stats, feed, JSON, badge) and the
// read API in api.gno. The kitty is ada (creator), bo, cy and di.

func TestJSONExport(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "12", "", "all", "dinner")
	page := Render(itoa(id) + "/json")
	uassert.True(t, strings.Contains(page, "```json\n{\"id\": "+itoa(id)+", \"name\": \"expenses\", \"creator\": \""+string(ada)+
		"\", \"closed\": false, \"unit\": \"GNOT\", \"spent\": 12000000, \"events\": 1,"), page)
	uassert.True(t, strings.Contains(page, "{\"address\": \""+string(bo)+"\", \"nickname\": \"bo\", \"balance\": -3000000, \"left\": false}"))
	uassert.True(t, strings.Contains(page, "{\"from\": \""+string(bo)+"\", \"to\": \""+string(ada)+"\", \"amount\": 3000000}"))
	uassert.Equal(t, "\"a\\\"b\\\\c\\u000a\\u0060\"", jsonStr("a\"b\\c\n`"))
	uassert.Equal(t, `"Café"`, jsonStr("Café"))
}

func TestBadge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	uassert.True(t, strings.Contains(svgOf(Badge(id), "Kitty "+itoa(id)+": all square"), ">expenses</text>"))
	AddExpense(cross(cur), id, "12", "", "all", "")
	page := Render(itoa(id) + "/badge")
	uassert.True(t, strings.Contains(page, "```markdown\n[![Kitty "+itoa(id)+": 3 payments left]"), page)
	uassert.True(t, strings.Contains(svgOf(page, "Kitty "+itoa(id)+": 3 payments left"), "3 payments left</text>"))
	uassert.True(t, strings.Contains(Badge(id), "]("+realmLink(itoa(id))+")"))
	uassert.Equal(t, "", Badge(1<<30))
	uassert.True(t, strings.Contains(Render(itoa(id)), "[Badge]("+realmLink(itoa(id)+"/badge")+")"))
}

func TestGlobalStats(cur realm, t *testing.T) {
	k0, e0, s0, _ := GlobalStats()
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "Global Big One", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id, "900000", "", "all", "#yachtzz rent")
	AddExpense(cross(cur), id, "1", "", "all", "#yachtzz fuel")
	k1, e1, s1, _ := GlobalStats()
	uassert.Equal(t, k0+1, k1)
	uassert.Equal(t, e0+2, e1)
	uassert.True(t, s1-s0 == 900001_000000)
	page := Render("stats")
	uassert.True(t, strings.Contains(page, "## Biggest kitties\n\n| Kitty | Spent | Members | Status |\n|---|---|---|---|\n| [Global Big One]("), page)
	uassert.True(t, strings.Contains(page, "#yachtzz: 2 expenses"))
	uassert.True(t, strings.Contains(Render(""), "[More numbers]("+realmLink("stats")+")"))
}

func TestFind(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "Lisbon Trip 2026", "ada", "")
	page := Render("find?q=" + "lisBON+trip")
	uassert.True(t, strings.Contains(page, "| "+itoa(id)+" | [Lisbon Trip 2026]("), page)
	uassert.True(t, strings.Contains(page, `value="lisBON trip"`))
	uassert.True(t, strings.Contains(Render("find?q=zz%22zz"), `has "zz"zz" in its name`))
	uassert.True(t, strings.Contains(Render("find"), "Type part of a kitty's name."))
	uassert.True(t, strings.Contains(Render(""), `<gno-form path="find">`))
}

func TestTemplates(cur realm, t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, button(helpLink("NewKitty", "name", "Flat share", "myNickname", "", "members", ""), "Flat share", "outline")))
	uassert.True(t, strings.Contains(home, "**Trip** `#travel #lodging #food`"))
}

func TestSummaryAPI(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "12", "", "all", "")
	uassert.Equal(t, "id="+itoa(id)+` status=open members=4 events=1 spent=12000000 unit=GNOT open=4 payments=3 name="expenses"`, Summary(id))
	uassert.Equal(t, "", Summary(0))
}

func TestDebtsOf(cur realm, t *testing.T) {
	dee := testutils.TestAddress("dee")
	testing.SetRealm(testing.NewUserRealm(ada))
	a := NewKitty(cross(cur), "debts a", "ada", string(dee)+":dee")
	AddExpense(cross(cur), a, "10", "", "all", "")
	b := NewKitty(cross(cur), "debts b", "ada", string(dee)+":dee")
	AddExpense(cross(cur), b, "4", "", "all", "")
	uassert.Equal(t, itoa(b)+">"+string(ada)+":2000000,"+itoa(a)+">"+string(ada)+":5000000", DebtsOf(dee))
	RecordPayment(cross(cur), b, "dee", "2", "")
	uassert.Equal(t, itoa(a)+">"+string(ada)+":5000000", DebtsOf(dee))
	uassert.Equal(t, "", DebtsOf(stranger))
}

func TestEventsSince(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "indexer", "ada", string(bo)+":bo")
	e := AddExpense(cross(cur), id, "10", "", "all", "say \"hi\"")
	RecordPayment(cross(cur), id, "bo", "5", "")
	Rename(cross(cur), id, "indexed")
	all := strings.Split(EventsSince(id, 0, 0), "\n")
	uassert.Equal(t, 3, len(all))
	f := strings.Fields(all[0])
	uassert.Equal(t, itoa(e), f[0])
	uassert.Equal(t, "1", f[1])
	uassert.Equal(t, string(ada)+" "+string(ada)+" - 10000000 0 "+string(ada)+":10000000 "+string(ada)+":5000000;"+string(bo)+":5000000",
		strings.Join(f[3:10], " "))
	uassert.True(t, strings.HasSuffix(all[0], ` "say \"hi\""`))
	uassert.True(t, strings.HasPrefix(all[1], "2 4 "))
	uassert.True(t, strings.HasSuffix(all[1], " "+string(bo)+" "+string(ada)+" 5000000 0 - - \"\""))
	uassert.True(t, strings.HasSuffix(all[2], `"name=indexed"`))
	uassert.Equal(t, all[1], EventsSince(id, 1, 1))
	uassert.Equal(t, "", EventsSince(id, 3, 10))
	uassert.Equal(t, "", EventsSince(1<<30, 0, 10))
}

func TestActivityFeed(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := NewKitty(cross(cur), "Feed night", "ada", string(bo)+":bo")
	AddExpense(cross(cur), id, "84", "", "all", "")
	RecordPayment(cross(cur), id, "bo", "42", "")
	home := Render("")
	link := " in [Feed night](" + realmLink(itoa(id)) + ")"
	i := strings.Index(home, "- ada got 42 GNOT from bo"+link)
	j := strings.Index(home, "- ada logged 84 GNOT"+link)
	uassert.True(t, i > 0 && j > i, home)
	for n := 0; n < feedSize; n++ {
		Comment(cross(cur), id, 1, "not in the feed")
		AddExpense(cross(cur), id, strconv.Itoa(n+1), "", "all", "")
	}
	uassert.Equal(t, 2*feedSize, len(feed))
	uassert.False(t, strings.Contains(Render(""), "logged 84 GNOT"+link))
}
