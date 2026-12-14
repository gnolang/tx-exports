package kitty

import (
	"encoding/base64"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// svgOf decodes the chart image with the given alt text from a page.
func svgOf(page, alt string) string {
	pre := "![" + alt + "](data:image/svg+xml;base64,"
	i := strings.Index(page, pre)
	if i < 0 {
		return ""
	}
	s := page[i+len(pre):]
	raw, _ := base64.StdEncoding.DecodeString(s[:strings.IndexByte(s, ')')])
	return string(raw)
}

// openAE opens ada, bo, cy, di, eve with the settle package's a..e case:
// ada +8, bo -2, cy -7, di -8, eve +9.
func openAE(cur realm) int {
	eve := testutils.TestAddress("eve")
	id := NewKitty(cross(cur), "a to e", "ada", string(bo)+":bo,"+string(cy)+":cy,"+string(di)+":di,"+string(eve)+":eve")
	for _, p := range []string{"ada 18", "bo 8", "cy 3", "di 2", "eve 19"} {
		f := strings.Fields(p)
		AddExpense(cross(cur), id, f[1], f[0], "all", "")
	}
	return id
}

func TestTagPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	AddExpense(cross(cur), id, "12", "", "all", "#food dinner")
	AddExpense(cross(cur), id, "8", "bo", "all", "#Food lunch")
	AddExpense(cross(cur), id, "20", "", "all", "#drinks")
	Void(cross(cur), id, AddExpense(cross(cur), id, "100", "", "all", "#food oops"), "typo")
	AddExpense(cross(cur), id, "4", "", "all", "plain")
	page := Render(itoa(id) + "/tag/food")
	uassert.True(t, strings.Contains(page, "**20 GNOT** over 2 expenses, 45% of all spending (44 GNOT). Average 10 GNOT."), page)
	uassert.True(t, strings.Contains(page, "bo paid 8 GNOT for everyone"))
	uassert.False(t, strings.Contains(page, "oops"), "voided expenses are left out")
	uassert.False(t, strings.Contains(page, "drinks"))
	uassert.Equal(t, page, Render(itoa(id)+"/tag/FOOD"))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/tag/taxi"), "No expenses are tagged #taxi"))
	uassert.True(t, strings.Contains(Render(itoa(id)+"/tag/!"), "Page not found"))
	uassert.True(t, strings.Contains(Render(itoa(id)), "]("+realmLink(itoa(id)+"/tag/food")+")"))
}

func TestStatsPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openFour(cur)
	uassert.True(t, strings.Contains(Render(itoa(id)+"/stats"), "No expenses yet"))
	AddExpense(cross(cur), id, "10", "", "all", "#food")
	testing.SkipHeights(17280 * 2) // 5 s blocks: two days later
	AddExpense(cross(cur), id, "30", "bo", "all", "#drinks")
	AddExpense(cross(cur), id, "4", "cy", "all", "")
	page := Render(itoa(id) + "/stats")
	day2 := getKitty(id).event(2).When().Format("2 Jan 2006")
	uassert.True(t, strings.Contains(page, "| 3 | 44 GNOT | ≈14.67 GNOT | "+day2+": 34 GNOT over 2 |"), page)
	uassert.True(t, strings.Contains(page, "1. **bo** 30 GNOT (68%)\n2. **ada** 10 GNOT (23%)\n3. **cy** 4 GNOT (9%)\n"))
	uassert.True(t, strings.Contains(page, "Per day, in GNOT."))
	pc := svgOf(page, "Paid and share per member")
	uassert.Equal(t, 2+2*4, strings.Count(pc, "<rect"), pc) // legend + two bars per member
	tl := svgOf(page, "Spending over time")
	uassert.Equal(t, 2, strings.Count(tl, "<rect"), tl) // three days, one without spending
	uassert.True(t, strings.Contains(page, "/tag/drinks"))
	uassert.True(t, strings.Contains(Render(itoa(id)), "[More stats]("+realmLink(itoa(id)+"/stats")+")"))
}

func TestBuckets(t *testing.T) {
	v, size := buckets(map[int64]int64{100: 5, 109: 7}, 100, 109)
	uassert.Equal(t, int64(1), size)
	uassert.Equal(t, 10, len(v))
	uassert.Equal(t, int64(7), v[9])
	v, size = buckets(map[int64]int64{0: 1, 6: 3, 99: 2}, 0, 99)
	uassert.Equal(t, int64(7), size) // weekly past 62 days
	uassert.Equal(t, 15, len(v))
	uassert.Equal(t, int64(4), v[0])
	v, size = buckets(map[int64]int64{0: 1, 999: 1}, 0, 999)
	uassert.Equal(t, int64(14), size)
	uassert.True(t, len(v) <= 120)
}

