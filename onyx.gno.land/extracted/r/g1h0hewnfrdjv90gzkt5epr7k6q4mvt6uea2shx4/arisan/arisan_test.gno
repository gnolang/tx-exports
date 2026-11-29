package arisan

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Spec parameters: 5 members, 10 GNOT contribution, 12 GNOT deposit,
// 10-block round window. All amounts in ugnot (1 GNOT = 1,000,000 ugnot).
const (
	testContribution = int64(10000000) // 10 GNOT
	testDeposit      = int64(12000000) // 12 GNOT
	testWindow       = int64(10)
	testStartHeight  = int64(1000)
)

const gnot = int64(1000000)

var pkgAddr = chain.PackageAddress("gno.land/r/g1h0hewnfrdjv90gzkt5epr7k6q4mvt6uea2shx4/arisan")

func resetTestState() {
	circles = nil
	nextCircleID = 0
}

func members() []address {
	return []address{
		testutils.TestAddress("m1"),
		testutils.TestAddress("m2"),
		testutils.TestAddress("m3"),
		testutils.TestAddress("m4"),
		testutils.TestAddress("m5"),
	}
}

func member6() address {
	return testutils.TestAddress("m6")
}

// NOTE on the test callers: testing.SetRealm only changes the realm of the
// frame it is called in, and a cross call takes its Previous caller from
// the current frame. A helper that merely sets the caller and returns does
// NOT change the caller of a later cross call in another frame. So every
// action helper below sets the caller AND makes its cross call in the same
// frame, with the SetRealm call inlined in its own body. (SetHeight,
// SetOriginSend and IssueCoins are machine-wide context settings, so they
// work from any frame.)

func createAs(cur realm, creator address, contribution int64, deposit int64, window int64, maxMembers int) int {
	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{})
	return CreateCircle(cross(cur), contribution, deposit, window, maxMembers)
}

func joinAs(cur realm, m address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: amount}})
	Join(cross(cur), id)
}

func startAs(cur realm, m address, id int) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{})
	Start(cross(cur), id)
}

func contributeAs(cur realm, m address, id int) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testContribution}})
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: testContribution}})
	Contribute(cross(cur), id)
}

func settleAs(cur realm, m address, id int) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{})
	Settle(cross(cur), id)
}

func exitAs(cur realm, m address, id int) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{})
	Exit(cross(cur), id)
}

func finishAs(cur realm, m address, id int) {
	testing.SetRealm(testing.NewUserRealm(m))
	testing.SetOriginSend(chain.Coins{})
	Finish(cross(cur), id)
}

// realmBalance returns the realm's actual ugnot balance.
func realmBalance(cur realm) int64 {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return bk.GetCoin(pkgAddr, "ugnot")
}

// balanceOf returns an address's actual ugnot balance.
func balanceOf(cur realm, addr address) int64 {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return bk.GetCoin(addr, "ugnot")
}

func contains(list []int, v int) bool {
	for _, x := range list {
		if x == v {
			return true
		}
	}
	return false
}

func allRounds() []int {
	return []int{1, 2, 3, 4, 5}
}

func roundsUpTo(j int) []int {
	r := []int{}
	for k := 1; k <= j; k++ {
		r = append(r, k)
	}
	return r
}

// newOpenCircle creates a spec circle with 5 members joined and returns its
// id. The circle is NOT started yet.
func newOpenCircle(cur realm, t *testing.T) (int, []address) {
	resetTestState()
	testing.SetHeight(testStartHeight)
	ms := members()
	id := createAs(cur, ms[0], testContribution, testDeposit, testWindow, 5)
	for _, m := range ms {
		joinAs(cur, m, id, testDeposit)
	}
	return id, ms
}

// startCircle starts the circle as its creator.
func startCircle(cur realm, id int, ms []address) {
	startAs(cur, ms[0], id)
}

