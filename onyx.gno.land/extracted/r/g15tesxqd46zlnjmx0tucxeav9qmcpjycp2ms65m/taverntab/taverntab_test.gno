package taverntab

import (
	"chain"
	"chain/banker"
	"fmt"
	"strings"
	"testing"
)

// Valid bech32 test addresses (checksums and all — the realm would
// reject anything less, which is rather the point).
const (
	ari      = address("g1j7xv0t5futu02xqyq759cnefqnkqtvc6frldfh")
	bimo     = address("g1l09sz47shz5v4pfn2g0j7nnu7z49vf05577525")
	citra    = address("g1v4dgcl46mytdspsje5tckcgx4c395vwwpdjvh7")
	dimas    = address("g1w9mflx7gw06x9g6mmmjwjyvcgcqcd2anzr970m")
	eka      = address("g1vgluameu62wtwym04ls0fgtuf8vv7wkldtxqkk")
	outsider = address("g19skmjer626frjla5j0dhw20hnm3eag963stnus")
)

func reset() {
	tabs = nil
	testing.SetOriginSend(chain.Coins{})
}

// Note: testing.SetRealm is frame-scoped, so it is called inline in
// each test rather than hidden behind a helper.

func expectPanic(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected panic containing %q, but the call succeeded", substr)
	}
	if msg := fmt.Sprintf("%v", r); !strings.Contains(msg, substr) {
		t.Fatalf("expected panic containing %q, got %q", substr, msg)
	}
}

// attach simulates -send: the coins land at the realm and the
// message envelope says so.
func attachCoins(ugnot int64) {
	coins := chain.Coins{{Denom: "ugnot", Amount: ugnot}}
	testing.IssueCoins(chain.PackageAddress(pkgPath()), coins)
	testing.SetOriginSend(coins)
}

func realmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(pkgPath()), "ugnot")
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

