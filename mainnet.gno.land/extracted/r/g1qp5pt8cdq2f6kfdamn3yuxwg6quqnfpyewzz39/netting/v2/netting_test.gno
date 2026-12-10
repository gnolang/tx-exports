package netting

import (
	"strconv"
	"strings"
	"testing"

	"chain"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/coinio"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	convenor1 = testutils.TestAddress("ntconvenor1")
	convenor2 = testutils.TestAddress("ntconvenor2")
	partyA    = testutils.TestAddress("ntpartya")
	partyB    = testutils.TestAddress("ntpartyb")
	partyC    = testutils.TestAddress("ntpartyc")
	mallory   = testutils.TestAddress("ntmallory")
)

// HARNESS NOTES, carried from the crowdfund, treasury_board, vesting and
// grants suites (measured there, relied on here):
//
//   - testing.SetRealm records the override per FRAME INDEX: stage the
//     caller INLINE in the test function's frame before a uassert call,
//     or inside a helper that stages and calls in one frame of its own.
//     Never inside a uassert closure — that staging does not take.
//
//   - testing.SkipHeights REPLACES the whole context (OriginCaller,
//     CurrentRealm, OriginSend included). Re-stage after every skip.
//
//   - Realm globals PERSIST across tests while banker state resets per
//     test. begin() disarms any leftover envelope and re-seeds the
//     realm's bank to its carried liabilities, so conservation is
//     asserted in DELTA form.
//
//   - A panic caught by uassert does NOT roll back realm globals here,
//     whereas on-chain the whole transaction reverts. Every abort
//     asserted below happens strictly BEFORE this realm writes state,
//     with two measured exceptions, each documented and REPAIRED inline
//     (TestCloseTimingIsTheDuebooksVerdict and
//     TestSumToZeroAssertionFiresWhenNetsAreCorrupted).
//
//   - The SEND envelope is process-global: a staged envelope must be
//     cleared (SetOriginSend(nil)) before the next non-payable call, or
//     rejectStraySend fires and the test asserts the harness leak, not
//     the guard.
//
//   - Chain height only ever increases across this file, so no test may
//     depend on an absolute height. Every timing assertion is relative
//     to a height captured in the same test.
func init() {
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/netting/v2")
}

type baseline struct {
	held    int64
	pending int64
	fees    int64
	liab    int64
}

func begin() baseline {
	testing.SetOriginSend(nil)
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return baseline{
		held:    Held(),
		pending: TotalPending(),
		fees:    FeesAccrued(),
		liab:    Liabilities(),
	}
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// --- staging helpers: each stages the caller and makes the call in one
// frame of its own, which is what SetRealm's per-frame record requires.

func openAs(cur realm, from address, label string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Open(cross(cur), label, "", MinDeclareBlocks)
}

func admitAs(cur realm, from address, id int64, who address) {
	testing.SetRealm(testing.NewUserRealm(from))
	Admit(cross(cur), id, who)
}

func declareAs(cur realm, from address, id int64, to address, amount int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Declare(cross(cur), id, to, amount)
}

func closeAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Close(cross(cur), id)
}

// settleAs stages a direct EOA call with -send and mirrors the envelope
// into the realm's bank, as the chain would.
func settleAs(cur realm, from address, id, amount int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginSend(ugnot(amount))
	testing.IssueCoins(Address(), ugnot(amount))
	Settle(cross(cur), id)
	testing.SetOriginSend(nil)
}

func cancelAs(cur realm, from address, id int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	Cancel(cross(cur), id)
}

func withdrawAs(cur realm, from address) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	return Withdraw(cross(cur))
}

func balanceOf(addr address) int64 {
	return coinio.HeldAt(addr, Denom)
}

// --- opening a set ---

func TestOpenBasics(cur realm, t *testing.T) {
	begin()
	before := NumSets()
	openBefore := OpenSets()

	testing.SetRealm(testing.NewUserRealm(convenor1))
	id := Open(cross(cur), "Q4 inter-company balances", "settled in GNOT", MinDeclareBlocks)
	uassert.Equal(t, before+1, id)
	uassert.Equal(t, before+1, NumSets())
	uassert.Equal(t, openBefore+1, OpenSets())
	uassert.Equal(t, int64(1), OpenOf(convenor1))

	conv, feeBps, createdAt, deadline, closeEnd, settleEnd, state,
		members, pairs, paidIn := SetInfo(id)
	uassert.Equal(t, convenor1, conv)
	uassert.Equal(t, SettleFeeBps, feeBps)
	uassert.Equal(t, createdAt+MinDeclareBlocks, deadline)
	uassert.Equal(t, deadline+CloseWindowBlocks, closeEnd)
	uassert.Equal(t, int64(0), settleEnd) // set only at Close
	uassert.Equal(t, stateOpen, state)
	uassert.Equal(t, 0, members)
	uassert.Equal(t, 0, pairs)
	uassert.Equal(t, int64(0), paidIn)
	uassert.Equal(t, stateOpen, Status(id))
	uassert.Equal(t, "Q4 inter-company balances", SetLabel(id))
	uassert.Equal(t, "settled in GNOT", SetMemo(id))

	// Net figures are frozen at Close and read zero until then; gross
	// figures are live from the first declaration.
	gc, ntc, gv, nv := Compression(id)
	uassert.Equal(t, int64(0), gc)
	uassert.Equal(t, int64(0), ntc)
	uassert.Equal(t, int64(0), gv)
	uassert.Equal(t, int64(0), nv)

	// The convenor is NOT automatically a member.
	uassert.False(t, IsMember(id, convenor1))
	uassert.Equal(t, 0, MemberCount(id))

	cancelAs(cur, convenor1, id)
	uassert.Equal(t, int64(0), OpenOf(convenor1))
	uassert.Equal(t, openBefore, OpenSets())
}

func TestOpenValidation(cur realm, t *testing.T) {
	begin()
	before := NumSets()

	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "label must not be empty", func() {
		Open(cross(cur), "", "", MinDeclareBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "label exceeds 100 bytes", func() {
		Open(cross(cur), strings.Repeat("x", MaxLabelLen+1), "", MinDeclareBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "memo exceeds 256 bytes", func() {
		Open(cross(cur), "t", strings.Repeat("x", MaxMemoLen+1), MinDeclareBlocks)
	})

	// The declaration-window bounds are the duebook's own validation,
	// not a check in this realm — asserted against the primitive's
	// error text, which is what proves the delegation.
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "duebook: delay outside [minDelay, maxDelay]", func() {
		Open(cross(cur), "t", "", MinDeclareBlocks-1)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "duebook: delay outside [minDelay, maxDelay]", func() {
		Open(cross(cur), "t", "", MaxDeclareBlocks+1)
	})

	// NO id was issued by any refused Open: nextID advances only after
	// the deferral exists, so a refusal leaves no gap in the id space.
	uassert.Equal(t, before, NumSets())
	uassert.Equal(t, int64(0), OpenOf(convenor1))

	// Exactly the bounds are accepted.
	testing.SetRealm(testing.NewUserRealm(convenor1))
	idMin := Open(cross(cur), "lower bound", "", MinDeclareBlocks)
	testing.SetRealm(testing.NewUserRealm(convenor1))
	idMax := Open(cross(cur), "upper bound", "", MaxDeclareBlocks)
	uassert.Equal(t, before+2, NumSets())
	cancelAs(cur, convenor1, idMin)
	cancelAs(cur, convenor1, idMax)
	uassert.Equal(t, int64(0), OpenOf(convenor1))
}

func TestOpenPerConvenorCap(cur realm, t *testing.T) {
	begin()
	uassert.Equal(t, int64(0), OpenOf(convenor2))
	ids := []int64{}
	for i := int64(0); i < MaxOpenPerConvenor; i++ {
		ids = append(ids, openAs(cur, convenor2, "cap filler"))
	}
	uassert.Equal(t, int64(MaxOpenPerConvenor), OpenOf(convenor2))

	testing.SetRealm(testing.NewUserRealm(convenor2))
	uassert.AbortsWithMessage(t, cur, "convenor already has 64 open sets", func() {
		Open(cross(cur), "one too many", "", MinDeclareBlocks)
	})

	// A terminal set releases its slot.
	cancelAs(cur, convenor2, ids[0])
	uassert.Equal(t, int64(MaxOpenPerConvenor-1), OpenOf(convenor2))
	idNew := openAs(cur, convenor2, "slot reopened")
	uassert.Equal(t, int64(MaxOpenPerConvenor), OpenOf(convenor2))

	// Drain so later tests start from a known count.
	for _, id := range append(ids[1:], idNew) {
		cancelAs(cur, convenor2, id)
	}
	uassert.Equal(t, int64(0), OpenOf(convenor2))
}

// --- admission ---

func TestAdmitGuards(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "admission guards")

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "convenor only", func() {
		Admit(cross(cur), id, mallory)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "member must be a valid address, written in lowercase", func() {
		Admit(cross(cur), id, address(""))
	})

	admitAs(cur, convenor1, id, partyA)
	uassert.True(t, IsMember(id, partyA))
	uassert.False(t, IsMember(id, partyB))
	uassert.Equal(t, 1, MemberCount(id))

	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "already a member", func() {
		Admit(cross(cur), id, partyA)
	})

	// Admission obligates nobody: a fresh member's every figure is zero.
	uassert.Equal(t, int64(0), NetOf(id, partyA))
	debit, credit, paid := PositionOf(id, partyA)
	uassert.Equal(t, int64(0), debit)
	uassert.Equal(t, int64(0), credit)
	uassert.Equal(t, int64(0), paid)
	out, in := GrossOf(id, partyA)
	uassert.Equal(t, int64(0), out)
	uassert.Equal(t, int64(0), in)

	cancelAs(cur, convenor1, id)

	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "set is not open", func() {
		Admit(cross(cur), id, partyB)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Admit(cross(cur), 999_999, partyB)
	})
}

