package kitty

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func has(t *testing.T, page, want string) {
	t.Helper()
	if !strings.Contains(page, want) {
		t.Fatalf("page does not contain %q:\n%s", want, page)
	}
}

func TestPayPage(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	sid := strconv.Itoa(id)
	has(t, Render(sid+"/pay/di"), "To pay")
	has(t, Render(sid+"/pay/ada"), "To receive")
	uassert.Equal(t, "# Page not found", strings.SplitN(Render(sid+"/pay/nobody"), "\n", 2)[0])
}

func TestPresets(cur realm, t *testing.T) {
	id := newNightOut(cur)
	testing.SetRealm(testing.NewUserRealm(ada))
	SavePreset(cross(cur), id, "@Flat", "ada*2,bo")
	uassert.Equal(t, "flat=ada*2,bo", Presets(id))
	n := AddExpense(cross(cur), id, "30", "", "@flat", "rent")
	e := getKitty(id).event(n)
	uassert.Equal(t, int64(20_000_000), e.ShareAmt[0])
	uassert.Equal(t, int64(10_000_000), e.ShareAmt[1])
	uassert.AbortsContains(t, cur, "no preset @nope", func() { AddExpense(cross(cur), id, "3", "", "@nope", "") })
	uassert.AbortsContains(t, cur, "another preset", func() { SavePreset(cross(cur), id, "x", "@flat") })
	uassert.AbortsContains(t, cur, "invalid preset name", func() { SavePreset(cross(cur), id, "bad name", "all") })
	uassert.AbortsContains(t, cur, "nor a valid address", func() { SavePreset(cross(cur), id, "x", "zed") })
	has(t, Render(strconv.Itoa(id)+"/presets"), "`@flat`")
	SavePreset(cross(cur), id, "flat", "")
	uassert.Equal(t, "", Presets(id))
	uassert.AbortsContains(t, cur, "no preset", func() { SavePreset(cross(cur), id, "flat", "") })
}

func TestRecurring(cur realm, t *testing.T) {
	id := newNightOut(cur)
	testing.SetRealm(testing.NewUserRealm(bo))
	n := AddExpense(cross(cur), id, "40", "", "all", "#stay rent")
	testing.SetRealm(testing.NewUserRealm(cy))
	uassert.AbortsContains(t, cur, "can schedule", func() { SetRecurring(cross(cur), id, n, 7) })
	testing.SetRealm(testing.NewUserRealm(bo))
	uassert.AbortsContains(t, cur, "1 to 365", func() { SetRecurring(cross(cur), id, n, 400) })
	SetRecurring(cross(cur), id, n, 1)
	uassert.True(t, strings.HasPrefix(Recurring(id), strconv.Itoa(n)+":1:"))
	uassert.AbortsContains(t, cur, "no recurring expense is due", func() { RunRecurring(cross(cur), id) })
	has(t, Render(strconv.Itoa(id)+"/e/"+strconv.Itoa(n)), "Repeats")
	testing.SkipHeights(86400/5 + 1)
	has(t, Render(strconv.Itoa(id)), "recurring expense(s) due")
	testing.SetRealm(testing.NewUserRealm(di))
	uassert.Equal(t, 1, RunRecurring(cross(cur), id))
	k := getKitty(id)
	uassert.Equal(t, int64(80_000_000), k.spent)
	uassert.Equal(t, n, k.event(k.count).Ref)
	uassert.Equal(t, bo, k.event(k.count).Author) // logged for whoever set it, not di
	testing.SetRealm(testing.NewUserRealm(bo))
	SetRecurring(cross(cur), id, n, 0)
	uassert.Equal(t, "", Recurring(id))
	uassert.Equal(t, "ok", Audit(id))
}

func TestExtraAPI(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	uassert.True(t, strings.HasPrefix(PlanFor(id, di), string(di)+">"))
	uassert.Equal(t, 1, len(ExpensesOf(id, ada, 10)))
	uassert.Equal(t, 0, len(ExpensesOf(id, di, 10)))
	// Addresses are normalised like everywhere else in the read API.
	uassert.Equal(t, PlanFor(id, di), PlanFor(id, address(strings.ToUpper(string(di)))))
	ids := Search("friday NIGHT", 5)
	uassert.True(t, len(ids) >= 1 && ids[0] == id)
	uassert.Equal(t, 0, len(Search("", 5)))
	s := Settings(id)
	uassert.True(t, strings.HasPrefix(s, "{\"id\":"+strconv.Itoa(id)))
	uassert.True(t, strings.Contains(s, "\"unit\":\"GNOT\""))
}

func TestExtraPages(cur realm, t *testing.T) {
	id := newNightOut(cur)
	nightOutExpenses(cur, id)
	sid := strconv.Itoa(id)
	has(t, Render(sid+"/ledger"), "| ada | bo | cy | di |")
	has(t, Render(sid+"/unseen/di"), "expenses to check")
	testing.SetRealm(testing.NewUserRealm(ada))
	Ack(cross(cur), id, 2)
	has(t, Render(sid+"/unseen/ada"), "has seen every expense")
	has(t, Render(sid+"/disputes"), "No open disputes")
	has(t, Render(sid+"/recurring"), "Nothing repeats yet")
	has(t, Render(sid), "Running ledger")
	has(t, Render("api"), "/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle)") // a gnoweb path, not a package path
	has(t, Render("help"), "`@flat`")
	has(t, Render("api"), "PlanFor(id, addr)")
}

func TestRecurringDropsBrokenSchedule(cur realm, t *testing.T) {
	id := newNightOut(cur)
	testing.SetRealm(testing.NewUserRealm(bo))
	broken := AddExpense(cross(cur), id, "10", "", "all", "")
	fine := AddExpense(cross(cur), id, "20", "", "all", "")
	SetRecurring(cross(cur), id, broken, 1)
	SetRecurring(cross(cur), id, fine, 1)
	Void(cross(cur), id, broken, "")
	testing.SkipHeights(86400/5 + 1)
	// The voided one is dropped; the other still runs.
	uassert.Equal(t, 1, RunRecurring(cross(cur), id))
	uassert.True(t, strings.HasPrefix(Recurring(id), strconv.Itoa(fine)+":1:"), Recurring(id))
	uassert.Equal(t, "ok", Audit(id))
}

func TestCleanTextDropsInvisible(t *testing.T) {
	s, err := cleanText("ab‮cd​ ef\n", 64)
	uassert.NoError(t, err)
	uassert.Equal(t, "abcd ef", s)
}