// payRound makes the listed members pay the contribution for round r.
func payRound(cur realm, id int, r int, payers []address) {
	testing.SetHeight(testStartHeight + int64(r-1)*testWindow)
	for _, m := range payers {
		contributeAs(cur, m, id)
	}
}

// settleRoundAt settles round r (called at the height where round r+1 opens).
func settleRoundAt(cur realm, id int, r int, ms []address) {
	testing.SetHeight(testStartHeight + int64(r)*testWindow)
	settleAs(cur, ms[0], id)
}

// runScenario builds a fresh spec circle, runs it with the given payment
// plan (pay[i] = rounds member i pays, 1-based), settles every round,
// optionally has members exit after a round's settle (exits are
// [memberIdx, afterRound] pairs), then finishes. It returns the circle id.
func runScenario(cur realm, t *testing.T, pay map[int][]int, exits [][2]int) (int, []address) {
	id, ms := newOpenCircle(cur, t)
	startCircle(cur, id, ms)
	// The loop bound is re-read each iteration: the circle can shorten when
	// a member exits, and then there are fewer rounds to run.
	for r := 1; r <= FinalRound(id); r++ {
		payers := []address{}
		for i, m := range ms {
			if contains(pay[i+1], r) {
				payers = append(payers, m)
			}
		}
		payRound(cur, id, r, payers)
		settleRoundAt(cur, id, r, ms)
		for _, e := range exits {
			if e[1] == r {
				exitAs(cur, ms[e[0]-1], id)
			}
		}
	}
	finishAs(cur, ms[0], id)
	return id, ms
}

// memberNet is the member's net result in ugnot: pot received plus deposit
// returned, minus contributions paid and the deposit paid at join.
func memberNet(c *Circle, m *Member) int64 {
	net := m.Received - int64(m.PaidCount)*c.Contribution - c.Deposit
	if m.DepositReturned {
		net += c.Deposit
	}
	return net
}

// ---- happy path ----

func TestHappyPathFullCircle(cur realm, t *testing.T) {
	id, ms := newOpenCircle(cur, t)
	startCircle(cur, id, ms)
	c := mustCircle(id)

	// Round-by-round: everyone pays, then the round settles. The tranche
	// schedule is 20 at the payout round, 10 per following round, and the
	// remainder at the final round.
	expectedReceived := map[int][]int64{
		1: {20 * gnot, 0, 0, 0, 0},
		2: {30 * gnot, 20 * gnot, 0, 0, 0},
		3: {40 * gnot, 30 * gnot, 20 * gnot, 0, 0},
		4: {50 * gnot, 40 * gnot, 30 * gnot, 20 * gnot, 0},
		5: {50 * gnot, 50 * gnot, 50 * gnot, 50 * gnot, 50 * gnot},
	}
	for r := 1; r <= 5; r++ {
		payRound(cur, id, r, ms)
		settleRoundAt(cur, id, r, ms)
		for i, m := range ms {
			mm := findMember(c, m)
			uassert.Equal(t, expectedReceived[r][i], mm.Received)
		}
		uassert.Equal(t, r, c.SettledUpTo)
	}

	// Finish: deposits returned, everyone nets exactly zero, realm empty.
	finishAs(cur, ms[0], id)
	uassert.Equal(t, stateFinished, c.State)
	for _, m := range ms {
		mm := findMember(c, m)
		uassert.True(t, mm.DepositReturned)
		uassert.Equal(t, int64(0), memberNet(c, mm))
		uassert.Equal(t, 62*gnot, balanceOf(cur, m))
	}
	uassert.Equal(t, int64(0), realmBalance(cur))
}

// ---- fleeing is always unprofitable (spec table) ----

