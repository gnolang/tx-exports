package versura_test

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	versura "gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v3"
	uinit "gno.land/r/sys/users/init"
)

// These tests live in an external package so the realm sees a real,
// separate caller: versura only accepts plain user calls, and SetRealm
// only takes effect across a realm boundary.

const g = uint64(1_000_000)

var (
	registered bool
	realmAddr  = chain.PackageAddress("gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v3")
	organizer  = chain.PackageAddress("gno.land/r/test/organizer")
	stranger   = chain.PackageAddress("gno.land/r/test/stranger") // never registered
	payA       = chain.PackageAddress("gno.land/r/test/payA")
	payC       = chain.PackageAddress("gno.land/r/test/payC")
)

func donorAddr(i int) address {
	return chain.PackageAddress("gno.land/r/test/donor" + strconv.Itoa(i))
}

// setup registers test users once (at height 0), then sets height 100.
func setup(t *testing.T, rlm realm) {
	if !registered {
		testing.SetHeight(0)
		uinit.RegisterUser(cross(rlm), "orga", organizer)
		for i := 1; i <= 30; i++ {
			uinit.RegisterUser(cross(rlm), "donor"+strconv.Itoa(i), donorAddr(i))
		}
		registered = true
	}
	testing.SetHeight(100)
}

// send sets the coins attached to the next call and issues them to the realm.
// Call testing.SetRealm after it, in the frame that makes the call.
func send(amount uint64) {
	if amount == 0 {
		testing.SetOriginSend(nil)
		return
	}
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

func balance(a address) uint64 {
	b := banker.NewReadonlyBanker()
	return uint64(b.GetCoins(a).AmountOf("ugnot"))
}

// newRound creates a round (end height 200) with projects 1=A (payA) and 2=C (payC).
func newRound(pool, bps uint64, rlm realm) int {
	send(pool)
	id := versura.CreateRound(cross(rlm), "Test", "", "", 200, 100_000, 5*g, bps, true, false, 10000)
	send(0)
	versura.AddProject(cross(rlm), id, "A", "project A", payA)
	versura.AddProject(cross(rlm), id, "C", "project C", payC)
	return id
}

func donate(_ address, id, pid int, amt uint64, rlm realm) {
	send(amt)
	versura.Donate(cross(rlm), id, pid)
}

func finalize(id int, rlm realm) {
	testing.SetHeight(200)
	versura.Finalize(cross(rlm), id)
}

func match(t *testing.T, id, pid int) uint64 {
	_, _, _, m := versura.ProjectInfo(id, pid)
	return m
}

func TestFullRoundVector2(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(84*g, 0, cur)
	for i := 1; i <= 4; i++ {
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 1, 1*g, cur)
	}
	for i := 5; i <= 13; i++ {
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 2, 1*g, cur)
	}
	status, pool, donated, _, donors, projects := versura.RoundInfo(id)
	uassert.Equal(t, "Open", status)
	uassert.Equal(t, 84*g+13*g, pool+donated) // realm holds pool + donations until payouts
	uassert.Equal(t, 13, donors)
	uassert.Equal(t, 2, projects)

	// live estimate equals the final result
	estA, estC := match(t, id, 1), match(t, id, 2)
	uassert.Equal(t, 12*g, estA)
	uassert.Equal(t, 72*g, estC)

	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: round has not ended", func() { versura.Finalize(cross(cur), id) })
	testing.SetHeight(200)
	testing.SetRealm(testing.NewUserRealm(donorAddr(20)))
	uassert.AbortsWithMessage(t, cur, "versura: round is closed", func() { donate(donorAddr(20), id, 1, 1*g, cur) })
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: round already finalized", func() { versura.Finalize(cross(cur), id) })

	uassert.Equal(t, estA, match(t, id, 1))
	uassert.Equal(t, estC, match(t, id, 2))
	status, _, _, refund, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, "Finalized", status)
	uassert.Equal(t, uint64(0), refund)

	beforeA, beforeC := balance(payA), balance(payC)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	versura.Distribute(cross(cur), id, 0)
	status, _, _, _, _, _ = versura.RoundInfo(id)
	uassert.Equal(t, "Distributed", status)
	uassert.Equal(t, 4*g+12*g, balance(payA)-beforeA)
	uassert.Equal(t, 9*g+72*g, balance(payC)-beforeC)
	uassert.AbortsWithMessage(t, cur, "versura: round is not awaiting distribution", func() { versura.Distribute(cross(cur), id, 0) })

	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.RefundRemainder(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "versura: refund already paid", func() { versura.RefundRemainder(cross(cur), id) })
}