func TestGroupsAndGraph(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openAE(cur)
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "Kitty found 2 independent groups: "), page)
	uassert.True(t, strings.Contains(page, "{ada, di}"))
	uassert.True(t, strings.Contains(page, "{bo, cy, eve}"))
	uassert.True(t, strings.Contains(page, "5 people need only 3 payments"))
	g := svgOf(page, "Who pays whom, as a graph")
	uassert.Equal(t, 3, strings.Count(g, "marker-end"), g)
	uassert.Equal(t, 5, strings.Count(g, "<circle"))
	uassert.True(t, strings.Contains(g, ">eve<"))

	// One group: no note. The calculator finds groups too.
	id2 := newNightOut(cur)
	nightOutExpenses(cur, id2)
	uassert.False(t, strings.Contains(Render(itoa(id2)), "independent groups"))
	uassert.True(t, strings.Contains(Render("split?paid=ada 10, bo 10, cy, di"), "Kitty found 2 independent groups"))
	uassert.False(t, strings.Contains(Render("split?paid="+splitExample[:12]), "independent groups"))
}

func TestExplainPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(ada))
	id := openAE(cur)
	page := Render(itoa(id) + "/explain")
	uassert.True(t, strings.Contains(page, "- **ada** +8 GNOT\n"), page)
	uassert.True(t, strings.Contains(page, "checks all 32 subsets of the 5 people and finds 2."))
	uassert.True(t, strings.Contains(page, "(ada, di): 2 people, 1 payment\n\n- **di** pays **ada** 8 GNOT\n"), page)
	uassert.True(t, strings.Contains(page, "(bo, cy, eve): 3 people, 2 payments"))
	uassert.True(t, strings.Contains(page, "Total: 5 − 2 = **3 payments**"))
	uassert.True(t, strings.Contains(page, "over everyone at once, needs 4:"))
	uassert.True(t, strings.Contains(Render(itoa(id)), "[How was this plan found?]("+realmLink(itoa(id)+"/explain")+")"))

	id2 := openFour(cur)
	uassert.True(t, strings.Contains(Render(itoa(id2)+"/explain"), "Everyone is square"))
	AddExpense(cross(cur), id2, "8", "", "all", "")
	uassert.True(t, strings.Contains(Render(itoa(id2)+"/explain"), "also needs 3"))
	for i := 0; i < 9; i++ {
		AddMember(cross(cur), id2, string(testutils.TestAddress("x"+itoa(i+1))), "")
	}
	AddExpense(cross(cur), id2, "13", "", "all", "")
	uassert.True(t, strings.Contains(Render(itoa(id2)+"/explain"), "the exact search (which doubles with each person) is skipped"))
}

func TestWhatIf(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	before, count := Balances(id), getKitty(id).count
	base := itoa(id) + "/whatif"
	page := Render(base + "?amount=40&payer=di&split=all")
	uassert.True(t, strings.Contains(page, "If di paid **40 GNOT**, shared by 4:"), page)
	uassert.True(t, strings.Contains(page, "| di | -36 | -6 | +30 |"))
	uassert.True(t, strings.Contains(page, "**Who pays whom then**"))
	uassert.True(t, strings.Contains(page, "Nothing was saved. [Log it for real]("+helpLink("AddExpense", "id", itoa(id), "amount", "40", "payer", "di", "splitAmong", "all", "note", "")+")"))
	uassert.Equal(t, before, Balances(id))
	uassert.Equal(t, count, getKitty(id).count)
	uassert.Equal(t, "ok", Audit(id))

	uassert.True(t, strings.Contains(Render(base+"?payer=ada:10,bo:5&split=cy"), "If ada & bo paid **15 GNOT**, shared by 1:"), Render(base+"?payer=ada:10,bo:5&split=cy"), Render(base+"?payer=ada:10,bo:5&split=cy"))
	uassert.True(t, strings.Contains(Render(base+"?amount=40&payer=zed"), "is neither a member nickname nor a valid address"), Render(base+"?amount=40&payer=zed"))
	uassert.True(t, strings.Contains(Render(base+"?amount=abc&payer=ada"), "> [!WARNING]\n> invalid amount"), Render(base+"?amount=abc&payer=ada"))
	uassert.True(t, strings.Contains(Render(base+"?amount=5&payer=ada&split=ada:1"), "custom shares add up to"), Render(base+"?amount=5&payer=ada&split=ada:1"))
	uassert.True(t, strings.Contains(Render(base), "Give an amount and who paid"), Render(base))
	uassert.True(t, strings.Contains(Render(base+"?amount=5&payer=me"), "Give an amount and who paid"), Render(base+"?amount=5&payer=me"))
	uassert.True(t, strings.Contains(Render(base+"?split="+strings.Repeat("a", 501)), "That input is too long"))
	uassert.True(t, strings.Contains(Render(itoa(id)), "[See what it would change]("+realmLink(base)+")"))
}

func TestSummaryPage(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	testing.SetRealm(testing.NewUserRealm(ada))
	Rename(cross(cur), id, "Friday `night`")
	page := Render(itoa(id) + "/summary")
	uassert.True(t, strings.Contains(page, "```text\nFriday 'night' (Kitty #"+itoa(id)+")\nSpent: 140.5 GNOT over 3 expenses\n\nWho pays whom:\n- "), page)
	uassert.True(t, strings.Contains(page, "- di: 0 / 36\n"))
	uassert.True(t, strings.Contains(page, "Details and pay buttons: "+realmPath()+":"+itoa(id)+"\n```\n"))
	uassert.Equal(t, 2, strings.Count(page, "```"))
	uassert.True(t, strings.Contains(Render(itoa(openFour(cur))+"/summary"), "All square: nobody owes anything."))
}
