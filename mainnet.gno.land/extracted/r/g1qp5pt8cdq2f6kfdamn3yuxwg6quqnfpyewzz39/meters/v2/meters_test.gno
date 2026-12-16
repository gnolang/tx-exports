package meters

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	testAdmin = testutils.TestAddress("mtradmin")
	prov1     = testutils.TestAddress("mtrprov1")
	prov2     = testutils.TestAddress("mtrprov2")
	alice     = testutils.TestAddress("mtralice")
	bob       = testutils.TestAddress("mtrbob")
	mallory   = testutils.TestAddress("mtrmallory")
)

// Established harness facts, carried from the sibling realms' suites: init
// runs with an empty origin context; the banker resets between tests while
// realm globals persist, so conservation is asserted in DELTA form after
// re-seeding carried liabilities; testing.SetRealm affects only the frame
// that calls it; testing.SkipHeights WIPES the origin/realm context, so every
// caller is re-armed after a skip.
func init() {
	admin = testAdmin
	feeRecipient = testAdmin
	self = chain.PackageAddress("gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/meters/v2")
}

type baseline struct{ held, users, fees int64 }

func begin() baseline {
	if l := Liabilities(); l > 0 {
		testing.IssueCoins(Address(), ugnot(l))
	}
	return snap()
}

func snap() baseline {
	return baseline{held: Held(), users: UsersTotal(), fees: FeesAccrued()}
}

// conserved asserts ΔH == ΔU + ΔF + extraSurplus — the realm's monetary
// invariant in delta form. UsersTotal covers enrollment deposits AND provider
// claimables alike (both are ledger accounts).
func (b baseline) conserved(t *testing.T, extraSurplus int64) {
	t.Helper()
	dH := Held() - b.held
	dU := UsersTotal() - b.users
	dF := FeesAccrued() - b.fees
	if dH != dU+dF+extraSurplus {
		t.Fatalf("conservation violated: ΔH=%d ΔU=%d ΔF=%d ΔS=%d", dH, dU, dF, extraSurplus)
	}
	if Liabilities() != UsersTotal()+FeesAccrued() {
		t.Fatalf("Liabilities() = %d, want U+F", Liabilities())
	}
}

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func ugnot(n int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, n))
}

// meterAs publishes a meter (non-payable: envelope explicitly cleared).
func meterAs(cur realm, from address, title string, price, period int64, edges, rates string) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	return CreateMeter(cross(cur), title, "call", price, period, edges, rates, MaxFeeBps)
}

// enrollAs performs a chain-faithful enroll: envelope staged AND landed.
func enrollAs(cur realm, from address, meterID, pay int64) int64 {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(pay))
	testing.IssueCoins(Address(), ugnot(pay))
	return Enroll(cross(cur), meterID)
}

// depositAs tops up an enrollment, chain-faithfully.
func depositAs(cur realm, from address, enrollID, pay int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(ugnot(pay))
	testing.IssueCoins(Address(), ugnot(pay))
	Deposit(cross(cur), enrollID)
}

// recordAs posts usage as the provider (non-payable).
func recordAs(cur realm, from address, enrollID, units int64) {
	testing.SetRealm(testing.NewUserRealm(from))
	testing.SetOriginCaller(from)
	testing.SetOriginSend(nil)
	Record(cross(cur), enrollID, units)
}

// --- pricing arithmetic, asserted against hand-computed values ---

// A flat meter (no edges, one full rate) prices at exactly list: the
// degenerate schedule is the identity, so base == charge at every amount.
func TestPriceOfFlatIsList(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "flat", 100, MinPeriodBlocks, "", "10000")
	uassert.Equal(t, int64(0), PriceOf(id, 0))
	uassert.Equal(t, int64(100), PriceOf(id, 1))
	uassert.Equal(t, int64(100_000), PriceOf(id, 1000))
}