func TestVector3CapAndRefund(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(84*g, 5000, cur)
	for i := 1; i <= 4; i++ {
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 1, 1*g, cur)
	}
	for i := 5; i <= 13; i++ {
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 2, 1*g, cur)
	}
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	uassert.Equal(t, 12*g, match(t, id, 1))
	uassert.Equal(t, 42*g, match(t, id, 2))
	_, _, _, refund, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, 30*g, refund)

	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "versura: distribute first", func() { versura.RefundRemainder(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	versura.Distribute(cross(cur), id, 1) // batch of one
	status, _, _, _, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, "Finalized", status)
	versura.Distribute(cross(cur), id, 1)
	status, _, _, _, _, _ = versura.RoundInfo(id)
	uassert.Equal(t, "Distributed", status)

	before := balance(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.RefundRemainder(cross(cur), id)
	uassert.Equal(t, 30*g, balance(organizer)-before)
}

func TestVector6OverCapRejectedStateUnchanged(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 4*g, cur)
	d0, don0, score0, _ := versura.ProjectInfo(id, 1)
	uassert.AbortsWithMessage(t, cur, "versura: over the per-donor cap of 5000000 ugnot for one project", func() {
		testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
		donate(donorAddr(1), id, 1, 2*g, cur) // 4 + 2 > 5
	})
	d1, don1, score1, _ := versura.ProjectInfo(id, 1)
	uassert.Equal(t, d0, d1)
	uassert.Equal(t, don0, don1)
	uassert.Equal(t, score0, score1)
	uassert.Equal(t, 4*g, versura.DonorTotal(id, 1, donorAddr(1)))
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 1*g, cur) // exactly at the cap is fine
	uassert.Equal(t, 5*g, versura.DonorTotal(id, 1, donorAddr(1)))
}

func TestRepeatedDonationsAggregate(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 1*g, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 1*g, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	donate(donorAddr(2), id, 2, 2*g, cur)
	donorsA, _, scoreA, _ := versura.ProjectInfo(id, 1)
	_, _, scoreC, _ := versura.ProjectInfo(id, 2)
	uassert.Equal(t, scoreC, scoreA) // 1+1 from one donor == 2 from one donor
	uassert.Equal(t, 1, donorsA)
}

func TestRejectedPaths(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(10*g, 0, cur)

	send(0)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: send ugnot to donate", func() { versura.Donate(cross(cur), id, 1) })

	// wrong denom
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: int64(g)}})
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: only ugnot is accepted", func() { versura.Donate(cross(cur), id, 1) })

	// below minimum (100000)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: below minimum donation of 100000 ugnot", func() { donate(donorAddr(1), id, 1, 99_999, cur) })

	// no registered name
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "versura: register a name in r/sys/users first", func() { donate(stranger, id, 1, 1*g, cur) })

	// unknown round / project
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: round not found", func() { donate(donorAddr(1), 9999, 1, 1*g, cur) })
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: project not found", func() { donate(donorAddr(1), id, 99, 1*g, cur) })

	// only the organizer adds projects
	send(0)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: only the organizer can add projects", func() {
		versura.AddProject(cross(cur), id, "X", "", payA)
	})

	// create-round guards
	send(5 * g)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "versura: register a name in r/sys/users first", func() {
		versura.CreateRound(cross(cur), "N", "", "", 300, 1, 2, 0, false, false, 10000)
	})
	send(0)
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "versura: send a matching pool in ugnot", func() {
		versura.CreateRound(cross(cur), "N", "", "", 300, 1, 2, 0, false, false, 10000)
	})
	send(5 * g)
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "versura: endHeight must be in the future", func() {
		versura.CreateRound(cross(cur), "N", "", "", 100, 1, 2, 0, false, false, 10000)
	})
	uassert.AbortsWithMessage(t, cur, "versura: perDonorCap below minDonation", func() {
		versura.CreateRound(cross(cur), "N", "", "", 300, 5, 2, 0, false, false, 10000)
	})
}