// The whole story in one test: a hackathon weekend, four friends,
// weighted villa, subset taxis, a mistake voided, then everyone
// pays their line of the plan with real coins and the tab closes.
func TestHackathonWeekend(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ari))
	id := CreateTab(cross(cur), "Hackathon weekend", "Villa, food, taxis — Yogyakarta",
		string(bimo)+","+string(citra)+","+string(dimas))
	if id != 1 {
		t.Fatalf("first tab should be #1, got %d", id)
	}
	SetMyName(cross(cur), id, "Ari")
	testing.SetRealm(testing.NewUserRealm(bimo))
	SetMyName(cross(cur), id, "Bimo")
	testing.SetRealm(testing.NewUserRealm(citra))
	SetMyName(cross(cur), id, "Citra")
	testing.SetRealm(testing.NewUserRealm(dimas))
	SetMyName(cross(cur), id, "Dimas")

	// Bimo fronts the villa: 120 GNOT, Bimo carries a double share
	// (he took the big room), Dimas was not there the first night.
	testing.SetRealm(testing.NewUserRealm(bimo))
	AddExpense(cross(cur), id, "Villa, 2 nights", 120000000, "", "#1,#2:2,#3", "big room tax included")
	// Ari fronts dinner for everyone: 18.5 GNOT, equal.
	testing.SetRealm(testing.NewUserRealm(ari))
	AddExpense(cross(cur), id, "Dinner — nasi padang", 18500000, "", "", "")
	// Citra records a taxi Dimas fronted, three riders.
	testing.SetRealm(testing.NewUserRealm(citra))
	AddExpense(cross(cur), id, "Taxi to venue", 3000001, "#4", "#2,#3,#4", "1 ugnot of surge pricing")
	// A duplicate sneaks in, then gets voided with a reason.
	dup := AddExpense(cross(cur), id, "Dinner again?", 18500000, "#1", "", "")
	testing.SetRealm(testing.NewUserRealm(ari))
	VoidExpense(cross(cur), id, dup, "duplicate of #2")
	// Coffee run, everyone, odd amount on purpose.
	testing.SetRealm(testing.NewUserRealm(dimas))
	AddExpense(cross(cur), id, "Coffee ×4", 4000003, "", "", "")

	tab := tabs[0]
	nets := tab.nets()
	var sum int64
	for _, n := range nets {
		sum += n
	}
	if sum != 0 {
		t.Fatalf("balances must sum to zero, got %d (%v)", sum, nets)
	}
	// Villa shares: 120 GNOT over weights 1/2/1 = 30/60/30 exactly.
	if got := tab.expenses[0].shares; got[0].amount != 30000000 || got[1].amount != 60000000 || got[2].amount != 30000000 {
		t.Fatalf("villa shares wrong: %v", got)
	}
	// The 3,000,001 taxi: the stray ugnot goes to the earliest rider.
	if got := tab.expenses[2].shares; got[0].amount != 1000001 || got[1].amount != 1000000 || got[2].amount != 1000000 {
		t.Fatalf("taxi shares wrong: %v", got)
	}

	plan := planTransfers(nets)
	if len(plan) == 0 || len(plan) > 3 {
		t.Fatalf("4 people settle in at most 3 payments, got %v", plan)
	}
	if tab.obligations() <= len(plan) {
		t.Fatalf("plan should beat naive obligations (%d vs %d)", len(plan), tab.obligations())
	}

	// Everyone pays their line, with real coins moving.
	before := map[address]int64{}
	for _, m := range tab.members {
		before[m.addr] = balance(m.addr)
	}
	for _, tr := range plan {
		testing.SetRealm(testing.NewUserRealm(tab.members[tr.from].addr))
		attachCoins(tr.amount)
		Pay(cross(cur), id, "#"+itoa(tr.to+1))
		testing.SetOriginSend(chain.Coins{})
		if realmBalance() != 0 {
			t.Fatalf("realm must never hold funds, holds %d", realmBalance())
		}
	}
	if !IsSettled(id) {
		t.Fatalf("after paying the plan the tab must be settled: %v", tab.nets())
	}
	// Creditors actually received their money.
	for i, m := range tab.members {
		if nets[i] > 0 && balance(m.addr)-before[m.addr] != nets[i] {
			t.Fatalf("member %d received %d, was owed %d", i+1, balance(m.addr)-before[m.addr], nets[i])
		}
	}
	// And now it can close — and only by the creator.
	testing.SetRealm(testing.NewUserRealm(bimo))
	expectPanic(t, "only the tab creator", func() { CloseTab(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(ari))
	CloseTab(cross(cur), id)
	expectPanic(t, "closed", func() { AddExpense(cross(cur), id, "Late snack", 100, "", "", "") })
	ReopenTab(cross(cur), id)
}

func TestPayGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ari))
	id := CreateTab(cross(cur), "Guards", "", string(bimo)+","+string(citra))
	AddExpense(cross(cur), id, "Dinner", 9000000, "", "", "") // each owes Ari 3 GNOT

	// Overpaying bounces, with the exact limit in the message.
	testing.SetRealm(testing.NewUserRealm(bimo))
	attachCoins(3000001)
	expectPanic(t, "overpays", func() { Pay(cross(cur), id, "#1") })
	// Paying someone who is not owed bounces.
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	expectPanic(t, "not owed anything", func() { Pay(cross(cur), id, "#3") })
	// Paying yourself bounces.
	expectPanic(t, "yourself", func() { Pay(cross(cur), id, "#2") })
	// No coins attached bounces.
	testing.SetOriginSend(chain.Coins{})
	expectPanic(t, "-send", func() { Pay(cross(cur), id, "#1") })
	// A creditor trying to "pay" bounces.
	testing.SetRealm(testing.NewUserRealm(ari))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	expectPanic(t, "do not owe", func() { Pay(cross(cur), id, "#2") })
	// Outsiders cannot pay into a tab they are not on.
	testing.SetRealm(testing.NewUserRealm(outsider))
	expectPanic(t, "not a member", func() { Pay(cross(cur), id, "#1") })

	// Partial payments are fine, and the remainder stays exact.
	testing.SetRealm(testing.NewUserRealm(bimo))
	attachCoins(1000000)
	if left := Pay(cross(cur), id, "#1"); left != 2000000 {
		t.Fatalf("after paying 1 of 3 GNOT, 2 should remain, got %d", left)
	}
	attachCoins(2000000)
	if left := Pay(cross(cur), id, "#1"); left != 0 {
		t.Fatalf("bimo should be square, still owes %d", left)
	}
	// Double-paying the settled line bounces.
	attachCoins(1)
	expectPanic(t, "do not owe", func() { Pay(cross(cur), id, "#1") })
}

func TestPermissionsAndValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ari))
	// Checksum typo in a member address: rejected, not donated.
	expectPanic(t, "checksum", func() {
		CreateTab(cross(cur), "Typo", "", "g1l09sz47shz5v4pfn2g0j7nnu7z49vf05577526")
	})
	expectPanic(t, "at least two", func() { CreateTab(cross(cur), "Solo", "", "") })
	expectPanic(t, "duplicate", func() {
		CreateTab(cross(cur), "Twins", "", string(bimo)+","+string(bimo))
	})
	expectPanic(t, "must not be empty", func() { CreateTab(cross(cur), "  ", "", string(bimo)) })

	id := CreateTab(cross(cur), "Rules", "", string(bimo)+","+string(citra))
	testing.SetRealm(testing.NewUserRealm(outsider))
	expectPanic(t, "not a member", func() { AddExpense(cross(cur), id, "Sneaky", 100, "", "", "") })
	expectPanic(t, "not a member", func() { SetMyName(cross(cur), id, "Ghost") })
	testing.SetRealm(testing.NewUserRealm(bimo))
	expectPanic(t, "only the tab creator", func() { AddMember(cross(cur), id, string(eka)) })
	testing.SetRealm(testing.NewUserRealm(ari))
	if n := AddMember(cross(cur), id, string(eka)); n != 4 {
		t.Fatalf("eka should be member #4, got #%d", n)
	}
	expectPanic(t, "already a member", func() { AddMember(cross(cur), id, string(eka)) })

	// Expense validation.
	expectPanic(t, "positive", func() { AddExpense(cross(cur), id, "Free?", 0, "", "", "") })
	expectPanic(t, "cap", func() { AddExpense(cross(cur), id, "Yacht", MaxAmountUgnot+1, "", "", "") })
	expectPanic(t, "twice", func() { AddExpense(cross(cur), id, "Double", 100, "", "#1,#1", "") })
	expectPanic(t, "bad weight", func() { AddExpense(cross(cur), id, "Heavy", 100, "", "#1:1001", "") })
	expectPanic(t, "does not exist", func() { AddExpense(cross(cur), id, "Ghost", 100, "", "#9", "") })
	expectPanic(t, "no tab", func() { AddExpense(cross(cur), 99, "Nowhere", 100, "", "", "") })

	// Voiding: a bystander member cannot, the payer can, twice cannot.
	e := AddExpense(cross(cur), id, "Ari's round", 8000000, "", "", "")
	testing.SetRealm(testing.NewUserRealm(citra))
	expectPanic(t, "only the recorder", func() { VoidExpense(cross(cur), id, e, "did not like it") })
	testing.SetRealm(testing.NewUserRealm(ari))
	VoidExpense(cross(cur), id, e, "wrong amount")
	expectPanic(t, "already void", func() { VoidExpense(cross(cur), id, e, "again") })
	if !IsSettled(id) {
		t.Fatalf("voiding the only expense should square the tab")
	}

	// Closing an unsettled tab bounces.
	AddExpense(cross(cur), id, "Real dinner", 8000000, "", "", "")
	expectPanic(t, "not settled", func() { CloseTab(cross(cur), id) })
}

func TestVoidAfterSettlementFlipsPlan(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ari))
	id := CreateTab(cross(cur), "Oops", "", string(bimo))
	e := AddExpense(cross(cur), id, "Hotel", 10000000, "", "", "")
	testing.SetRealm(testing.NewUserRealm(bimo))
	attachCoins(5000000)
	Pay(cross(cur), id, "#1")
	if !IsSettled(id) {
		t.Fatalf("should be settled before the void")
	}
	// The hotel refunds Ari in full; the expense is voided. Now Ari
	// owes Bimo his 5 GNOT back, and the plan says so.
	testing.SetRealm(testing.NewUserRealm(ari))
	VoidExpense(cross(cur), id, e, "hotel refunded in full")
	plan := planTransfers(tabs[0].nets())
	if len(plan) != 1 || plan[0].from != 0 || plan[0].to != 1 || plan[0].amount != 5000000 {
		t.Fatalf("plan should flip to Ari→Bimo 5 GNOT, got %v", plan)
	}
}

func TestQueriesAndRender(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ari))
	id := CreateTab(cross(cur), "Render | [evil](https://x.example)", "desc",
		string(bimo)+","+string(citra))
	SetMyName(cross(cur), id, "Ari")
	AddExpense(cross(cur), id, "Dinner <script>alert(1)</script>", 9000001, "", "", "receipt: ipfs://example")

	if TabCount() != 1 || IsSettled(id) {
		t.Fatalf("basic queries wrong")
	}
	if BalanceOf(id, "#1") != 6000000 { // fronted 9,000,001, share 3,000,001
		t.Fatalf("ari net: got %d", BalanceOf(id, "#1"))
	}
	if BalanceOf(id, string(bimo)) != -3000000 {
		t.Fatalf("bimo net by address: got %d", BalanceOf(id, string(bimo)))
	}
	for name, out := range map[string]string{
		"Balances": Balances(id), "SettlementPlan": SettlementPlan(id),
		"ExportCSV": ExportCSV(id), "Stats": Stats(),
	} {
		if !strings.Contains(out, ",") || len(out) < 40 {
			t.Fatalf("%s looks empty: %q", name, out)
		}
	}
	if !strings.Contains(SettlementPlan(id), "3000000") {
		t.Fatalf("plan CSV missing amounts:\n%s", SettlementPlan(id))
	}

	home := Render("")
	page := Render("tab/1")
	how := Render("how")
	who := Render("who/" + string(bimo))
	for name, pageText := range map[string]string{"home": home, "tab": page, "how": how, "who": who} {
		if len(pageText) < 200 {
			t.Fatalf("%s page suspiciously short", name)
		}
		if strings.Contains(pageText, "<script>") || strings.Contains(pageText, "[evil](https://x.example)") {
			t.Fatalf("%s page renders user input live:\n%s", name, pageText)
		}
	}
	if !strings.Contains(page, "gnokey maketx call") || !strings.Contains(page, "-func Pay") {
		t.Fatalf("tab page must carry copy-paste payment commands")
	}
	if !strings.Contains(page, "3000000ugnot") {
		t.Fatalf("payment command must carry the exact amount")
	}
	if !strings.Contains(how, "NP-hard") {
		t.Fatalf("how page should keep the honesty note")
	}
	if !strings.Contains(Render("tab/99"), "No such tab") {
		t.Fatalf("missing tab should be a page, not a panic")
	}
}

func itoa(n int) string {
	return fmt.Sprintf("%d", n)
}