// TestFleeingUnprofitable runs every decision point of the spec's proof
// table: the payout-round-r recipient pays rounds 1..j and then stops.
// For j = 5 the member pays every round and then walks away from the
// deposit (Exit before Finish), which is the spec's last-row bound.
func TestFleeingUnprofitable(cur realm, t *testing.T) {
	cases := []struct {
		payoutRound int
		fleeAfter   int
		expectedNet int64
	}{
		{1, 1, -2 * gnot},
		{1, 2, -2 * gnot},
		{1, 3, -2 * gnot},
		{1, 4, -2 * gnot},
		{1, 5, -12 * gnot},
		{2, 2, -12 * gnot},
		{2, 3, -12 * gnot},
		{2, 4, -12 * gnot},
		{2, 5, -12 * gnot},
		{3, 3, -22 * gnot},
		{3, 4, -22 * gnot},
		{3, 5, -12 * gnot},
		{4, 4, -32 * gnot},
		{4, 5, -12 * gnot},
	}
	for _, tc := range cases {
		pay := map[int][]int{}
		exits := [][2]int{}
		for i := 1; i <= 5; i++ {
			if i == tc.payoutRound {
				pay[i] = roundsUpTo(tc.fleeAfter)
				if tc.fleeAfter == 5 {
					exits = append(exits, [2]int{tc.payoutRound, 5})
				}
			} else {
				pay[i] = allRounds()
			}
		}
		id, ms := runScenario(cur, t, pay, exits)
		c := mustCircle(id)
		fleer := findMember(c, ms[tc.payoutRound-1])
		uassert.Equal(t, tc.expectedNet, memberNet(c, fleer))
		uassert.True(t, memberNet(c, fleer) < 0)
		// The remaining members are never harmed: full pot, deposit back.
		for i, m := range ms {
			if i == tc.payoutRound-1 {
				continue
			}
			mm := findMember(c, m)
			uassert.Equal(t, 50*gnot, mm.Received)
			uassert.True(t, mm.DepositReturned)
			uassert.True(t, memberNet(c, mm) >= 0)
		}
	}
}

// ---- exit and replacement ----

func TestExitBeforePayoutShortensCircle(cur realm, t *testing.T) {
	// m5 exits after round 3, before its payout round. The circle shortens
	// to 4 rounds and the others are unharmed.
	pay := map[int][]int{}
	for i := 1; i <= 5; i++ {
		if i == 5 {
			pay[i] = roundsUpTo(3)
		} else {
			pay[i] = allRounds()
		}
	}
	id, ms := runScenario(cur, t, pay, [][2]int{{5, 3}})
	c := mustCircle(id)
	uassert.Equal(t, 4, FinalRound(id))
	m5 := findMember(c, ms[4])
	uassert.Equal(t, statusExited, m5.Status)
	uassert.Equal(t, int64(0), m5.Received)
	uassert.True(t, !m5.DepositReturned)
	uassert.Equal(t, -42*gnot, memberNet(c, m5))
	// The pot stays fixed at 50 (5 members x 10) while the shortened
	// circle only asks for 4 rounds of 10, so the four remaining members
	// each net +10 from m5's forfeited money, plus a 0.5 GNOT share of the
	// 2 GNOT surplus (2,000,000 ugnot / 4 = 500,000 exactly, no dust).
	for i := 0; i < 4; i++ {
		mm := findMember(c, ms[i])
		uassert.Equal(t, 50*gnot, mm.Received)
		uassert.True(t, mm.DepositReturned)
		uassert.Equal(t, 10*gnot, memberNet(c, mm))
		uassert.Equal(t, int64(62500000), balanceOf(cur, ms[i]))
	}
	uassert.Equal(t, int64(0), realmBalance(cur))
}