func TestSelfDonationBlocked(cur realm, t *testing.T) {
	setup(t, cur)
	send(10 * g)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := versura.CreateRound(cross(cur), "Self", "", "", 200, 100_000, 5*g, 0, false, false, 10000)
	send(0)
	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.AddProject(cross(cur), id, "Mine", "", donorAddr(1))
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: a project's payout address cannot donate to it", func() {
		donate(donorAddr(1), id, 1, 1*g, cur)
	})
}

func TestNoDonationsRefundsWholePool(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(50*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	_, _, _, refund, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, 50*g, refund)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	versura.Distribute(cross(cur), id, 0)
	before := balance(organizer)
	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.RefundRemainder(cross(cur), id)
	uassert.Equal(t, 50*g, balance(organizer)-before)
}

func TestSingleDonorGetsNoMatch(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(20*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 5*g, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	uassert.Equal(t, uint64(0), match(t, id, 1))
	_, _, _, refund, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, 20*g, refund)
}

func TestRender(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 1*g, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	donate(donorAddr(2), id, 1, 1*g, cur)
	sid := strconv.Itoa(id)

	uassert.True(t, strings.Contains(versura.Render(""), "Test (demo)"))

	round := versura.Render("round/" + sid)
	uassert.True(t, strings.Contains(round, "Demo round seeded by the project author. Not organic usage."))
	uassert.True(t, strings.Contains(round, "Estimated match"))
	uassert.True(t, strings.Contains(round, "gnokey maketx call"))

	proj := versura.Render("round/" + sid + "/project/1")
	uassert.True(t, strings.Contains(proj, "Donor audit trail"))
	uassert.True(t, strings.Contains(proj, donorAddr(1).String()))

	uassert.True(t, strings.Contains(versura.Render("round/"+sid+"/results"), "not been finalized"))
	uassert.True(t, strings.Contains(versura.Render("how"), "Sybil mitigation"))
	uassert.True(t, strings.Contains(versura.Render("round/"+sid+"/json"), "\"projects\":["))

	// graceful unknowns
	uassert.True(t, strings.Contains(versura.Render("round/99999"), "Not found"))
	uassert.True(t, strings.Contains(versura.Render("round/"+sid+"/project/99"), "Not found"))
	uassert.True(t, strings.Contains(versura.Render("nonsense"), "Not found"))

	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	res := versura.Render("round/" + sid + "/results")
	uassert.True(t, strings.Contains(res, "Check: pool"))
	uassert.True(t, strings.Contains(res, "How this was calculated"))
}

func TestTopUpPoolGrowsMatching(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newRound(50*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	donate(donorAddr(1), id, 1, 1*g, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	donate(donorAddr(2), id, 1, 1*g, cur)

	// a sponsor (any named user) adds to the pool while the round is open
	send(25 * g)
	testing.SetRealm(testing.NewUserRealm(donorAddr(3)))
	versura.TopUpPool(cross(cur), id)
	_, pool, _, _, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, 75*g, pool)
	uassert.True(t, strings.Contains(versura.RoundJSON(id), `"toppedUp":25000000`))

	// guards: nothing attached, unregistered caller, closed round
	send(0)
	testing.SetRealm(testing.NewUserRealm(donorAddr(3)))
	uassert.AbortsWithMessage(t, cur, "versura: send ugnot to top up", func() { versura.TopUpPool(cross(cur), id) })
	send(1 * g)
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "versura: register a name in r/sys/users first", func() { versura.TopUpPool(cross(cur), id) })
	testing.SetHeight(250)
	send(1 * g)
	testing.SetRealm(testing.NewUserRealm(donorAddr(3)))
	uassert.AbortsWithMessage(t, cur, "versura: round is closed", func() { versura.TopUpPool(cross(cur), id) })
	testing.SetHeight(100)

	// the books still balance after finalize and payout
	testing.SetHeight(250)
	testing.SetRealm(testing.NewUserRealm(donorAddr(4)))
	finalize(id, cur)
	_, _, _, refund, _, _ := versura.RoundInfo(id)
	testing.SetRealm(testing.NewUserRealm(donorAddr(5)))
	versura.Distribute(cross(cur), id, 0)
	uassert.Equal(t, 75*g+2*g, balance(payA)+balance(payC)+refund)
}