func TestAdmitMemberCap(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "member cap")
	for i := 0; i < MaxMembers; i++ {
		admitAs(cur, convenor1, id, testutils.TestAddress("ntcap"+itoa(int64(i))))
	}
	uassert.Equal(t, MaxMembers, MemberCount(id))

	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "set already has 32 members", func() {
		Admit(cross(cur), id, mallory)
	})
	cancelAs(cur, convenor1, id)
}

// --- declaring ---

func TestDeclareGuards(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "declare guards")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)

	// Below the dust floor; exactly the floor is accepted (asserted
	// after the guards, so the accept is not confused with a reject).
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "declare at least 1000ugnot", func() {
		Declare(cross(cur), id, partyB, MinObligation-1)
	})
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "declare at least 1000ugnot", func() {
		Declare(cross(cur), id, partyB, 0)
	})
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "declare at least 1000ugnot", func() {
		Declare(cross(cur), id, partyB, -5_000)
	})

	// A member cannot owe itself.
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "cannot owe yourself", func() {
		Declare(cross(cur), id, partyA, MinObligation)
	})

	// Non-member caller, and non-member creditor. These are different
	// refusals and both are asserted, because conflating them would let
	// a stranger learn nothing and a member declare into the void.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "caller is not a member of this set", func() {
		Declare(cross(cur), id, partyB, MinObligation)
	})
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "creditor is not a member of this set", func() {
		Declare(cross(cur), id, mallory, MinObligation)
	})

	// Unknown set, and a set that is no longer open.
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Declare(cross(cur), 999_999, partyB, MinObligation)
	})

	// The floor itself is accepted, and nothing moved while declaring.
	before := Held()
	declareAs(cur, partyA, id, partyB, MinObligation)
	uassert.Equal(t, MinObligation, Obligation(id, partyA, partyB))
	uassert.Equal(t, before, Held())
	uassert.Equal(t, int64(0), TotalPending())

	cancelAs(cur, convenor1, id)
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "set is not open", func() {
		Declare(cross(cur), id, partyB, MinObligation)
	})
}

func TestDeclarationWindowClosesAtTheDeadline(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "window case")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)

	testing.SkipHeights(MinDeclareBlocks) // height == deadline exactly
	_, _, _, deadline, _, _, _, _, _, _ := SetInfo(id)
	uassert.Equal(t, deadline, Height())

	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "declaration window is closed", func() {
		Declare(cross(cur), id, partyB, MinObligation)
	})

	// Admission is still open after the deadline — it cannot create an
	// obligation, so there is nothing for it to distort.
	admitAs(cur, convenor1, id, partyC)
	uassert.True(t, IsMember(id, partyC))

	closeAs(cur, mallory, id)
	uassert.Equal(t, stateSettled, Status(id)) // empty graph nets to zero
}

func TestDeclareAccumulatesAndNetsBothDirections(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "directed graph")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)

	// Two declarations toward the same creditor accumulate into ONE pair
	// record and allocate no new storage.
	declareAs(cur, partyA, id, partyB, 30_000)
	declareAs(cur, partyA, id, partyB, 20_000)
	uassert.Equal(t, int64(50_000), Obligation(id, partyA, partyB))
	_, _, _, _, _, _, _, _, pairs, _ := SetInfo(id)
	uassert.Equal(t, 1, pairs)

	// The reverse edge is a DIFFERENT edge. Both may be non-zero at once;
	// netting them is Close's job, not storage's.
	declareAs(cur, partyB, id, partyA, 18_000)
	uassert.Equal(t, int64(18_000), Obligation(id, partyB, partyA))
	uassert.Equal(t, int64(50_000), Obligation(id, partyA, partyB))
	_, _, _, _, _, _, _, _, pairs, _ = SetInfo(id)
	uassert.Equal(t, 2, pairs)

	// Net positions are maintained incrementally and sum to zero at every
	// height, not merely at Close.
	uassert.Equal(t, int64(-32_000), NetOf(id, partyA))
	uassert.Equal(t, int64(32_000), NetOf(id, partyB))
	uassert.Equal(t, int64(0), netsSumToZero(mustGet(id)))

	// Gross flows are kept so a reader can see what netting removed.
	out, in := GrossOf(id, partyA)
	uassert.Equal(t, int64(50_000), out)
	uassert.Equal(t, int64(18_000), in)
	out, in = GrossOf(id, partyB)
	uassert.Equal(t, int64(18_000), out)
	uassert.Equal(t, int64(50_000), in)

	gc, ntc, gv, nv := Compression(id)
	uassert.Equal(t, int64(3), gc)      // three declarations
	uassert.Equal(t, int64(68_000), gv) // 30k + 20k + 18k
	uassert.Equal(t, int64(0), ntc)     // frozen at Close
	uassert.Equal(t, int64(0), nv)

	// A non-member reads zero on every member view, and IsMember is the
	// only way to tell that apart from a member whose net cancelled.
	uassert.Equal(t, int64(0), NetOf(id, mallory))
	uassert.Equal(t, int64(0), Obligation(id, mallory, partyA))
	d, c, p := PositionOf(id, mallory)
	uassert.Equal(t, int64(0), d)
	uassert.Equal(t, int64(0), c)
	uassert.Equal(t, int64(0), p)
	uassert.False(t, IsMember(id, mallory))

	cancelAs(cur, convenor1, id)
}

func TestDeclarePairCap(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "pair cap")

	// 17 members give 17*16 == 272 distinct ordered pairs, which is the
	// smallest membership that can exceed MaxPairs (256) — the bound is
	// derived here rather than assumed, so a change to MaxPairs or
	// MaxMembers makes this test fail loudly instead of silently
	// stopping short of the cap.
	const n = 17
	if n*(n-1) <= MaxPairs {
		t.Fatalf("precondition broken: %d members give only %d pairs, which cannot reach MaxPairs=%d",
			n, n*(n-1), MaxPairs)
	}
	who := []address{}
	for i := 0; i < n; i++ {
		a := testutils.TestAddress("ntpair" + itoa(int64(i)))
		who = append(who, a)
		admitAs(cur, convenor1, id, a)
	}

	declared := 0
	for i := 0; i < n && declared < MaxPairs; i++ {
		for j := 0; j < n && declared < MaxPairs; j++ {
			if i == j {
				continue
			}
			declareAs(cur, who[i], id, who[j], MinObligation)
			declared++
		}
	}
	_, _, _, _, _, _, _, _, pairs, _ := SetInfo(id)
	uassert.Equal(t, MaxPairs, pairs)

	// A NEW pair is refused at the cap...
	var fresh address
	for i := 0; i < n; i++ {
		for j := 0; j < n; j++ {
			if i != j && Obligation(id, who[i], who[j]) == 0 {
				fresh = who[i]
				testing.SetRealm(testing.NewUserRealm(who[i]))
				uassert.AbortsWithMessage(t, cur,
					"set already has 256 obligation pairs", func() {
						Declare(cross(cur), id, who[j], MinObligation)
					})
				i, j = n, n
			}
		}
	}
	uassert.NotEmpty(t, fresh.String(), "an unused pair must exist at the cap")

	// ...while an EXISTING pair still accumulates, because the cap bounds
	// storage rather than activity.
	declareAs(cur, who[0], id, who[1], MinObligation)
	uassert.Equal(t, 2*MinObligation, Obligation(id, who[0], who[1]))
	_, _, _, _, _, _, _, _, pairs, _ = SetInfo(id)
	uassert.Equal(t, MaxPairs, pairs)

	cancelAs(cur, convenor1, id)
}