// A graduated meter discounts marginally. Schedule: first 1000ugnot of base at
// full rate, the next 9000 at 50%, everything above at 10%. Hand-computed at
// the edges and across them — the off-by-one tiers documents lives exactly at
// an edge, so both sides of each edge are asserted.
func TestPriceOfGraduatedMarginal(cur realm, t *testing.T) {
	// unitPrice 10 => base = 10·units. Edges in BASE ugnot.
	id := meterAs(cur, prov1, "grad", 10, MinPeriodBlocks, "1000,10000", "10000,5000,1000")
	// 100 units: base 1000 — exactly fills tier 0: 1000·1.0 = 1000.
	uassert.Equal(t, int64(1000), PriceOf(id, 100))
	// 101 units: base 1010 — one 10-slice into tier 1: 1000 + 10·0.5 = 1005.
	uassert.Equal(t, int64(1005), PriceOf(id, 101))
	// 1000 units: base 10000 — 1000 + 9000·0.5 = 5500.
	uassert.Equal(t, int64(5500), PriceOf(id, 1000))
	// 2000 units: base 20000 — 5500 + 10000·0.1 = 6500.
	uassert.Equal(t, int64(6500), PriceOf(id, 2000))
	// Charge can never exceed list (tiers' rate cap, asserted at scale).
	if c := PriceOf(id, 123456); c > 123456*10 {
		t.Fatalf("charge %d exceeds list %d", c, 123456*10)
	}
}

// --- CreateMeter validation ---

func TestCreateMeterValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "title must be 1..80 bytes", func() {
		CreateMeter(cross(cur), "", "call", 1, MinPeriodBlocks, "", "10000", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "unit must be 1..24 bytes", func() {
		CreateMeter(cross(cur), "x", strings.Repeat("u", MaxUnitLen+1), 1, MinPeriodBlocks, "", "10000", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "unitPrice must be 1..1000000000ugnot", func() {
		CreateMeter(cross(cur), "x", "call", 0, MinPeriodBlocks, "", "10000", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "periodBlocks must be 10..7500000", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks-1, "", "10000", MaxFeeBps)
	})
	// Schedule refusals surface tiers' own errors, not a local restatement.
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "schedule:", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks, "100", "10000", MaxFeeBps) // rate count != edges+1
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "schedule:", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks, "", "10001", MaxFeeBps) // rate > RateScale
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "schedule:", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks, "200,100", "10000,5000,1000", MaxFeeBps) // non-ascending
	})
	// A hostile element count dies on count, before values materialise.
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "too many edges", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks,
			"1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16", "10000", MaxFeeBps)
	})
	// Fee-ceiling consent: a provider who signed for 0 bps is refused while
	// the protocol fee is above it.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "exceeds the ceiling you signed for", func() {
		CreateMeter(cross(cur), "x", "call", 1, MinPeriodBlocks, "", "10000", 0)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// --- enrollment lifecycle ---

func TestEnrollLifecycle(cur realm, t *testing.T) {
	b := begin()
	id := meterAs(cur, prov1, "svc", 100, MinPeriodBlocks, "", "10000")

	eid := enrollAs(cur, alice, id, 5000)
	uassert.Equal(t, int64(5000), BalanceOf(eid))

	// Duplicate active enrollment on the same meter refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(ugnot(1))
	testing.IssueCoins(Address(), ugnot(1))
	uassert.AbortsWithMessage(t, cur, "an active enrollment on this meter already exists", func() {
		Enroll(cross(cur), id)
	})
	// The refused send sits on the realm as surplus (the abort reverted the
	// enrollment, not the banker transfer the harness already landed).
	b.conserved(t, 1)

	// Exit refunds the full untouched deposit and frees the slot.
	balBefore := coinsOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	uassert.Equal(t, balBefore+5000, coinsOf(alice))
	_, _, _, status, _, _, _, _ := EnrollInfo(eid)
	uassert.Equal(t, EnrollExited, status)
	eid2 := enrollAs(cur, alice, id, 100)
	if eid2 == eid {
		t.Fatalf("re-enrollment must be a fresh id")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid2)

	// Terminal: nothing works on an exited enrollment.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "enrollment is exited", func() {
		WithdrawDeposit(cross(cur), eid, 1)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "enrollment is exited", func() {
		Record(cross(cur), eid, 1)
	})
}

