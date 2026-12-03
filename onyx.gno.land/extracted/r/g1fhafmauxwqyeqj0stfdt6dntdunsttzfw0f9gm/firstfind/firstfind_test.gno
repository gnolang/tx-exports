package firstfind

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g1fhafmauxwqyeqj0stfdt6dntdunsttzfw0f9gm/firstfind"

var (
	owner  = testutils.TestAddress("owner")
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	funder = testutils.TestAddress("funder")
	salt   = "0123456789abcdef-salt"
)

func ugnot(n int64) chain.Coins { return chain.Coins{{"ugnot", n}} }

func reset() {
	programs = avl.Tree{}
	reports = avl.Tree{}
	commitments = avl.Tree{}
	hunterPaid = avl.Tree{}
	nextProgram, nextReport, totalEscrow = 0, 0, 0
}


const demoName, demoScope = "Tavern Vault", "gno.land/r/demo/vault: deposit, withdraw"

func TestCreateProgramValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(1_000_000))
	uassert.AbortsWithMessage(t, cur, "escrow must cover the critical tier (8 GNOT)", func() {
		CreateProgram(cross(cur), "x", "y", 100_000, 500_000, 2_000_000, 8_000_000, 48)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	uassert.AbortsWithMessage(t, cur, "tiers must increase: low < medium < high < critical", func() {
		CreateProgram(cross(cur), "x", "y", 100_000, 100_000, 2_000_000, 8_000_000, 48)
	})
	uassert.AbortsWithMessage(t, cur, "triage window must be 1-2160 hours", func() {
		CreateProgram(cross(cur), "x", "y", 100_000, 500_000, 2_000_000, 8_000_000, 0)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{{"foo", 10_000_000}})
	uassert.AbortsWithMessage(t, cur, "send ugnot (and only ugnot) with this call", func() {
		CreateProgram(cross(cur), "x", "y", 100_000, 500_000, 2_000_000, 8_000_000, 48)
	})
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	id := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	uassert.Equal(t, 1, id)
	p := GetProgram(id)
	uassert.Equal(t, int64(10_000_000), p.Escrow)
	uassert.Equal(t, int64(10_000_000), TotalEscrow())
	uassert.True(t, HasActiveProgram(owner))
	uassert.False(t, HasActiveProgram(alice))
}

func TestCodeRealmCannotSendCoins(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	testing.SetOriginSend(ugnot(10_000_000))
	uassert.AbortsWithMessage(t, cur, "only direct user calls may send coins", func() {
		CreateProgram(cross(cur), "x", "y", 100_000, 500_000, 2_000_000, 8_000_000, 48)
	})
}

func TestAcceptPaysTier(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment("reentrancy in Withdraw", salt))

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the program owner can do this", func() { Accept(cross(cur), rid, "high") })

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "severity must be low, medium, high or critical", func() { Accept(cross(cur), rid, "huge") })
	Accept(cross(cur), rid, "High")

	r := GetReport(rid)
	uassert.Equal(t, StatusAccepted, r.Status)
	uassert.Equal(t, int64(2_000_000), r.Paid)
	// the hunter really received the high tier
	uassert.Equal(t, int64(2_000_000), banker.NewReadonlyBanker().GetCoins(alice).AmountOf("ugnot"))
	uassert.False(t, r.Late)
	p := GetProgram(pid)
	uassert.Equal(t, int64(8_000_000), p.Escrow)
	uassert.Equal(t, int64(2_000_000), p.PaidTotal)
	uassert.Equal(t, int64(8_000_000), TotalEscrow())

	uassert.AbortsWithMessage(t, cur, "report is already accepted", func() { Accept(cross(cur), rid, "low") })
}

func TestDuplicateMustPointToEarlierReport(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	first := Submit(cross(cur), pid, Commitment("bug A by alice", salt))
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	second := Submit(cross(cur), pid, Commitment("bug A by bob", salt))

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	// The owner cannot call alice's (earlier) report a duplicate of bob's.
	uassert.AbortsWithMessage(t, cur, "original was submitted after this report: this one has priority", func() {
		MarkDuplicate(cross(cur), first, second)
	})
	uassert.AbortsWithMessage(t, cur, "a report cannot duplicate itself", func() { MarkDuplicate(cross(cur), second, second) })
	MarkDuplicate(cross(cur), second, first)
	uassert.Equal(t, StatusDuplicate, GetReport(second).Status)
	uassert.Equal(t, first, GetReport(second).DuplicateOf)

	// A rejected report cannot serve as the original of a duplicate.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	third := Submit(cross(cur), pid, Commitment("bug B by bob", salt))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	Reject(cross(cur), first, "out of scope")
	uassert.AbortsWithMessage(t, cur, "original must be accepted or pending", func() { MarkDuplicate(cross(cur), third, first) })
}

func TestDuplicateAcrossProgramsRefused(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	p1 := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	p2 := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	a := Submit(cross(cur), p1, Commitment("x", salt))
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	b := Submit(cross(cur), p2, Commitment("y", salt))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "original belongs to another program", func() { MarkDuplicate(cross(cur), b, a) })
}