// --- the headline case ---

// TestFullyCircularGraphClearsWithNoCoinsAtAll is the probe this product
// exists to produce: three parties in a ring, each owing the next the
// same amount, clear 300000ugnot of declared obligations with ZERO
// transfers and without this realm ever holding a single coin.
//
// It is also the live-verification probe: the four Compression numbers
// and a settled state over a never-funded realm are specific to this
// source and cannot be produced by any other package in the portfolio.
func TestFullyCircularGraphClearsWithNoCoinsAtAll(cur realm, t *testing.T) {
	b := begin()
	ringA := testutils.TestAddress("ntringa")
	ringB := testutils.TestAddress("ntringb")
	ringC := testutils.TestAddress("ntringc")
	lsets, lgross, lnet, lin, lcred, lref, lwd := Lifetime()

	id := openAs(cur, convenor1, "three-way ring")
	admitAs(cur, convenor1, id, ringA)
	admitAs(cur, convenor1, id, ringB)
	admitAs(cur, convenor1, id, ringC)
	declareAs(cur, ringA, id, ringB, 100_000)
	declareAs(cur, ringB, id, ringC, 100_000)
	declareAs(cur, ringC, id, ringA, 100_000)

	// The ring cancels edge by edge, so every net is already zero while
	// the set is open — netting is not deferred to Close.
	uassert.Equal(t, int64(0), NetOf(id, ringA))
	uassert.Equal(t, int64(0), NetOf(id, ringB))
	uassert.Equal(t, int64(0), NetOf(id, ringC))
	uassert.Equal(t, int64(0), netsSumToZero(mustGet(id)))

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id) // ANYONE may close: the outcome is determined

	uassert.Equal(t, stateSettled, Status(id))
	gc, ntc, gv, nv := Compression(id)
	uassert.Equal(t, int64(3), gc)  // three gross obligations
	uassert.Equal(t, int64(0), ntc) // ZERO net transfers
	uassert.Equal(t, int64(300_000), gv)
	uassert.Equal(t, int64(0), nv) // nothing to move

	// No pay-in window was ever opened.
	_, _, _, _, _, settleEnd, _, _, _, paidIn := SetInfo(id)
	uassert.Equal(t, int64(0), settleEnd)
	uassert.Equal(t, int64(0), paidIn)

	// Not one coin entered the realm, no fee was charged, and no member
	// has anything to withdraw. This is the whole claim.
	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, b.fees, FeesAccrued())
	uassert.Equal(t, b.liab, Liabilities())
	uassert.Equal(t, int64(0), BalanceOf(ringA))
	uassert.Equal(t, int64(0), BalanceOf(ringB))
	uassert.Equal(t, int64(0), BalanceOf(ringC))

	// Every member is frozen at zero on both settlement axes.
	for _, m := range []address{ringA, ringB, ringC} {
		d, c, p := PositionOf(id, m)
		uassert.Equal(t, int64(0), d)
		uassert.Equal(t, int64(0), c)
		uassert.Equal(t, int64(0), p)
	}

	// The lifetime counters record the compression: gross value rose by
	// the full declared amount, net value by nothing.
	nsets, ngross, nnet, nin, ncred, nref, nwd := Lifetime()
	uassert.Equal(t, lsets+1, nsets)
	uassert.Equal(t, lgross+300_000, ngross)
	uassert.Equal(t, lnet, nnet)
	uassert.Equal(t, lin, nin)
	uassert.Equal(t, lcred, ncred)
	uassert.Equal(t, lref, nref)
	uassert.Equal(t, lwd, nwd)

	// The render page states it in words, from the same frozen numbers.
	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page,
		"**Fully netted: 300000 ugnot of obligations cleared with no transfer at all.**"),
		"the fully-netted callout must quote the extinguished gross value")

	// A fully netted set holds no coins, so it is prunable immediately.
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Prune(cross(cur), id)
	})
}

// --- partial netting, with coins ---

func TestPartialNettingSettlesAndCreditsNetOfFee(cur realm, t *testing.T) {
	b := begin()
	payA := testutils.TestAddress("ntpaya")
	payB := testutils.TestAddress("ntpayb")
	lsets, lgross, lnet, lin, lcred, _, _ := Lifetime()

	id := openAs(cur, convenor1, "asymmetric pair")
	admitAs(cur, convenor1, id, payA)
	admitAs(cur, convenor1, id, payB)
	declareAs(cur, payA, id, payB, 100_000)
	declareAs(cur, payB, id, payA, 40_000)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)

	uassert.Equal(t, stateSettling, Status(id))
	gc, ntc, gv, nv := Compression(id)
	uassert.Equal(t, int64(2), gc)
	uassert.Equal(t, int64(2), ntc)      // one payer, one payee
	uassert.Equal(t, int64(140_000), gv) // gross declared
	uassert.Equal(t, int64(60_000), nv)  // net moved

	debit, credit, paid := PositionOf(id, payA)
	uassert.Equal(t, int64(60_000), debit)
	uassert.Equal(t, int64(0), credit)
	uassert.Equal(t, int64(0), paid)
	debit, credit, paid = PositionOf(id, payB)
	uassert.Equal(t, int64(0), debit)
	uassert.Equal(t, int64(60_000), credit)
	uassert.Equal(t, int64(0), paid)

	// The settlement window opened at Close.
	_, _, _, _, _, settleEnd, _, _, _, _ := SetInfo(id)
	uassert.Equal(t, Height()+SettleWindowBlocks, settleEnd)

	// Exactly the frozen debit, once.
	settleAs(cur, payA, id, 60_000)
	uassert.Equal(t, stateSettled, Status(id))
	_, _, paid = PositionOf(id, payA)
	uassert.Equal(t, int64(60_000), paid)

	// 1% of 60000 == 600, floor-rounded in the creditor's favor.
	uassert.Equal(t, int64(59_400), BalanceOf(payB))
	uassert.Equal(t, int64(0), BalanceOf(payA))
	uassert.Equal(t, b.fees+600, FeesAccrued())

	// Conservation, in delta form: the pay-in left P (the set settled in
	// the same transaction) and landed in L as credit plus fee.
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, b.held+60_000, Held())
	uassert.Equal(t, b.liab+60_000, Liabilities())
	uassert.Equal(t, Held()-Liabilities(), Surplus())

	nsets, ngross, nnet, nin, ncred, _, _ := Lifetime()
	uassert.Equal(t, lsets+1, nsets)
	uassert.Equal(t, lgross+140_000, ngross)
	uassert.Equal(t, lnet+60_000, nnet)
	uassert.Equal(t, lin+60_000, nin)
	uassert.Equal(t, lcred+59_400, ncred)

	// The creditor pulls; the realm never pushes.
	beforeWallet := balanceOf(payB)
	got := withdrawAs(cur, payB)
	uassert.Equal(t, int64(59_400), got)
	uassert.Equal(t, beforeWallet+59_400, balanceOf(payB))
	uassert.Equal(t, int64(0), BalanceOf(payB))
	uassert.Equal(t, b.held+600, Held()) // only the fee pot remains

	testing.SetRealm(testing.NewUserRealm(payB))
	uassert.AbortsWithMessage(t, cur, "no credit to withdraw", func() {
		Withdraw(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no credit to withdraw", func() {
		Withdraw(cross(cur))
	})

	// Drain the fee pot so the next test's baseline is readable.
	testing.SetRealm(testing.NewUserRealm(mallory))
	fees := WithdrawFees(cross(cur))
	uassert.Equal(t, b.fees+600, fees)
}