func TestEnrollRefusedOnRetiredMeter(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "soon-gone", 1, MinPeriodBlocks, "", "10000")
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	RetireMeter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "meter is retired", func() {
		Enroll(cross(cur), id)
	})
}

// --- Record: authorization, accumulation, the deposit bound ---

func TestRecordAuthorization(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "authz", 100, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000)

	for _, intruder := range []address{mallory, alice} {
		testing.SetRealm(testing.NewUserRealm(intruder))
		testing.SetOriginCaller(intruder)
		testing.SetOriginSend(nil)
		uassert.AbortsWithMessage(t, cur, "only the provider may record usage", func() {
			Record(cross(cur), eid, 1)
		})
	}
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "unknown enrollment 999999", func() {
		Record(cross(cur), 999999, 1)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "units must be positive", func() {
		Record(cross(cur), eid, 0)
	})
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "units must be positive", func() {
		Record(cross(cur), eid, -5)
	})
	// Coins on a non-payable entrypoint are refused outright.
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(ugnot(1))
	uassert.AbortsWithMessage(t, cur, "this function does not accept coins", func() {
		Record(cross(cur), eid, 1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
}

// Duplicate posts accumulate — two Records of 3 and 4 price exactly as one of
// 7, because the charge is a function of the period total, not of the posts.
func TestRecordAccumulatesAcrossPosts(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "accum", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000)
	recordAs(cur, prov1, eid, 3)
	recordAs(cur, prov1, eid, 4)
	uassert.Equal(t, int64(70), PendingChargeOf(eid))
	uassert.Equal(t, PriceOf(id, 7), PendingChargeOf(eid))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
}

// The deposit bound, measured at its exact boundary: a posting whose charge
// equals the balance is accepted; one unit more is refused, and the refusal
// leaves the accumulator untouched.
func TestRecordDepositBoundIsExact(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "bound", 100, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000) // room for exactly 10 units
	recordAs(cur, prov1, eid, 10)         // charge 1000 == balance 1000: accepted
	uassert.Equal(t, int64(1000), PendingChargeOf(eid))
	uassert.Equal(t, int64(0), ChargeHeadroomOf(eid))
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "deposit bound", func() {
		Record(cross(cur), eid, 1)
	})
	uassert.Equal(t, int64(1000), PendingChargeOf(eid)) // refusal did not clip
	// A top-up reopens headroom.
	depositAs(cur, alice, eid, 100)
	recordAs(cur, prov1, eid, 1)
	uassert.Equal(t, int64(1100), PendingChargeOf(eid))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
}

func TestRecordRefusedOnRetiredMeter(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "retire-usage", 1, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 100)
	recordAs(cur, prov1, eid, 5)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	RetireMeter(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "meter is retired; no new usage", func() {
		Record(cross(cur), eid, 1)
	})
	// The consumer's funds paths stay whole after retirement.
	provBefore := ClaimableOf(prov1)
	balBefore := coinsOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid) // settles the 5 units at price 1, refunds 95
	uassert.Equal(t, provBefore+5, ClaimableOf(prov1))
	uassert.Equal(t, balBefore+95, coinsOf(alice))
	// No ClaimAll here: the LEDGER carries prov1's claimable from earlier
	// tests while the banker's coins reset per test, so a full claim would
	// ask the realm to send coins it holds only in tests that seeded them.
	// The settlement delta above is this test's whole claim.
}

// --- settlement ---