func TestReplacementWithCatchUp(cur realm, t *testing.T) {
	id, ms := newOpenCircle(cur, t)
	startCircle(cur, id, ms)
	c := mustCircle(id)

	// Rounds 1-2: everyone pays and settles.
	for r := 1; r <= 2; r++ {
		payRound(cur, id, r, ms)
		settleRoundAt(cur, id, r, ms)
	}
	// m5 exits during round 3, freeing slot 5.
	testing.SetHeight(testStartHeight + 2*testWindow)
	exitAs(cur, ms[4], id)
	uassert.Equal(t, 1, len(c.FreeSlots))
	uassert.Equal(t, 5, c.FreeSlots[0])

	// m6 joins as replacement during round 3: deposit 12 + catch-up 20
	// (rounds 1-2) = 32 GNOT.
	m6 := member6()
	joinAs(cur, m6, id, 32*gnot)
	m6m := findMember(c, m6)
	uassert.Equal(t, 5, m6m.PayoutRound)
	uassert.Equal(t, 2, m6m.PaidCount)

	// Rounds 3-5: the four originals plus m6 pay; m5 pays nothing.
	for r := 3; r <= 5; r++ {
		payers := []address{ms[0], ms[1], ms[2], ms[3], m6}
		payRound(cur, id, r, payers)
		settleRoundAt(cur, id, r, ms)
	}
	finishAs(cur, ms[0], id)
	uassert.Equal(t, 50*gnot, m6m.Received)
	uassert.True(t, m6m.DepositReturned)
	uassert.Equal(t, int64(0), memberNet(c, m6m))
	for i := 0; i < 4; i++ {
		mm := findMember(c, ms[i])
		uassert.Equal(t, 50*gnot, mm.Received)
		uassert.True(t, mm.DepositReturned)
	}
	// In: 60 deposits + 250 contributions + 32 replacement = 342.
	// Out: 250 pots + 60 deposits. Surplus 32 GNOT shared by 5 good
	// members: 32,000,000 ugnot / 5 = 6,400,000 each, no dust.
	// Each good member's balance is 50 pot + 12 deposit + 6.4 surplus.
	uassert.Equal(t, int64(0), realmBalance(cur))
	uassert.Equal(t, int64(68400000), balanceOf(cur, m6))
	for i := 0; i < 4; i++ {
		uassert.Equal(t, int64(68400000), balanceOf(cur, ms[i]))
	}
}

// ---- missed rounds, slot loss, expulsion ----

func TestMissedRoundLosesSlotThenExpulsion(cur realm, t *testing.T) {
	id, ms := newOpenCircle(cur, t)
	startCircle(cur, id, ms)
	c := mustCircle(id)

	// Round 1: everyone pays. m3 (payout round 3) receives nothing yet.
	payRound(cur, id, 1, ms)
	settleRoundAt(cur, id, 1, ms)

	// Round 2: everyone EXCEPT m3 pays. At settle, m3 misses once and
	// loses the payout slot (round 3 is freed for a replacement).
	others := []address{ms[0], ms[1], ms[3], ms[4]}
	payRound(cur, id, 2, others)
	settleRoundAt(cur, id, 2, ms)
	m3 := findMember(c, ms[2])
	uassert.Equal(t, 1, m3.Missed)
	uassert.Equal(t, 0, m3.PayoutRound)
	uassert.Equal(t, statusActive, m3.Status)
	uassert.Equal(t, 1, len(c.FreeSlots))
	uassert.Equal(t, 3, c.FreeSlots[0])

	// Round 3: m3 misses again and is expelled; the deposit is forfeited.
	payRound(cur, id, 3, others)
	settleRoundAt(cur, id, 3, ms)
	uassert.Equal(t, statusExpelled, m3.Status)
	uassert.Equal(t, 2, m3.Missed)
	uassert.True(t, !m3.DepositReturned)

	// Rounds 4-5: the remaining four finish the circle. The final round
	// stays 5 (m5 still holds slot 5); only m3's slot vanished, so no
	// pot is ever paid for round 3 and that money stays in the pool.
	payRound(cur, id, 4, others)
	settleRoundAt(cur, id, 4, ms)
	payRound(cur, id, 5, others)
	settleRoundAt(cur, id, 5, ms)
	finishAs(cur, ms[0], id)
	uassert.Equal(t, 5, FinalRound(id))
	for _, m := range others {
		mm := findMember(c, m)
		uassert.Equal(t, 50*gnot, mm.Received)
		uassert.True(t, mm.DepositReturned)
	}
	uassert.Equal(t, -22*gnot, memberNet(c, m3))
}