func TestSettleGuards(cur realm, t *testing.T) {
	begin()
	gA := testutils.TestAddress("ntsetga")
	gB := testutils.TestAddress("ntsetgb")

	id := openAs(cur, convenor1, "settle guards")
	admitAs(cur, convenor1, id, gA)
	admitAs(cur, convenor1, id, gB)
	declareAs(cur, gA, id, gB, 50_000)

	// Not settling yet.
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(ugnot(50_000))
	uassert.AbortsWithMessage(t, cur, "set is not settling", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	uassert.Equal(t, stateSettling, Status(id))

	// A realm-routed payment is refused by coinio's receipt shape, not by
	// anything this file could forget to write.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/attacker"))
	testing.SetOriginSend(ugnot(50_000))
	uassert.AbortsWithMessage(t, cur,
		"coinio: payment must be a direct EOA call with -send (realms and maketx-run are rejected)",
		func() { Settle(cross(cur), id) })
	testing.SetOriginSend(nil)

	// Wrong denomination, and no envelope at all.
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foocoin", 50_000)))
	uassert.AbortsWithMessage(t, cur, "coinio: send exactly one coin type: ugnot", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(gA))
	uassert.AbortsWithMessage(t, cur, "coinio: send exactly one coin type: ugnot", func() {
		Settle(cross(cur), id)
	})

	// Unknown set, with a valid envelope — so the refusal is the set
	// lookup and not the payment shape.
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(ugnot(50_000))
	testing.IssueCoins(Address(), ugnot(50_000))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Settle(cross(cur), 999_999)
	})
	testing.SetOriginSend(nil)

	// A non-member, and a member who is a net CREDITOR rather than a
	// debtor: two different refusals.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(50_000))
	testing.IssueCoins(Address(), ugnot(50_000))
	uassert.AbortsWithMessage(t, cur, "caller is not a member of this set", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(gB))
	testing.SetOriginSend(ugnot(50_000))
	testing.IssueCoins(Address(), ugnot(50_000))
	uassert.AbortsWithMessage(t, cur, "caller is not a net debtor", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	// Instalments are refused, over and under, and the message names the
	// exact figure owed.
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(ugnot(49_999))
	testing.IssueCoins(Address(), ugnot(49_999))
	uassert.AbortsWithMessage(t, cur, "send exactly 50000ugnot", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(ugnot(50_001))
	testing.IssueCoins(Address(), ugnot(50_001))
	uassert.AbortsWithMessage(t, cur, "send exactly 50000ugnot", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	// The exact figure settles the set, and a second payment is refused.
	settleAs(cur, gA, id, 50_000)
	uassert.Equal(t, stateSettled, Status(id))
	testing.SetRealm(testing.NewUserRealm(gA))
	testing.SetOriginSend(ugnot(50_000))
	testing.IssueCoins(Address(), ugnot(50_000))
	uassert.AbortsWithMessage(t, cur, "set is not settling", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	withdrawAs(cur, gB)
	testing.SetRealm(testing.NewUserRealm(mallory))
	WithdrawFees(cross(cur))
}

// TestSettleRefusesASecondPaymentFromTheSameDebtor covers the `m.paid`
// guard, which is NOT the same thing as the second-payment refusal at the
// end of TestSettleGuards.
//
// That one has a single debtor, so its first payment completes the set in
// the same transaction and the set is no longer [settling]. The next
// attempt is therefore refused by the STATE check two guards earlier, and
// `m.paid` is never reached: deleting it leaves that suite entirely green.
// Measured, not reasoned — the sabotage harness reported it UNCAUGHT.
//
// Reaching the guard needs a set with TWO net debtors, so that the first
// payment leaves the set short and still settling. Then the same debtor
// pays its exact frozen debit a second time, and only `m.paid` can refuse
// it.
//
// The retry stages an envelope WITHOUT mirroring it into the realm's bank,
// deliberately and unlike the success path: a cross-boundary panic aborts
// the whole transaction including the chain-level -send, so the coins are
// never delivered. Mirroring them here would leave this realm holding
// money the chain never handed it. coinio.Receive is a read of the
// envelope and asserts nothing about the realm's balance, so the guard is
// still reached.
func TestSettleRefusesASecondPaymentFromTheSameDebtor(cur realm, t *testing.T) {
	b := begin()
	dA := testutils.TestAddress("ntdblpaya")
	dB := testutils.TestAddress("ntdblpayb")
	dC := testutils.TestAddress("ntdblpayc")

	id := openAs(cur, convenor1, "two debtors, one creditor")
	admitAs(cur, convenor1, id, dA)
	admitAs(cur, convenor1, id, dB)
	admitAs(cur, convenor1, id, dC)
	declareAs(cur, dA, id, dC, 30_000)
	declareAs(cur, dB, id, dC, 20_000)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	uassert.Equal(t, stateSettling, Status(id))

	settleAs(cur, dA, id, 30_000)
	// Short, so the set is still open to payment: that is the precondition
	// the single-debtor case cannot establish, and it is asserted rather
	// than assumed.
	uassert.Equal(t, stateSettling, Status(id))
	_, _, paid := PositionOf(id, dA)
	uassert.Equal(t, int64(30_000), paid)

	testing.SetRealm(testing.NewUserRealm(dA))
	testing.SetOriginSend(ugnot(30_000))
	uassert.AbortsWithMessage(t, cur, "caller has already settled", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	// Nothing moved: the pay-in tally, the realm-wide pending total and
	// the payer's own record are all exactly where the first payment left
	// them. Without this the guard could abort after a double-credit.
	_, _, paid = PositionOf(id, dA)
	uassert.Equal(t, int64(30_000), paid)
	uassert.Equal(t, b.pending+30_000, TotalPending())
	uassert.Equal(t, int64(0), BalanceOf(dC))

	// The OTHER debtor is unaffected and still completes the set.
	settleAs(cur, dB, id, 20_000)
	uassert.Equal(t, stateSettled, Status(id))
	uassert.Equal(t, b.pending, TotalPending())

	withdrawAs(cur, dC)
	testing.SetRealm(testing.NewUserRealm(mallory))
	WithdrawFees(cross(cur))
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

func TestSettlementWindowCloses(cur realm, t *testing.T) {
	begin()
	wA := testutils.TestAddress("ntwina")
	wB := testutils.TestAddress("ntwinb")

	id := openAs(cur, convenor1, "settle window")
	admitAs(cur, convenor1, id, wA)
	admitAs(cur, convenor1, id, wB)
	declareAs(cur, wA, id, wB, 70_000)
	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)

	testing.SkipHeights(SettleWindowBlocks) // height == settleEnd exactly
	_, _, _, _, _, settleEnd, _, _, _, _ := SetInfo(id)
	uassert.Equal(t, settleEnd, Height())

	testing.SetRealm(testing.NewUserRealm(wA))
	testing.SetOriginSend(ugnot(70_000))
	testing.IssueCoins(Address(), ugnot(70_000))
	uassert.AbortsWithMessage(t, cur, "settlement window is closed", func() {
		Settle(cross(cur), id)
	})
	testing.SetOriginSend(nil)

	// Nobody paid, so Abandon refunds nothing and strands nothing.
	testing.SetRealm(testing.NewUserRealm(mallory))
	Abandon(cross(cur), id)
	uassert.Equal(t, stateAbandoned, Status(id))
	uassert.Equal(t, int64(0), BalanceOf(wA))
	uassert.Equal(t, int64(0), BalanceOf(wB))
}

// --- abandonment ---

func TestAbandonRefundsEveryPayerFeeFree(cur realm, t *testing.T) {
	b := begin()
	abA := testutils.TestAddress("ntabana")
	abB := testutils.TestAddress("ntabanb")
	abC := testutils.TestAddress("ntabanc")
	_, _, _, _, _, lref, _ := Lifetime()

	// Two net debtors and one net creditor: abA owes 30k, abB owes 20k,
	// abC is owed 50k.
	id := openAs(cur, convenor1, "one debtor defaults")
	admitAs(cur, convenor1, id, abA)
	admitAs(cur, convenor1, id, abB)
	admitAs(cur, convenor1, id, abC)
	declareAs(cur, abA, id, abC, 30_000)
	declareAs(cur, abB, id, abC, 20_000)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	uassert.Equal(t, stateSettling, Status(id))
	_, _, _, nv := Compression(id)
	uassert.Equal(t, int64(50_000), nv)

	// One debtor pays; the other never does.
	settleAs(cur, abA, id, 30_000)
	uassert.Equal(t, stateSettling, Status(id))
	uassert.Equal(t, b.pending+30_000, TotalPending())
	uassert.Equal(t, int64(0), BalanceOf(abC)) // creditor credited ONLY in full

	// Liabilities() counts the pay-ins TOO, and this is the only moment in
	// the file where that half is visible: a pay-in in flight is owed to
	// somebody — the creditor if the set completes, the payer if it does
	// not — while no ledger credit exists for it yet. Once the refund
	// lands below, the same 30000 appears in the ledger and the assertion
	// at the end of this test passes whether or not totalPending is
	// counted. So this line, not that one, is what makes dropping the
	// pay-in term fail; the sabotage harness reported the omission
	// UNCAUGHT until it was added. The term is load-bearing beyond the
	// accessor: begin() re-seeds this realm's bank from Liabilities(), and
	// Surplus() is Held() minus it, so an understatement is what
	// SweepSurplus would be allowed to take.
	uassert.Equal(t, b.liab+30_000, Liabilities())
	uassert.Equal(t, int64(0), Surplus())

	// Abandon is refused while the window is still open.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "settlement window is still open", func() {
		Abandon(cross(cur), id)
	})

	testing.SkipHeights(SettleWindowBlocks)
	feesBefore := FeesAccrued()
	testing.SetRealm(testing.NewUserRealm(mallory))
	Abandon(cross(cur), id)

	uassert.Equal(t, stateAbandoned, Status(id))
	// Exactly what was paid, back, with NO fee taken.
	uassert.Equal(t, int64(30_000), BalanceOf(abA))
	uassert.Equal(t, feesBefore, FeesAccrued())
	// The creditor receives nothing: that is the all-or-nothing guarantee
	// working, not failing — it was never credited, so there is no
	// clawback and no creditor was paid from another debtor's money.
	uassert.Equal(t, int64(0), BalanceOf(abC))
	uassert.Equal(t, int64(0), BalanceOf(abB))
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, b.liab+30_000, Liabilities())

	_, _, _, _, _, nref, _ := Lifetime()
	uassert.Equal(t, lref+30_000, nref)

	// Refused twice, and refused for a set that never settled.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is not settling", func() {
		Abandon(cross(cur), id)
	})

	// Prune is refused while the record still carries coins, and the
	// abandoned record carries none once refunds are credited.
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)

	got := withdrawAs(cur, abA)
	uassert.Equal(t, int64(30_000), got)
	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, b.liab, Liabilities())
}