func TestRoundTextLimitsAndSanitizedRender(cur realm, t *testing.T) {
	setup(t, cur)
	long := strings.Repeat("x", 801)
	send(5 * g)
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "versura: description longer than 800 characters", func() {
		versura.CreateRound(cross(cur), "N", long, "", 300, 1, 2, 0, false, false, 10000)
	})
	uassert.AbortsWithMessage(t, cur, "versura: link must start with https:// and be at most 200 characters", func() {
		versura.CreateRound(cross(cur), "N", "ok", "javascript:alert(1)", 300, 1, 2, 0, false, false, 10000)
	})
	uassert.AbortsWithMessage(t, cur, "versura: name longer than 80 characters", func() {
		versura.CreateRound(cross(cur), strings.Repeat("n", 81), "", "", 300, 1, 2, 0, false, false, 10000)
	})

	id := versura.CreateRound(cross(cur), "Open source <b>tools</b>", "We fund **docs** and tests.\n<script>alert(1)</script>", "https://example.org/round", 300, 1, 2, 0, false, false, 10000)
	out := versura.Render("round/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(out, "Created by **orga**"))
	uassert.True(t, strings.Contains(out, "More about this round"))
	uassert.False(t, strings.Contains(out, "\n<script>")) // a line-starting HTML block is neutralized
	uassert.True(t, strings.Contains(out, "\\<script>"))
	uassert.False(t, strings.Contains(out, "<b>")) // the title is escaped as inline text
	j := versura.RoundJSON(id)
	uassert.True(t, strings.Contains(j, `"organizerName":"orga"`))
	uassert.True(t, strings.Contains(j, `"link":"https://example.org/round"`))
}

func TestOpenSubmissions(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	send(10 * g)
	testing.SetRealm(testing.NewUserRealm(organizer))
	open := versura.CreateRound(cross(cur), "Open", "", "", 300, 1, 2, 0, false, true, 10000)
	send(10 * g)
	testing.SetRealm(testing.NewUserRealm(organizer))
	closed := versura.CreateRound(cross(cur), "Closed", "", "", 300, 1, 2, 0, false, false, 10000)

	// a registered stranger-to-the-round adds its own project
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	p := versura.SubmitProject(cross(cur), open, "Lamp", "d", payA)
	uassert.Equal(t, 1, p)
	// the same name cannot add a second one
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	uassert.AbortsWithMessage(t, cur, "versura: you already submitted a project to this round", func() { versura.SubmitProject(cross(cur), open, "Again", "", payC) })
	// a different name can
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	uassert.Equal(t, 2, versura.SubmitProject(cross(cur), open, "Second", "", payC))
	// the organizer can still add projects, and is not limited by the one-per-name rule
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.Equal(t, 3, versura.AddProject(cross(cur), open, "Org", "", payA))
	// a round without open submissions refuses
	testing.SetRealm(testing.NewUserRealm(donorAddr(3)))
	uassert.AbortsWithMessage(t, cur, "versura: this round does not accept open submissions", func() { versura.SubmitProject(cross(cur), closed, "X", "", payA) })
	// unregistered callers, bad input and non-organizer AddProject are refused
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsWithMessage(t, cur, "versura: register a name in r/sys/users first", func() { versura.SubmitProject(cross(cur), open, "X", "", payA) })
	testing.SetRealm(testing.NewUserRealm(donorAddr(4)))
	uassert.AbortsWithMessage(t, cur, "versura: project name required", func() { versura.SubmitProject(cross(cur), open, "", "", payA) })
	uassert.AbortsWithMessage(t, cur, "versura: only the organizer can add projects", func() { versura.AddProject(cross(cur), open, "Z", "", payA) })
	// a failed submission does not use up the one allowed attempt
	uassert.Equal(t, 4, versura.SubmitProject(cross(cur), open, "Fourth", "", payA))
	// closed after the end height
	testing.SetHeight(400)
	testing.SetRealm(testing.NewUserRealm(donorAddr(5)))
	uassert.AbortsWithMessage(t, cur, "versura: round is closed", func() { versura.SubmitProject(cross(cur), open, "Late", "", payA) })
	testing.SetHeight(100)
	// Render exposes the flag
	uassert.True(t, strings.Contains(versura.Render("round/"+strconv.Itoa(open)+"/json"), "\"openSubmissions\":true"))
	uassert.True(t, strings.Contains(versura.Render("round/"+strconv.Itoa(closed)+"/json"), "\"openSubmissions\":false"))
}