// An elapsed period settles lazily on the next touch: the charge moves from
// the enrollment deposit to the provider's claimable, fee split at the
// enrollment's snapshotted bps.
func TestSettlementMovesChargeWithFee(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100) // 1%
	id := meterAs(cur, prov1, "settled", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 10_000)
	recordAs(cur, prov1, eid, 50) // charge 500
	provBefore := ClaimableOf(prov1)
	feesBefore := FeesAccrued()

	testing.SkipHeights(MinPeriodBlocks) // period rolls over; context wiped
	testing.SetRealm(testing.NewUserRealm(bob))                             // ANYONE settles — the permissionless valve
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	Settle(cross(cur), eid)

	uassert.Equal(t, int64(9_500), BalanceOf(eid))
	uassert.Equal(t, provBefore+495, ClaimableOf(prov1)) // 500 − 1% fee
	uassert.Equal(t, feesBefore+5, FeesAccrued())
	uassert.Equal(t, int64(0), PendingChargeOf(eid))
	b.conserved(t, 0)

	// Settle with nothing elapsed is a refused no-op.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to settle: the current period is still open", func() {
		Settle(cross(cur), eid)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	// Drain the 5-ugnot pot this test accrued: the LEDGER persists across
	// tests while the banker's coins do not, so a pot left here would make a
	// later test's WithdrawFees pay out coins the realm no longer holds — a
	// native send panic instead of an abort, measured before this line
	// existed.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
}

// Periods with no recorded usage owe zero: a long silence between touches
// settles exactly one period's worth of usage, however many boundaries passed.
func TestEmptyPeriodsOweZero(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "quiet", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000)
	recordAs(cur, prov1, eid, 10) // charge 100 pending in period 0

	testing.SkipHeights(MinPeriodBlocks * 5) // five boundaries pass
	recordAs(cur, prov1, eid, 1)             // lazy-settles period 0, records in period 5

	uassert.Equal(t, int64(900), BalanceOf(eid)) // exactly one 100 charge
	_, _, _, _, _, usage, usagePeriod, settled := EnrollInfo(eid)
	uassert.Equal(t, int64(1), usage)
	uassert.Equal(t, int64(5), usagePeriod)
	uassert.Equal(t, int64(1), settled)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// --- consumer withdrawals: the pending reserve ---

func TestWithdrawHoldsPendingCharge(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "reserve", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000)
	recordAs(cur, prov1, eid, 30) // pending 300; free 700

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "withdrawable is 700", func() {
		WithdrawDeposit(cross(cur), eid, 701)
	})
	balBefore := coinsOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	WithdrawDeposit(cross(cur), eid, 700)
	uassert.Equal(t, balBefore+700, coinsOf(alice))
	uassert.Equal(t, int64(300), BalanceOf(eid)) // exactly the pending charge

	// Only the consumer may withdraw; the provider cannot touch the deposit.
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "only the consumer may withdraw the deposit", func() {
		WithdrawDeposit(cross(cur), eid, 1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid) // settles the 300 to the provider, refunds 0
	uassert.Equal(t, int64(0), BalanceOf(eid))
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// Exit mid-period charges what was consumed — exiting is not an escape from
// recorded usage — and refunds the exact remainder.
func TestExitSettlesPartialPeriod(cur realm, t *testing.T) {
	b := begin()
	id := meterAs(cur, prov1, "exitmid", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 1000)
	recordAs(cur, prov1, eid, 25) // pending 250
	balBefore := coinsOf(alice)
	provBefore := ClaimableOf(prov1)

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	uassert.Equal(t, balBefore+750, coinsOf(alice))
	uassert.Equal(t, provBefore+250, ClaimableOf(prov1))
	b.conserved(t, 0)
	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
}

// --- payouts ---

func TestClaimPaths(cur realm, t *testing.T) {
	id := meterAs(cur, prov2, "claims", 100, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, bob, id, 5000)
	recordAs(cur, prov2, eid, 20) // 2000
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid) // settles 2000 to prov2, refunds 3000

	testing.SetRealm(testing.NewUserRealm(prov2))
	testing.SetOriginCaller(prov2)
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "feeledger: insufficient balance", func() {
		Claim(cross(cur), 2001)
	})
	balBefore := coinsOf(prov2)
	testing.SetRealm(testing.NewUserRealm(prov2))
	testing.SetOriginCaller(prov2)
	testing.SetOriginSend(nil)
	Claim(cross(cur), 500)
	testing.SetRealm(testing.NewUserRealm(prov2))
	testing.SetOriginCaller(prov2)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	uassert.Equal(t, balBefore+2000, coinsOf(prov2))
	testing.SetRealm(testing.NewUserRealm(prov2))
	testing.SetOriginCaller(prov2)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "nothing to claim", func() {
		ClaimAll(cross(cur))
	})

	// Fees: recipient-only, and only the pot.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "fee recipient only", func() {
		WithdrawFees(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "no fees accrued", func() {
		WithdrawFees(cross(cur))
	})
}