// TestAbandonRefusesAFullyFundedSet reaches the guard that the public API
// cannot: Settle completes a set in the same transaction that makes
// paidIn equal netValue, so a fully-funded [settling] set never exists on
// chain. The guard is kept so a future change which defers completion
// fails CLOSED, and this test is the only thing that can prove it fires.
//
// The set is therefore built by hand, in-package, and removed again. Its
// paidIn is deliberately NOT mirrored into totalPending: the guard aborts
// before any mutation, so the realm's own accounting never sees it.
func TestAbandonRefusesAFullyFundedSet(cur realm, t *testing.T) {
	b := begin()
	synthID := nextID + 10_000
	s := &set{
		id:        synthID,
		convenor:  convenor1,
		label:     "synthetic fully-funded",
		feeBps:    SettleFeeBps,
		createdAt: Height(),
		deadline:  Height(),
		closeEnd:  Height(),
		settleEnd: Height(), // window already over
		state:     stateSettling,
		members:   avl.NewTree(),
		pairs:     avl.NewTree(),
		netValue:  50_000,
		paidIn:    50_000,
	}
	sets.Set(padID(synthID), s)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is fully funded", func() {
		Abandon(cross(cur), synthID)
	})

	// Nothing was touched, and the fixture is removed so no later test
	// or render sees it.
	uassert.Equal(t, stateSettling, s.state)
	uassert.Equal(t, int64(50_000), s.paidIn)
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, b.liab, Liabilities())
	sets.Remove(padID(synthID))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Abandon(cross(cur), synthID)
	})
}

// TestAbandonConservationAssertionFiresWhenAPayerRecordIsCorrupted covers
// the refunds-equal-held assertion, which the public API cannot reach:
// Settle writes `amount` into both m.paid and s.paidIn in one transaction
// and m.paid is written at most once, so the sum of payer records equals
// the set's pay-in by construction, and completeSet and Abandon are the
// only things that zero it. The guard is the same class as the
// sum-to-zero pass in Close — it exists because a violation would mean
// this realm is about to refund money it does not hold, or keep money it
// does — and like that one, only a corrupted fixture can prove it fires.
//
// MEASURED HARNESS EXCEPTION, and this is the THIRD in this file and the
// most invasive: unlike Close's sum-to-zero pass, which runs before any
// position is frozen, this assertion is the LAST statement of Abandon's
// refund loop. By the time it fires the set has been zeroed and marked
// abandoned, totalPending has been debited, and the ledger has already
// been credited. On chain the transaction reverts and none of that is
// observable; here the globals survive the caught panic. So the drift is
// asserted line by line below rather than repaired — every consequence is
// named, including the 7 ugnot the corruption orphans, and the test drains
// the realm back to its baseline before it returns.
func TestAbandonConservationAssertionFiresWhenAPayerRecordIsCorrupted(cur realm, t *testing.T) {
	b := begin()
	cpA := testutils.TestAddress("ntconsva")
	cpB := testutils.TestAddress("ntconsvb")
	cpC := testutils.TestAddress("ntconsvc")

	id := openAs(cur, convenor1, "corrupted payer record")
	admitAs(cur, convenor1, id, cpA)
	admitAs(cur, convenor1, id, cpB)
	admitAs(cur, convenor1, id, cpC)
	declareAs(cur, cpA, id, cpC, 30_000)
	declareAs(cur, cpB, id, cpC, 20_000)

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	settleAs(cur, cpA, id, 30_000)

	// Precondition, asserted: the payer records and the set's pay-in agree.
	s := mustGet(id)
	uassert.Equal(t, int64(30_000), s.paidIn)
	uassert.Equal(t, int64(30_000), memberOf(s, cpA.String()).paid)

	// Corrupt the payer's record by a known amount, so the refund loop
	// computes 29993 against the 30000 the set actually holds.
	memberOf(s, cpA.String()).paid -= 7

	testing.SkipHeights(SettleWindowBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur,
		"netting: abandon refunds disagree with coins held", func() {
			Abandon(cross(cur), id)
		})

	// Everything the abort left behind, named rather than tidied away.
	uassert.Equal(t, stateAbandoned, Status(id))
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, int64(29_993), BalanceOf(cpA))
	uassert.Equal(t, int64(0), BalanceOf(cpC))
	uassert.Equal(t, b.liab+29_993, Liabilities())
	// The 7 ugnot the corruption orphaned: the realm still HOLDS the full
	// 30000 the payer sent, but only 29993 of it is now owed to anybody.
	// That is a surplus, not a broken invariant, and it is the exact
	// quantity the assertion exists to stop a real defect from creating.
	uassert.Equal(t, int64(7), Surplus())

	// Drain back to baseline: the credit out, then the orphaned surplus.
	got := withdrawAs(cur, cpA)
	uassert.Equal(t, int64(29_993), got)
	testing.SetRealm(testing.NewUserRealm(mallory))
	swept := SweepSurplus(cross(cur), Denom)
	uassert.Equal(t, int64(7), swept)
	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, b.liab, Liabilities())

	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

// --- cancel, lapse, close timing ---