func TestSettleTooEarlyIsNoOp(cur realm, t *testing.T) {
	id, ms := newOpenCircle(cur, t)
	startCircle(cur, id, ms)
	c := mustCircle(id)
	// Still in round 1: nothing can settle yet.
	settleAs(cur, ms[0], id)
	uassert.Equal(t, 0, c.SettledUpTo)
}

// ---- guards ----

func TestGuards(cur realm, t *testing.T) {
	// A circle with only three members joined, so Join is still open.
	resetTestState()
	testing.SetHeight(testStartHeight)
	ms := members()
	id := createAs(cur, ms[0], testContribution, testDeposit, testWindow, 5)
	for i := 0; i < 3; i++ {
		joinAs(cur, ms[i], id, testDeposit)
	}

	// Join with the wrong deposit amount.
	uassert.AbortsWithMessage(t, cur, "wrong payment amount", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms[3]))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testDeposit-1}})
		Join(cross(cur), id)
	})

	// A code realm cannot join (only direct user calls are accepted).
	uassert.AbortsWithMessage(t, cur, "only direct user call accepted", func(cur realm) {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/boards"))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testDeposit}})
		Join(cross(cur), id)
	})

	// Start by a non-creator.
	uassert.AbortsWithMessage(t, cur, "only the creator can start the circle", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms[1]))
		testing.SetOriginSend(chain.Coins{})
		Start(cross(cur), id)
	})

	// Start before the circle is full.
	uassert.AbortsWithMessage(t, cur, "circle is not full yet", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms[0]))
		testing.SetOriginSend(chain.Coins{})
		Start(cross(cur), id)
	})

	// Full circle, then: double contribution in one round, wrong amount,
	// and finish before the circle is complete.
	id2, ms2 := newOpenCircle(cur, t)
	startCircle(cur, id2, ms2)
	payRound(cur, id2, 1, []address{ms2[0]})
	testing.SetHeight(testStartHeight)
	uassert.AbortsWithMessage(t, cur, "round already paid", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[0]))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testContribution}})
		Contribute(cross(cur), id2)
	})
	uassert.AbortsWithMessage(t, cur, "wrong payment amount", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[1]))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testContribution+1}})
		Contribute(cross(cur), id2)
	})
	uassert.AbortsWithMessage(t, cur, "circle is not complete yet", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[0]))
		testing.SetOriginSend(chain.Coins{})
		Finish(cross(cur), id2)
	})

	// CreateCircle validation.
	uassert.AbortsWithMessage(t, cur, "contribution must be positive", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[0]))
		testing.SetOriginSend(chain.Coins{})
		CreateCircle(cross(cur), 0, testDeposit, testWindow, 5)
	})
	uassert.AbortsWithMessage(t, cur, "window must be at least 1 block", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[0]))
		testing.SetOriginSend(chain.Coins{})
		CreateCircle(cross(cur), testContribution, testDeposit, 0, 5)
	})
	uassert.AbortsWithMessage(t, cur, "circle size must be between 2 and 10", func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(ms2[0]))
		testing.SetOriginSend(chain.Coins{})
		CreateCircle(cross(cur), testContribution, testDeposit, testWindow, 1)
	})
}

// ---- render ----

func TestRender(cur realm, t *testing.T) {
	id, ms := newOpenCircle(cur, t)
	s := Render("")
	uassert.True(t, len(s) > 0)
	uassert.True(t, containsStr(s, "Arisan"))
	detail := Render("1")
	uassert.True(t, containsStr(detail, "circle 1"))
	uassert.True(t, containsStr(detail, "open"))
	_ = id
	_ = ms
}

func containsStr(s, sub string) bool {
	if len(sub) == 0 {
		return true
	}
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