// --- quotas, zero-free ---

func TestProviderQuotaFreesOnRetire(cur realm, t *testing.T) {
	who := testutils.TestAddress("mtrquota")
	var last int64
	for i := 0; i < MaxMetersPerProvider; i++ {
		last = meterAs(cur, who, "q", 1, MinPeriodBlocks, "", "10000")
	}
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "per-provider meter limit reached", func() {
		CreateMeter(cross(cur), "q", "call", 1, MinPeriodBlocks, "", "10000", MaxFeeBps)
	})
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	RetireMeter(cross(cur), last)
	id := meterAs(cur, who, "q-again", 1, MinPeriodBlocks, "", "10000")
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
	RetireMeter(cross(cur), id)
	for i := 0; i < MaxMetersPerProvider-1; i++ {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginCaller(who)
		testing.SetOriginSend(nil)
		RetireMeter(cross(cur), last-int64(MaxMetersPerProvider-1)+int64(i))
	}
	if providerNum.Get(who.String()) != nil {
		t.Fatalf("provider counter must be removed at zero, not kept as a dead key")
	}
}

// --- admin ---

func TestAdminSurface(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "admin only", func() {
		SetFeeBps(cross(cur), 1)
	})
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "fee must be 0..1000 bps", func() {
		SetFeeBps(cross(cur), MaxFeeBps+1)
	})

	// Fee snapshot semantics: an existing meter keeps its creation-time fee.
	id := meterAs(cur, prov1, "snap", 10, MinPeriodBlocks, "", "10000")
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 100)
	_, _, _, _, _, mFee, _, _ := MeterInfo(id)
	uassert.Equal(t, int64(0), mFee)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)

	// Two-step transfer with consent.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginCaller(mallory)
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "no admin transfer staged for caller", func() {
		AcceptAdmin(cross(cur))
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, bob, Admin())
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	TransferAdmin(cross(cur), testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	AcceptAdmin(cross(cur))
	uassert.Equal(t, testAdmin, Admin())
}

// --- full-lifecycle conservation ---

func TestLifecycleConservation(cur realm, t *testing.T) {
	b := begin()
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 250) // 2.5%
	id := meterAs(cur, prov1, "cycle", 7, MinPeriodBlocks, "100,1000", "10000,5000,2000")
	eid := enrollAs(cur, alice, id, 50_000)
	depositAs(cur, alice, eid, 10_000)
	recordAs(cur, prov1, eid, 40) // base 280: 100 + 180·0.5 = 190
	uassert.Equal(t, int64(190), PendingChargeOf(eid))

	testing.SkipHeights(MinPeriodBlocks)
	recordAs(cur, prov1, eid, 300) // settles 190; new period base 2100: 100+450+220 = 770
	uassert.Equal(t, int64(770), PendingChargeOf(eid))

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	WithdrawDeposit(cross(cur), eid, 50_000) // free = 59810 − 770 = 59040 ≥ 50000
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid) // settles 770, refunds the rest

	testing.SetRealm(testing.NewUserRealm(prov1))
	testing.SetOriginCaller(prov1)
	testing.SetOriginSend(nil)
	ClaimAll(cross(cur))
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	WithdrawFees(cross(cur))
	b.conserved(t, 0)
	uassert.Equal(t, int64(0), Liabilities())
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SetFeeBps(cross(cur), 0)
}