func TestCancelIsConvenorOnlyAndStrandsNothing(cur realm, t *testing.T) {
	b := begin()
	id := openAs(cur, convenor1, "cancel case")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)
	declareAs(cur, partyA, id, partyB, 80_000)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "convenor only", func() {
		Cancel(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(partyA))
	uassert.AbortsWithMessage(t, cur, "convenor only", func() {
		Cancel(cross(cur), id)
	})

	cancelAs(cur, convenor1, id)
	uassert.Equal(t, stateCancelled, Status(id))
	uassert.Equal(t, int64(0), OpenOf(convenor1))

	// An open set holds no coins, so there is no refund path and none is
	// needed: cancelling cannot touch a member's money.
	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, b.liab, Liabilities())
	uassert.Equal(t, int64(0), BalanceOf(partyA))
	uassert.Equal(t, int64(0), BalanceOf(partyB))

	// The gross figures survive the cancellation; the net figures were
	// never frozen.
	gc, ntc, gv, nv := Compression(id)
	uassert.Equal(t, int64(1), gc)
	uassert.Equal(t, int64(80_000), gv)
	uassert.Equal(t, int64(0), ntc)
	uassert.Equal(t, int64(0), nv)

	testing.SetRealm(testing.NewUserRealm(convenor1))
	uassert.AbortsWithMessage(t, cur, "set is not open", func() {
		Cancel(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

func TestLapseIsThePermissionlessValve(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "lapse case")
	admitAs(cur, convenor1, id, partyA)

	// Before the closing window ends, Lapse is the duebook's refusal.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "duebook: deferral has not expired", func() {
		Lapse(cross(cur), id)
	})
	testing.SkipHeights(MinDeclareBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "duebook: deferral has not expired", func() {
		Lapse(cross(cur), id)
	})

	testing.SkipHeights(CloseWindowBlocks)
	_, _, _, _, closeEnd, _, _, _, _, _ := SetInfo(id)
	uassert.Equal(t, closeEnd, Height())

	// ANYONE may lapse it, and the convenor's slot is freed.
	testing.SetRealm(testing.NewUserRealm(mallory))
	Lapse(cross(cur), id)
	uassert.Equal(t, stateLapsed, Status(id))
	uassert.Equal(t, int64(0), OpenOf(convenor1))

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is not open", func() {
		Lapse(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

// TestCloseTimingIsTheDuebooksVerdict proves the two height checks live
// in the primitive rather than in this realm, by asserting the
// primitive's own error text.
//
// NEITHER REFUSED Close LEAVES ANY DRIFT, and that is asserted rather
// than assumed. This test was first written the other way — with a
// documented "harness exception" repairing a consumed deferral by hand —
// on the plausible reading that Close calls book.MustClaim FIRST, so a
// refusal must already have consumed the authorization. The reading is
// wrong, and reading Claim is what showed it: it checks IsDue and
// IsExpired BEFORE b.open.Remove, and duebook's own contract says "on
// error nothing is modified". So a refused Close is total, the set is
// still [open] with its deferral intact, and Lapse remains the ordinary
// exit. That is asserted below, in the form the hand-repair would have
// hidden.
func TestCloseTimingIsTheDuebooksVerdict(cur realm, t *testing.T) {
	begin()

	// Too early: due-ness is the duebook's check.
	early := openAs(cur, convenor1, "too early")
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "duebook: not due yet", func() {
		Close(cross(cur), early)
	})
	uassert.Equal(t, stateOpen, Status(early))
	uassert.Equal(t, int64(1), OpenOf(convenor1))
	cancelAs(cur, convenor1, early)

	// Too late: the deferral has expired and Lapse is the only way out.
	late := openAs(cur, convenor1, "too late")
	openBefore := OpenSets()
	testing.SkipHeights(MinDeclareBlocks + CloseWindowBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "duebook: deferral has expired", func() {
		Close(cross(cur), late)
	})

	// The refusal was total: state, the open-deferral count and the
	// convenor's slot are all exactly where they were. OpenSets() reads
	// the duebook's own open count, so it is the direct witness that the
	// deferral survived the refused Claim.
	uassert.Equal(t, stateOpen, Status(late))
	uassert.Equal(t, openBefore, OpenSets())
	uassert.Equal(t, int64(1), OpenOf(convenor1))

	// And because nothing was consumed, the ordinary permissionless exit
	// still works — no hand-repair, and no state this test has to undo.
	testing.SetRealm(testing.NewUserRealm(mallory))
	Lapse(cross(cur), late)
	uassert.Equal(t, stateLapsed, Status(late))
	uassert.Equal(t, openBefore-1, OpenSets())
	uassert.Equal(t, int64(0), OpenOf(convenor1))
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), late)

	// A set leaves [open] at most once, structurally: the second Close
	// never reaches the duebook.
	twice := openAs(cur, convenor1, "closed once")
	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, twice)
	uassert.Equal(t, stateSettled, Status(twice))
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is not open", func() {
		Close(cross(cur), twice)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), twice)
	uassert.Equal(t, int64(0), OpenOf(convenor1))
}

// --- the conservation assertion ---

// TestSumToZeroAssertionFiresWhenNetsAreCorrupted makes Close's
// sum-to-zero assertion REACHABLE, which the public API cannot: Declare
// applies -a and +a in one transaction, so the vector sums to zero at
// every height. The assertion exists because a violation would mean the
// realm is about to mint or destroy value, and an assertion that has
// never been observed to fire is indistinguishable from one that cannot.
//
// MEASURED HARNESS EXCEPTION, and unlike the expired-Close case this one
// is real: the sum-to-zero panic is raised by THIS realm, after
// book.MustClaim has already returned and consumed the deferral. The
// refused-Close cases abort inside Claim, which modifies nothing; this
// one aborts after it, so the deferral is genuinely gone. On chain the
// transaction reverts and the distinction is invisible. Here the globals
// survive the caught panic, so the drift is repaired explicitly below
// rather than left for the next test to inherit.
func TestSumToZeroAssertionFiresWhenNetsAreCorrupted(cur realm, t *testing.T) {
	begin()
	cA := testutils.TestAddress("ntcorrupta")
	cB := testutils.TestAddress("ntcorruptb")

	id := openAs(cur, convenor1, "corrupted nets")
	admitAs(cur, convenor1, id, cA)
	admitAs(cur, convenor1, id, cB)
	declareAs(cur, cA, id, cB, 90_000)

	s := mustGet(id)
	uassert.Equal(t, int64(0), netsSumToZero(s)) // precondition: sound

	// Corrupt ONE member's net by a known amount. 90000 - 7 == 89993 is
	// what the creditor is left holding, so the sum is -7 and the
	// message must name it.
	memberOf(s, cB.String()).net -= 7
	uassert.Equal(t, int64(-7), netsSumToZero(s))

	testing.SkipHeights(MinDeclareBlocks)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur,
		"netting: net positions do not sum to zero (-7)", func() {
			Close(cross(cur), id)
		})

	// It aborted BEFORE freezing a single position, which is the whole
	// reason netsSumToZero is a separate O(M) pass.
	for _, m := range []address{cA, cB} {
		d, c, p := PositionOf(id, m)
		uassert.Equal(t, int64(0), d)
		uassert.Equal(t, int64(0), c)
		uassert.Equal(t, int64(0), p)
	}
	uassert.Equal(t, int64(0), TotalPending())
	_, ntc, _, nv := Compression(id)
	uassert.Equal(t, int64(0), ntc)
	uassert.Equal(t, int64(0), nv)

	// Repair the fixture: restore the net, then release the consumed
	// deferral's bookkeeping by hand.
	memberOf(s, cB.String()).net += 7
	uassert.Equal(t, int64(0), netsSumToZero(s))
	s.state = stateLapsed
	bumpConvenor(s.convenor.String(), -1)
	uassert.Equal(t, int64(0), OpenOf(convenor1))
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

// --- pruning ---

func TestPruneGuards(cur realm, t *testing.T) {
	begin()
	pA := testutils.TestAddress("ntprunea")
	pB := testutils.TestAddress("ntpruneb")

	id := openAs(cur, convenor1, "prune guards")
	admitAs(cur, convenor1, id, pA)
	admitAs(cur, convenor1, id, pB)
	declareAs(cur, pA, id, pB, 40_000)

	// An open set is not terminal.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is not terminal", func() {
		Prune(cross(cur), id)
	})

	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	// A settling set is not terminal either.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set is not terminal", func() {
		Prune(cross(cur), id)
	})

	settleAs(cur, pA, id, 40_000)
	uassert.Equal(t, stateSettled, Status(id))

	// Credits already in the ledger are a per-address balance, not part
	// of the set record, so pruning does not touch them.
	credit := BalanceOf(pB)
	uassert.True(t, credit > 0, "the creditor must hold a credit before pruning")
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
	uassert.Equal(t, credit, BalanceOf(pB))

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Prune(cross(cur), id)
	})
	// NumSets is the id high-water mark and does NOT decrease on prune.
	uassert.True(t, NumSets() >= id, "NumSets must not decrease when a set is pruned")

	withdrawAs(cur, pB)
	testing.SetRealm(testing.NewUserRealm(mallory))
	WithdrawFees(cross(cur))
}

