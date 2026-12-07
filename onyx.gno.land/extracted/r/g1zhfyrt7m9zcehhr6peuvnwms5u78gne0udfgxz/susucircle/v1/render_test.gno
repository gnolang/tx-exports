package susucircle

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// demoState builds the same picture judges see on the testnet: one circle
// that has paid out round 1 and is half-way through round 2, plus one
// circle still taking members.
func demoState(cur realm, t *testing.T) (running, open uint64) {
	reset()
	running = newFullCircle(cur, t, contribution, ama, kofi, esi)
	for _, m := range []address{ama, kofi, esi, esi} {
		deposit(cur, m, running)
	}
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(yaw))
	open = CreateCircle(cross(cur), "Tesano traders", 4, 500_000, testRoundMinutes, false)
	return running, open
}

func TestRenderPages(cur realm, t *testing.T) {
	running, _ := demoState(cur, t)
	_ = running

	type page struct {
		path string
		want []string
	}
	pages := []page{
		{"", []string{
			"# 🫙 SusuCircle",
			"## 🟢 Open circles",
			"[Tesano traders](" + webPath + ":c/2)",
			"Take a seat](" + webPath + "$help&func=Join&id=2)",
			"## 🔄 Running circles",
			"| 2 of 3 |",
			"3 GNOT in 1 payout |",
			"| in 1h 0m |", // round 2 just opened
			"roundMinutes=10080&inviteOnly=false",
			"not affiliated",
		}},
		{"c/1", []string{
			"# 🫙 Test circle",
			"**ACTIVE**",
			"## Round 2 of 3",
			"1 GNOT of 3 GNOT (1/3 paid)",
			"$help&func=Deposit&id=1&.send=1000000ugnot",
			"| 3 | [g1v4ek…0ghg]", // esi has paid round 2
			"✅ paid",
			"⏳ due",
			"💰 3 GNOT",
			"## Round history",
			"| 1h 0m |", // time to pay each round
			"**Pay by:**",
			"(1h 0m left)",
			"| 🟢 100% |", // every member paid on time so far
		}},
		{"c/2", []string{"🟢 **OPEN**", "Filling up: 3 seats left", "_free seat_", "No pot has been paid out yet"}},
		{"u/" + kofi.String(), []string{"Test circle", "collects this round", "**Paid in:** 1 GNOT", "**Collected:** 0 GNOT", "· in 1h 0m"}},
		{"u/" + ama.String(), []string{"**Collected:** 3 GNOT", "⏳ [pay 1 GNOT]"}},
		{"u/" + adjoa.String(), []string{"Not in any circle yet"}},
		{"c/99", []string{"# Not found", "no circle #99"}},
		{"c/abc", []string{"# Not found"}},
		{"u/not-an-address", []string{"# Not found"}},
		{"elsewhere", []string{"# Not found"}},
	}
	for _, p := range pages {
		out := Render(p.path)
		for _, w := range p.want {
			if !strings.Contains(out, w) {
				t.Errorf("Render(%q) is missing %q\n---\n%s", p.path, w, out)
			}
		}
	}
}

// Circle names are user input and must never become live markdown.
func TestRenderEscapesNames(cur realm, t *testing.T) {
	reset()
	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(ama))
	id := CreateCircle(cross(cur), "[win](https://x.io) <b>*hi*</b>", 3, 1_000, testRoundMinutes, false)
	_ = id

	for _, path := range []string{"", "c/1", "u/" + ama.String()} {
		out := Render(path)
		uassert.False(t, strings.Contains(out, "[win](https"), "raw link in "+path)
		uassert.False(t, strings.Contains(out, "<b>"), "raw html in "+path)
		uassert.True(t, strings.Contains(out, `\[win\]\(https\://x\.io\) \<b\>\*hi\*\</b\>`), "escaped name in "+path)
	}
}

// An overdue round shows how late it is and offers anyone the resolve
// link; once resolved, the circle page tells the whole story.
func TestRenderTimeout(cur realm, t *testing.T) {
	reset()
	id := newFullCircle(cur, t, contribution, ama, kofi, esi)
	deposit(cur, kofi, id)
	testing.SkipHeights(pastDeadline)
	deposit(cur, esi, id)

	page := Render("c/1")
	for _, w := range []string{
		"**⏰ Overdue:**",
		"5s ago",
		"$help&func=ResolveRound&id=1",
		"**anyone**",
		"✅ paid",
		"🐢 paid late",
		"⚠️ overdue",
		"| 🔴 50% |", // Esi: her only payment was late
	} {
		if !strings.Contains(page, w) {
			t.Errorf("overdue page is missing %q\n---\n%s", w, page)
		}
	}
	home := Render("")
	uassert.True(t, strings.Contains(home, "⏰ overdue 5s"), home)

	resolve(cur, yaw, id)
	page = Render("c/1")
	for _, w := range []string{
		"⏰ **DEFAULTED**",
		"## ⏰ Closed after a missed deadline",
		"Round 1 was due",
		"| Refunded | Amount |",
		"**Defaulted:** [g1v9kk…5ngu]",
		"↩️ refunded",
		"❌ defaulted",
		"| 🔴 0% |", // Ama never paid
	} {
		if !strings.Contains(page, w) {
			t.Errorf("resolved page is missing %q\n---\n%s", w, page)
		}
	}
	uassert.False(t, strings.Contains(page, "func=Deposit"), "no pay link on a closed circle")
	uassert.False(t, strings.Contains(page, "func=ResolveRound"), "no resolve link once resolved")

	home = Render("")
	uassert.True(t, strings.Contains(home, "missed its deadline; 2 payments refunded, 1 member marked as defaulted"), home)
	ama := Render("u/" + ama.String())
	uassert.True(t, strings.Contains(ama, "❌ defaulted in round 1"), ama)
}