// newAllowRound creates a round with the given unlisted weight (bps) and projects 1=A, 2=C.
func newAllowRound(pool, unlisted uint64, rlm realm) int {
	send(pool)
	id := versura.CreateRound(cross(rlm), "Allow", "", "", 200, 100_000, 5*g, 0, true, false, unlisted)
	send(0)
	versura.AddProject(cross(rlm), id, "A", "project A", payA)
	versura.AddProject(cross(rlm), id, "C", "project C", payC)
	return id
}

func listed(ids ...int) string {
	out := ""
	for i, n := range ids {
		if i > 0 {
			out += ", "
		}
		out += donorAddr(n).String()
	}
	return out
}

func TestAllowlistNoPowerForUnlisted(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newAllowRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.Equal(t, 2, versura.ListWallets(cross(cur), id, listed(1, 2)))
	uassert.Equal(t, 0, versura.ListWallets(cross(cur), id, listed(1))) // already listed: nothing added
	uassert.True(t, versura.IsListed(id, donorAddr(1)))
	uassert.False(t, versura.IsListed(id, donorAddr(3)))
	uassert.Equal(t, uint64(10000), versura.DonorWeight(id, donorAddr(1)))
	uassert.Equal(t, uint64(0), versura.DonorWeight(id, donorAddr(3)))
	for i := 1; i <= 2; i++ { // two listed backers for A
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 1, 1*g, cur)
	}
	for i := 3; i <= 6; i++ { // four unlisted backers for C: matching power zero
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 2, 1*g, cur)
	}
	uassert.Equal(t, 10*g, match(t, id, 1)) // the listed pair earns the whole pool
	uassert.Equal(t, uint64(0), match(t, id, 2))
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	// the unlisted project is still paid every gift, in full
	beforeC := balance(payC)
	testing.SetRealm(testing.NewUserRealm(donorAddr(2)))
	versura.Distribute(cross(cur), id, 0)
	uassert.Equal(t, 4*g, balance(payC)-beforeC)
}

func TestAllowlistQuarterPowerMatchesTheReferenceMaths(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newAllowRound(10*g, 2500, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.ListWallets(cross(cur), id, listed(7, 8))
	for i := 9; i <= 10; i++ { // two unlisted backers for A, at 25%
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 1, 1*g, cur)
	}
	for i := 7; i <= 8; i++ { // two listed backers for C, at full power
		testing.SetRealm(testing.NewUserRealm(donorAddr(i)))
		donate(donorAddr(i), id, 2, 1*g, cur)
	}
	// expected values come from the independent JavaScript engine (weightedScore + allocate)
	uassert.Equal(t, uint64(588_235), match(t, id, 1))
	uassert.Equal(t, uint64(9_411_764), match(t, id, 2))
	testing.SetRealm(testing.NewUserRealm(donorAddr(1)))
	finalize(id, cur)
	_, _, _, refund, _, _ := versura.RoundInfo(id)
	uassert.Equal(t, uint64(1), refund)
}