// TestPruneRefusesATerminalSetHoldingCoins reaches the pay-in guard that
// the public API cannot, by the same technique and for the same reason as
// TestAbandonRefusesAFullyFundedSet: every path to a terminal state zeroes
// paidIn in the transaction that gets there — completeSet on the settled
// path, Abandon on the refunded one — and the two states that can carry a
// pay-in, [open] and [settling], are refused one guard earlier as not
// terminal. So a terminal set holding coins never exists on chain.
//
// The guard still matters, which is why it is tested rather than deleted:
// Prune REMOVES the record, so if a future change ever defers the zeroing,
// this is the only thing standing between that change and a set record
// discarded while the realm is still holding its payers' money, with the
// per-member paid amounts — the sole record of who is owed it — going with
// it. The harness reported it UNCAUGHT because no reachable state proves
// it; that is a statement about reachability, not about whether it should
// fire.
//
// The fixture carries no coins of its own and is not mirrored into
// totalPending: the guard aborts before Prune touches anything.
func TestPruneRefusesATerminalSetHoldingCoins(cur realm, t *testing.T) {
	b := begin()
	synthID := nextID + 20_000
	s := &set{
		id:        synthID,
		convenor:  convenor1,
		label:     "synthetic terminal with coins",
		feeBps:    SettleFeeBps,
		createdAt: Height(),
		deadline:  Height(),
		closeEnd:  Height(),
		settleEnd: Height(),
		state:     stateSettled, // terminal, so the first guard passes
		members:   avl.NewTree(),
		pairs:     avl.NewTree(),
		netValue:  50_000,
		paidIn:    50_000,
	}
	sets.Set(padID(synthID), s)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "set still holds coins", func() {
		Prune(cross(cur), synthID)
	})

	// The record survived the refusal — which is the point, since Prune's
	// effect is its removal.
	uassert.Equal(t, stateSettled, Status(synthID))
	uassert.Equal(t, int64(50_000), s.paidIn)
	uassert.Equal(t, b.pending, TotalPending())
	uassert.Equal(t, b.liab, Liabilities())

	// Zero the pay-in and the same call now succeeds: the refusal above
	// was this guard and not the terminal-state check two lines earlier.
	s.paidIn = 0
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), synthID)
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no such set", func() {
		Prune(cross(cur), synthID)
	})
}

// --- fees and surplus ---

func TestWithdrawFeesGoesOnlyToTheFeeCollector(cur realm, t *testing.T) {
	b := begin()
	uassert.Equal(t, int64(0), b.fees)

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() {
		WithdrawFees(cross(cur))
	})

	fA := testutils.TestAddress("ntfeea")
	fB := testutils.TestAddress("ntfeeb")
	id := openAs(cur, convenor1, "fee case")
	admitAs(cur, convenor1, id, fA)
	admitAs(cur, convenor1, id, fB)
	declareAs(cur, fA, id, fB, 20_000)
	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	settleAs(cur, fA, id, 20_000)

	// 1% of 20000 == 200.
	uassert.Equal(t, int64(200), FeesAccrued())
	uassert.Equal(t, int64(19_800), BalanceOf(fB))

	// Anyone may call it; the destination is a compile-time constant, so
	// there is nothing for a caller to steer.
	before := balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(mallory))
	got := WithdrawFees(cross(cur))
	uassert.Equal(t, int64(200), got)
	uassert.Equal(t, before+200, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), FeesAccrued())

	withdrawAs(cur, fB)
	uassert.Equal(t, b.held, Held())
	uassert.Equal(t, b.liab, Liabilities())
}

func TestSweepSurplusCannotReachTrackedLiabilities(cur realm, t *testing.T) {
	b := begin()
	sA := testutils.TestAddress("ntsweepa")
	sB := testutils.TestAddress("ntsweepb")

	// Park a real liability: a settling set holding a pay-in.
	id := openAs(cur, convenor1, "sweep reserve")
	admitAs(cur, convenor1, id, sA)
	admitAs(cur, convenor1, id, sB)
	declareAs(cur, sA, id, sB, 25_000)
	declareAs(cur, sB, id, sA, 5_000)
	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	settleAs(cur, sA, id, 20_000)
	uassert.Equal(t, stateSettled, Status(id))
	uassert.Equal(t, int64(0), Surplus())

	// With no out-of-band coins there is nothing to sweep, and the
	// refusal comes from the primitive's reserve check.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "coinio: no surplus to sweep for ugnot", func() {
		SweepSurplus(cross(cur), Denom)
	})

	// Force-send out-of-band coins; only those become sweepable.
	testing.IssueCoins(Address(), ugnot(7_777))
	uassert.Equal(t, int64(7_777), Surplus())
	before := balanceOf(FeeCollector)
	testing.SetRealm(testing.NewUserRealm(mallory))
	swept := SweepSurplus(cross(cur), Denom)
	uassert.Equal(t, int64(7_777), swept)
	uassert.Equal(t, before+7_777, balanceOf(FeeCollector))
	uassert.Equal(t, int64(0), Surplus())
	uassert.Equal(t, Liabilities(), Held())

	// A foreign denom is swept in full: it is not part of any tracked
	// liability.
	testing.IssueCoins(Address(), chain.NewCoins(chain.NewCoin("foocoin", 42)))
	testing.SetRealm(testing.NewUserRealm(mallory))
	sweptFoo := SweepSurplus(cross(cur), "foocoin")
	uassert.Equal(t, int64(42), sweptFoo)
	uassert.Equal(t, int64(42), coinio.HeldAt(FeeCollector, "foocoin"))
	uassert.Equal(t, Liabilities(), Held())

	// Drain back to the entry baseline.
	withdrawAs(cur, sB)
	testing.SetRealm(testing.NewUserRealm(mallory))
	WithdrawFees(cross(cur))
	uassert.Equal(t, b.liab, Liabilities())
}

// --- the payment guard on every non-payable entrypoint ---