// --- Render ---

func TestRenderSmoke(cur realm, t *testing.T) {
	hostile := "[evil](https://x) `code`"
	id := meterAs(cur, prov1, hostile, 10, MinPeriodBlocks, "100", "10000,5000")
	home := Render("")
	if !strings.Contains(home, "meters — usage-based billing") {
		t.Fatalf("home header missing")
	}
	if strings.Contains(home, "[evil](https://x)") {
		t.Fatalf("hostile title must not survive sanitization on home")
	}
	page := Render("meter/" + itoa(id))
	if !strings.Contains(page, "| 100 | 5000 |") {
		t.Fatalf("schedule table must show the tier rows, got:\n%s", page)
	}
	if strings.Contains(page, "[evil](https://x)") {
		t.Fatalf("hostile title must not survive sanitization on the meter page")
	}
	eid := enrollAs(cur, alice, id, 500)
	ep := Render("enroll/" + itoa(eid))
	if !strings.Contains(ep, "balance: 500"+Denom) {
		t.Fatalf("enrollment page must show the balance, got:\n%s", ep)
	}
	if !strings.Contains(Render("nope"), "unknown path") {
		t.Fatalf("unknown path must say so")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
}

// --- audit regressions ---

// R1: a zero-charge settlement must clear the accumulator without moving
// funds. Before the fix, settleUsage called MustWithdraw(0), which the ledger
// refuses, so the first touch after recording free-tier usage panicked and
// every path to the enrollment's funds routed through that panic: the deposit
// was stranded forever. Both zero-charge routes are pinned: a 0-rate first
// tier (the configuration the realm's own doc recommends), and a positive
// rate whose per-slice floor rounds to zero.
func TestFreeTierUsageDoesNotWedgeTheDeposit(cur realm, t *testing.T) {
	// 0-rate first tier up to base 1000, then full rate.
	id := meterAs(cur, prov1, "freetier", 10, MinPeriodBlocks, "1000", "0,10000")
	eid := enrollAs(cur, alice, id, 500)
	recordAs(cur, prov1, eid, 50) // base 500, entirely inside the free tier
	uassert.Equal(t, int64(0), PendingChargeOf(eid))

	// Immediate Exit was the shortest wedge path: settleUsage runs on the
	// partial period with charge 0.
	balBefore := coinsOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	uassert.Equal(t, balBefore+500, coinsOf(alice)) // full refund, nothing owed

	// The rollover path: record free usage, cross the boundary, then every
	// touch (Settle is the permissionless one) must work and move nothing.
	eid2 := enrollAs(cur, alice, id, 700)
	recordAs(cur, prov1, eid2, 30)
	provBefore := ClaimableOf(prov1)
	testing.SkipHeights(MinPeriodBlocks)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)
	testing.SetOriginSend(nil)
	Settle(cross(cur), eid2)
	uassert.Equal(t, int64(700), BalanceOf(eid2))
	uassert.Equal(t, provBefore, ClaimableOf(prov1))
	_, _, _, _, _, usage2, _, settled2 := EnrollInfo(eid2)
	uassert.Equal(t, int64(0), usage2)
	uassert.Equal(t, int64(0), settled2) // a free period is not a settled one
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid2)
}

// R1's second route: a positive rate can still price a small base at zero by
// the per-slice floor (rate 1 bp, base < 10000 -> floor 0).
func TestRoundingToZeroChargeIsSafe(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "dust", 1, MinPeriodBlocks, "", "1")
	eid := enrollAs(cur, alice, id, 100)
	recordAs(cur, prov1, eid, 5) // base 5, charge floor(5*1/10000) = 0
	uassert.Equal(t, int64(0), PendingChargeOf(eid))
	balBefore := coinsOf(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
	uassert.Equal(t, balBefore+100, coinsOf(alice))
}