func TestAllowlistWeightIsFrozenAtTheFirstGift(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newAllowRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(11)))
	donate(donorAddr(11), id, 1, 1*g, cur)
	uassert.Equal(t, uint64(0), versura.DonorWeight(id, donorAddr(11)))
	testing.SetRealm(testing.NewUserRealm(organizer))
	versura.ListWallets(cross(cur), id, listed(11, 12)) // 11 is listed AFTER giving; 12 before giving
	uassert.Equal(t, uint64(0), versura.DonorWeight(id, donorAddr(11)))      // still frozen at zero
	uassert.Equal(t, uint64(10000), versura.DonorWeight(id, donorAddr(12)))  // not given yet: full
	testing.SetRealm(testing.NewUserRealm(donorAddr(11)))
	donate(donorAddr(11), id, 1, 1*g, cur) // a top-up keeps the frozen weight
	uassert.Equal(t, uint64(0), versura.DonorWeight(id, donorAddr(11)))
	_, _, score, _ := versura.ProjectInfo(id, 1)
	uassert.Equal(t, uint64(0), score)
	testing.SetRealm(testing.NewUserRealm(donorAddr(12)))
	donate(donorAddr(12), id, 1, 1*g, cur)
	_, _, score, _ = versura.ProjectInfo(id, 1)
	uassert.Equal(t, uint64(1_000_000_000), score)
}

func TestAllowlistGuards(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newAllowRound(10*g, 0, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(13)))
	uassert.AbortsWithMessage(t, cur, "versura: only the organizer can list wallets", func() { versura.ListWallets(cross(cur), id, listed(1)) })
	testing.SetRealm(testing.NewUserRealm(organizer))
	uassert.AbortsWithMessage(t, cur, "versura: invalid wallet address: nope", func() { versura.ListWallets(cross(cur), id, "nope") })
	many := listed(1)
	for i := 0; i < 50; i++ {
		many += ", " + listed(2)
	}
	uassert.AbortsWithMessage(t, cur, "versura: too many wallets in one call (max 50)", func() { versura.ListWallets(cross(cur), id, many) })
	// bad round settings
	send(10 * g)
	uassert.AbortsWithMessage(t, cur, "versura: unlistedBps above 10000", func() {
		versura.CreateRound(cross(cur), "X", "", "", 300, 1, 2, 0, false, false, 10001)
	})
	send(10 * g)
	uassert.AbortsWithMessage(t, cur, "versura: perDonorCap above 100000000000 ugnot", func() {
		versura.CreateRound(cross(cur), "X", "", "", 300, 1, 100_000_000_001, 0, false, false, 10000)
	})
	// closed round
	testing.SetHeight(200)
	uassert.AbortsWithMessage(t, cur, "versura: round is closed", func() { versura.ListWallets(cross(cur), id, listed(1)) })
	testing.SetHeight(100)
}

func TestAllowlistShownInRenderAndJSON(cur realm, t *testing.T) {
	setup(t, cur)
	testing.SetRealm(testing.NewUserRealm(organizer))
	id := newAllowRound(10*g, 2500, cur)
	testing.SetRealm(testing.NewUserRealm(donorAddr(14)))
	donate(donorAddr(14), id, 1, 1*g, cur)
	js := versura.Render("round/" + strconv.Itoa(id) + "/json")
	uassert.True(t, strings.Contains(js, "\"unlistedBps\":2500"))
	uassert.True(t, strings.Contains(js, "\"listedCount\":0"))
	uassert.True(t, strings.Contains(js, "\"wmoney\":62500")) // 1 GNOT at 25%: 1e6 * 2500^2 / 1e8
	uassert.True(t, strings.Contains(versura.Render("round/"+strconv.Itoa(id)), "Allowlist round"))
	page := versura.Render("round/" + strconv.Itoa(id) + "/project/1")
	uassert.True(t, strings.Contains(page, "| Donor | Total | Weight |"))
	uassert.True(t, strings.Contains(page, " | 2500 |"))
}