func TestNonPayableEntrypointsRejectCoins(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "stray send")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)
	declareAs(cur, partyA, id, partyB, 10_000)

	const msg = "this entrypoint does not accept coins"

	testing.SetRealm(testing.NewUserRealm(convenor1))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Open(cross(cur), "paid open", "", MinDeclareBlocks)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Admit(cross(cur), id, mallory)
	})
	testing.SetRealm(testing.NewUserRealm(partyA))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Declare(cross(cur), id, partyB, 10_000)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Close(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Abandon(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(convenor1))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Cancel(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Lapse(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Withdraw(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Prune(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		SweepSurplus(cross(cur), Denom)
	})
	testing.SetOriginSend(nil)

	// The guard's documented scope: it fires on a direct EOA call, and
	// deliberately does NOT fire for a realm-routed call, where the
	// envelope lands at the intermediary and there is nothing here to
	// reject. Asserted so the scope is a measured fact, not a comment.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/router"))
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "convenor only", func() {
		Admit(cross(cur), id, mallory)
	})
	testing.SetOriginSend(nil)

	cancelAs(cur, convenor1, id)
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

// --- render ---

func TestRenderIndexAndSetPage(cur realm, t *testing.T) {
	begin()
	id := openAs(cur, convenor1, "Render <b>case</b>")
	admitAs(cur, convenor1, id, partyA)
	admitAs(cur, convenor1, id, partyB)
	declareAs(cur, partyA, id, partyB, 60_000)
	declareAs(cur, partyB, id, partyA, 10_000)

	index := Render("")
	uassert.True(t, strings.Contains(index, "# netting"), "index heading")
	// The index renders labels too, through its OWN sanitize call, and
	// proving the set page is sanitized proves nothing about this one:
	// deleting the index's call left the whole suite green until this line
	// existed. Asserted on the link row's own label, so the set under test
	// is the one being checked.
	uassert.False(t, strings.Contains(index, "<b>case</b>"),
		"a label must not reach the INDEX unsanitized")
	uassert.True(t, strings.Contains(index, "## Lifetime compression"), "lifetime section")
	uassert.True(t, strings.Contains(index, "no saving is claimed and no ratio is computed"),
		"the index must state the mutuality caveat")
	uassert.True(t, strings.Contains(index, "| settle fee | 1% |"), "the fee is rendered")
	uassert.True(t, strings.Contains(index, RealmPath+":"+itoa(id)), "a link to the set")

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "# netting set "+itoa(id)), "set heading")
	uassert.True(t, strings.Contains(page, "| state | **open** |"), "state row")
	uassert.True(t, strings.Contains(page, "## Compression"), "compression table")
	uassert.True(t, strings.Contains(page,
		"_Net figures are frozen at Close and read zero until then._"),
		"an open set must say its net figures are not yet real")
	uassert.True(t, strings.Contains(page, "| gross obligations | 2 | 70000 ugnot |"),
		"the gross row carries the live figures")
	uassert.True(t, strings.Contains(page, "## Members"), "members table")
	uassert.True(t, strings.Contains(page, "## Obligations"), "obligations table")

	// Free text is sanitized before it reaches markdown. The raw view
	// returns the raw value, which is the documented asymmetry.
	uassert.False(t, strings.Contains(page, "<b>case</b>"),
		"a label must not reach the page unsanitized")
	uassert.Equal(t, "Render <b>case</b>", SetLabel(id))

	// Bad paths. The unparseable branch echoes the PATH back, which is the
	// one piece of free text on this page that no member or convenor had
	// to be admitted to supply — anybody who can craft a URL supplies it —
	// so its sanitize call is asserted here and not inferred from the
	// label's.
	bad := Render("<script>alert(1)</script>")
	uassert.True(t, strings.Contains(bad, "Not a set id:"), "bad id path")
	uassert.False(t, strings.Contains(bad, "<script>"),
		"an unparseable path must not reach the page unsanitized")
	uassert.True(t, strings.Contains(Render("not-an-id"), "Not a set id:"), "bad id path")
	uassert.True(t, strings.Contains(Render("999999"), "No set `999999`."), "unknown id path")

	// A settling set renders its pay-in progress.
	testing.SkipHeights(MinDeclareBlocks)
	closeAs(cur, mallory, id)
	page = Render(itoa(id))
	uassert.True(t, strings.Contains(page, "| state | **settling** |"), "settling state")
	uassert.True(t, strings.Contains(page, "| paid in | 0 of 50000 ugnot |"), "pay-in row")
	uassert.True(t, strings.Contains(page, "| net transfers | 2 | 50000 ugnot |"),
		"the net row is frozen at Close")

	settleAs(cur, partyA, id, 50_000)
	withdrawAs(cur, partyB)
	testing.SetRealm(testing.NewUserRealm(mallory))
	WithdrawFees(cross(cur))
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

// TestRenderSetSanitizesTheMemo exists because the memo is the one piece
// of convenor free text that no other test in this file ever sets:
// openAs() opens with an empty memo, so renderSet's `if s.memo != ""`
// branch — and the sanitize call inside it — was never executed by the
// suite at all. Deleting that call was UNCAUGHT. A branch nothing enters
// is covered by nothing, however well covered the line above it is.
func TestRenderSetSanitizesTheMemo(cur realm, t *testing.T) {
	begin()
	const memo = "settle by <b>Friday</b>"

	testing.SetRealm(testing.NewUserRealm(convenor2))
	id := Open(cross(cur), "memo case", memo, MinDeclareBlocks)

	page := Render(itoa(id))
	uassert.True(t, strings.Contains(page, "# netting set "+itoa(id)), "set heading")
	uassert.False(t, strings.Contains(page, "<b>Friday</b>"),
		"a memo must not reach the page unsanitized")
	// The same documented asymmetry the label has: the raw view returns
	// the raw value, so a reader can still recover exactly what was
	// written, and only the markdown path is escaped.
	uassert.Equal(t, memo, SetMemo(id))

	cancelAs(cur, convenor2, id)
	testing.SetRealm(testing.NewUserRealm(mallory))
	Prune(cross(cur), id)
}

func TestRenderRowCapIsStated(cur realm, t *testing.T) {
	begin()
	// MaxRenderRows members, plus one, so the truncation notice fires.
	const n = MaxRenderRows + 1
	if n > MaxMembers {
		// MaxMembers (32) is below MaxRenderRows (50), so a single set
		// can never truncate the MEMBER table. Assert the stated bound
		// rather than pretending to exercise an unreachable branch.
		uassert.True(t, MaxMembers < MaxRenderRows,
			"a set cannot hold enough members to truncate the member table")
		return
	}
	t.Fatalf("unreachable: MaxMembers=%d now exceeds MaxRenderRows=%d, so the "+
		"member-table truncation branch needs a real test", MaxMembers, MaxRenderRows)
}

// --- internals ---

func TestCheckedAdd(t *testing.T) {
	const maxInt64 = int64(9223372036854775807)
	const minInt64 = int64(-9223372036854775808)

	sum, ok := checkedAdd(2, 3)
	uassert.True(t, ok)
	uassert.Equal(t, int64(5), sum)

	// A negative addend is the portfolio's checkedSub: there is no
	// checkedSub anywhere in onyx/, and Declare relies on this branch.
	sum, ok = checkedAdd(5, -3)
	uassert.True(t, ok)
	uassert.Equal(t, int64(2), sum)
	sum, ok = checkedAdd(0, -7)
	uassert.True(t, ok)
	uassert.Equal(t, int64(-7), sum)

	_, ok = checkedAdd(maxInt64, 1)
	uassert.False(t, ok, "positive overflow must be refused")
	_, ok = checkedAdd(minInt64, -1)
	uassert.False(t, ok, "negative overflow must be refused")
	sum, ok = checkedAdd(maxInt64, 0)
	uassert.True(t, ok)
	uassert.Equal(t, maxInt64, sum)
	sum, ok = checkedAdd(minInt64, 0)
	uassert.True(t, ok)
	uassert.Equal(t, minInt64, sum)
	sum, ok = checkedAdd(maxInt64, minInt64)
	uassert.True(t, ok)
	uassert.Equal(t, int64(-1), sum)
}

func TestPairKeyRoundTrips(t *testing.T) {
	a := partyA.String()
	b := partyB.String()
	pk := pairKey(a, b)
	uassert.NotEqual(t, pairKey(b, a), pk, "the graph is directed")

	debtor, creditor := splitPairKey(pk)
	uassert.Equal(t, a, debtor)
	uassert.Equal(t, b, creditor)

	// The separator cannot appear inside a bech32 address, so no two
	// distinct pairs can collide into one key. Proven on the addresses
	// this file actually uses rather than asserted in prose.
	for _, s := range []string{a, b, partyC.String(), mallory.String(), FeeCollector.String()} {
		uassert.False(t, strings.Contains(s, "\n"),
			"an address must not contain the pair separator")
	}

	// A key with no separator degrades to debtor-only rather than
	// panicking, which is what keeps Render total.
	debtor, creditor = splitPairKey("nosep")
	uassert.Equal(t, "nosep", debtor)
	uassert.Equal(t, "", creditor)
}

func TestBpsRendersExactly(t *testing.T) {
	uassert.Equal(t, "0%", bps(0))
	uassert.Equal(t, "1%", bps(100))
	uassert.Equal(t, "5%", bps(MaxFeeBps))
	uassert.Equal(t, "1%", bps(SettleFeeBps))
	uassert.Equal(t, "0.5%", bps(50))
	uassert.Equal(t, "0.01%", bps(1))
	uassert.Equal(t, "0.1%", bps(10))
	uassert.Equal(t, "2.25%", bps(225))
	uassert.Equal(t, "2.05%", bps(205))
	uassert.Equal(t, "2.5%", bps(250))
}

func TestPadIDSortsLexicographically(t *testing.T) {
	uassert.Equal(t, 20, len(padID(1)))
	uassert.Equal(t, 20, len(padID(1_000_000)))
	uassert.True(t, padID(2) > padID(1), "padded ids must sort numerically")
	uassert.True(t, padID(10) > padID(9), "the padding is what makes 10 > 9")
	uassert.True(t, padID(100) > padID(99))

	// padID's `len(s) >= width` branch is UNREACHABLE for every id this
	// realm can issue, and that is a property of int64 rather than a
	// convention worth assuming: the largest int64 is 9223372036854775807,
	// NINETEEN digits, so a positive id always takes the padding path.
	// Prove that bound instead of stating it — the exact string below
	// carries exactly one zero of padding, which is the proof — and then
	// exercise the unpadded branch with the only shape that reaches it, a
	// 20-character negative that nextID never produces.
	maxID := int64(9223372036854775807)
	if got := len(strconv.FormatInt(maxID, 10)); got != 19 {
		t.Fatalf("int64 max renders in %d digits, not 19; padID's width of 20 is no longer one wider than the widest id", got)
	}
	uassert.Equal(t, "09223372036854775807", padID(maxID))
	uassert.Equal(t, "-9223372036854775807", padID(-9223372036854775807))
}

func TestShortAddr(t *testing.T) {
	uassert.Equal(t, "short", shortAddr("short"))
	uassert.Equal(t, "exactly14chars", shortAddr("exactly14chars"))
	long := partyA.String()
	got := shortAddr(long)
	uassert.True(t, strings.HasPrefix(got, long[:8]), "the prefix is kept")
	uassert.True(t, strings.HasSuffix(got, long[len(long)-4:]), "the suffix is kept")
	uassert.True(t, strings.Contains(got, "…"), "the elision is marked")
}

func TestConvenorCountCannotGoNegative(cur realm, t *testing.T) {
	begin()
	// bumpConvenor is a local helper, so its panic never crosses a realm
	// boundary and Panics* is the right family — Aborts* would not catch
	// it at all.
	uassert.PanicsWithMessage(t, cur, "netting: convenor open count went negative", func() {
		bumpConvenor(mallory.String(), -1)
	})
	uassert.Equal(t, int64(0), OpenOf(mallory))
}

func TestItoa(t *testing.T) {
	uassert.Equal(t, "0", itoa(0))
	uassert.Equal(t, "-1", itoa(-1))
	uassert.Equal(t, "1000", itoa(MinObligation))
}