// Y1: a provider title carrying a pipe must not open new table columns on the
// home page -- an injected cell under the "list price" header is a lure on
// the one page a consumer reads before enrolling. TableCell escapes the pipe;
// the assertion is on the rendered row's column count.
func TestRenderHomeEscapesPipesInTableCells(cur realm, t *testing.T) {
	evil := "svc | call | 1ugnot | 10 blocks | active"
	id := meterAs(cur, prov1, evil, 777, MinPeriodBlocks, "", "10000")
	home := Render("")
	// Find this meter's row by its unique price and count its columns.
	var row string
	for _, line := range strings.Split(home, "\n") {
		if strings.Contains(line, "777"+Denom) {
			row = line
			break
		}
	}
	if row == "" {
		t.Fatalf("the new meter's row is missing from the home page:\n%s", home)
	}
	// Structural pipes only: an escaped \| is cell CONTENT, not a column
	// boundary, so it is subtracted before the count is compared.
	if n := strings.Count(row, "|") - strings.Count(row, "\\|"); n != 7 { // 6 columns = 7 pipes
		t.Fatalf("pipe injection: row has %d structural pipes, want 7: %s", n, row)
	}
	if !strings.Contains(row, "\\|") {
		t.Fatalf("the hostile pipes must be escaped, got: %s", row)
	}
	_ = id
}

// Y2: the home table is newest-first, so a squatter cannot occupy the visible
// catalog by retiring 20 early meters once -- the newest creation always
// renders.
func TestRenderHomeIsNewestFirst(cur realm, t *testing.T) {
	id := meterAs(cur, prov2, "newest-marker", 31337, MinPeriodBlocks, "", "10000")
	home := Render("")
	if !strings.Contains(home, "31337"+Denom) {
		t.Fatalf("the newest meter must render on the home page:\n%s", home)
	}
	first := strings.Index(home, "| "+itoa(id)+" |")
	if first == -1 {
		t.Fatalf("newest meter's row missing")
	}
	// Meter 0 was created many tests ago; with RenderLimit rows shown
	// newest-first and far more than RenderLimit meters live, it must be gone.
	if strings.Contains(home, "| 0 |") {
		t.Fatalf("oldest meter still renders; ordering is not newest-first:\n%s", home)
	}
}

// PriceOf is a view any consumer prices against before enrolling; its
// overflow guard must refuse, not wrap. PriceOf is non-crossing and called
// directly, so the panic is LOCAL -- Panics*, never Aborts* (the house
// gotcha: the family is chosen by the callback shape, not the code under
// test).
func TestPriceOfRefusesOverflow(cur realm, t *testing.T) {
	id := meterAs(cur, prov1, "overflow", MaxUnitPrice, MinPeriodBlocks, "", "10000")
	uassert.PanicsContains(t, cur, "base overflow", func() {
		PriceOf(id, 9223372036854775807)
	})
}

// SweepDenom's reserve is Liabilities(): user deposits and the fee pot are
// structurally unreachable, and only true surplus (coins sent outside any
// entrypoint) moves.
func TestSweepHoldsLiabilities(cur realm, t *testing.T) {
	b := begin()
	id := meterAs(cur, prov1, "sweepable", 10, MinPeriodBlocks, "", "10000")
	eid := enrollAs(cur, alice, id, 500)
	testing.IssueCoins(Address(), ugnot(100)) // out-of-band surplus
	feeBefore := coinsOf(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	testing.SetOriginCaller(testAdmin)
	testing.SetOriginSend(nil)
	SweepDenom(cross(cur), Denom)
	uassert.Equal(t, feeBefore+100, coinsOf(testAdmin)) // exactly the surplus
	uassert.Equal(t, int64(500), BalanceOf(eid))        // the deposit is untouched
	b.conserved(t, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(nil)
	Exit(cross(cur), eid)
}