func TestSubmitRules(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "the owner cannot submit to its own program", func() {
		Submit(cross(cur), pid, Commitment("x", salt))
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "commitment must be 64 hex characters (sha256)", func() { Submit(cross(cur), pid, "abc") })
	c := Commitment("x", salt)
	Submit(cross(cur), pid, c)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "commitment already used", func() { Submit(cross(cur), pid, strings.ToUpper(c)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	for i := 0; i < MaxPendingPerHunter-1; i++ {
		Submit(cross(cur), pid, Commitment("bug "+string(rune('a'+i)), salt))
	}
	uassert.AbortsWithMessage(t, cur, "too many pending reports for this hunter", func() {
		Submit(cross(cur), pid, Commitment("one more", salt))
	})
	uassert.PanicsWithMessage(t, cur, "salt must be at least 16 bytes", func() { Commitment("x", "short") })
}

func TestLateAnswerCountsAgainstProgram(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48) // 48h window
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment("slow triage", salt))
	uassert.False(t, IsLate(rid))
	testing.SkipHeights(49 * 3600 / 5) // 49 hours
	uassert.True(t, IsLate(rid))
	uassert.True(t, strings.Contains(Render("program/1"), "| 1 | 0 | 0 | 0 | 1 | 1 |"))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	Accept(cross(cur), rid, "low")
	r := GetReport(rid)
	uassert.True(t, r.Late)
	uassert.Equal(t, 1, GetProgram(pid).Late)
	uassert.True(t, strings.Contains(Render("report/1"), "answered late"))
}

func TestEscrowLockedWhilePending(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginSend(ugnot(3_000_000))
	Fund(cross(cur), pid)
	uassert.Equal(t, int64(13_000_000), GetProgram(pid).Escrow)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment("pending bug", salt))

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "close the program first", func() { Withdraw(cross(cur), pid) })
	CloseProgram(cross(cur), pid)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "program is closed", func() { Submit(cross(cur), pid, Commitment("late", salt)) })
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "reports are still pending", func() { Withdraw(cross(cur), pid) })
	Reject(cross(cur), rid, "not reproducible")
	uassert.AbortsWithMessage(t, cur, "escrow unlocks one triage window after closing", func() { Withdraw(cross(cur), pid) })
	testing.SkipHeights(48*3600/5 + 1)
	Withdraw(cross(cur), pid)
	p := GetProgram(pid)
	uassert.Equal(t, int64(0), p.Escrow)
	uassert.Equal(t, int64(13_000_000), p.Withdrawn)
	uassert.Equal(t, int64(0), TotalEscrow())
	uassert.AbortsWithMessage(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur), pid) })
}

func TestAcceptNeedsEscrow(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48) // escrow 10, critical 8
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	a := Submit(cross(cur), pid, Commitment("crit 1", salt))
	b := Submit(cross(cur), pid, Commitment("crit 2", salt))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	Accept(cross(cur), a, "critical")
	uassert.AbortsWithMessage(t, cur, "escrow too low for this tier: fund the program first", func() { Accept(cross(cur), b, "critical") })
	uassert.False(t, HasActiveProgram(owner))
}

func TestRevealFlow(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	text := "Withdraw() pays before updating balance; PoC attached."
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment(text, salt))
	uassert.AbortsWithMessage(t, cur, "wait for the program's answer (or 90 days) before disclosing", func() {
		Reveal(cross(cur), rid, text, salt)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	Accept(cross(cur), rid, "medium")
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the hunter can reveal", func() { Reveal(cross(cur), rid, text, salt) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "text and salt do not match the commitment", func() { Reveal(cross(cur), rid, text+"!", salt) })
	Reveal(cross(cur), rid, text, salt)
	uassert.True(t, GetReport(rid).Revealed)
	uassert.True(t, strings.Contains(Render("report/1"), "PoC attached"))
	uassert.AbortsWithMessage(t, cur, "already revealed", func() { Reveal(cross(cur), rid, text, salt) })
}

func TestRevealAfterSilence(cur realm, t *testing.T) {
	reset()
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment("ignored bug", salt))
	testing.SkipHeights(91 * 24 * 3600 / 5)
	Reveal(cross(cur), rid, "ignored bug", salt)
	uassert.True(t, GetReport(rid).Revealed)
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "_No program yet._"))
	testing.IssueCoins(chain.PackageAddress(pkgPath), ugnot(100_000_000))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(ugnot(10_000_000))
	pid := CreateProgram(cross(cur), demoName, demoScope, 100_000, 500_000, 2_000_000, 8_000_000, 48)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	rid := Submit(cross(cur), pid, Commitment("x", salt))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(nil)
	Accept(cross(cur), rid, "low")
	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Vault"))
	uassert.True(t, strings.Contains(home, "| Paid to hunters | 0.1 GNOT |"))
	uassert.True(t, strings.Contains(Render("program/1"), "accepted · low · paid 0.1 GNOT"))
	uassert.True(t, strings.Contains(Render("program/99"), "Program not found"))
	uassert.True(t, strings.Contains(Render("report/99"), "Report not found"))
}

func TestGnotFormat(t *testing.T) {
	uassert.Equal(t, "1 GNOT", gnot(1_000_000))
	uassert.Equal(t, "0.1 GNOT", gnot(100_000))
	uassert.Equal(t, "2.000001 GNOT", gnot(2_000_001))
}
