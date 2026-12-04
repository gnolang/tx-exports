package cribb

import (
	"chain/runtime"
	"testing"
)

// STAGE B oracle tests: behaviour at the trust boundaries, through the REAL
// entry points with a REAL GRC20 collateral token. These pin down what the
// oracle does and does NOT protect against (see SECURITY_NOTES.md, "Oracle").

func xRemoveReporter(cur realm, c runtime.Realm, r address) {
	testing.SetRealm(c)
	RemoveReporter(cross(cur), r)
}

func xRecoverOracle(cur realm, c runtime.Realm, id uint64) {
	testing.SetRealm(c)
	RecoverOracle(cross(cur), id)
}

func TestOracleNonReporterCannotSubmit(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	obsBefore := eng.observations.Size()
	noCoins()
	wantPanic(t, "random user", func() { xSubmitPrice(cross(cur), userR(gAddr("rando")), w.id, p0) }, string(ErrNotReporter))
	wantPanic(t, "admin is not automatically a reporter", func() { xSubmitPrice(cross(cur), userR(initialAdmin), w.id, p0) }, string(ErrNotReporter))
	wantPanic(t, "contract realm", func() {
		xSubmitPrice(cross(cur), userR(gAddr("rep1")), 99, p0) // reporter, unknown market
	}, string(ErrUnknownMarket))
	wantPanic(t, "zero price", func() { xSubmitPrice(cross(cur), userR(gAddr("rep1")), w.id, 0) }, "zero price")
	wantTrue(t, "no observation was written by rejected calls", eng.observations.Size() == obsBefore)

	// a removed reporter loses the right immediately
	xRemoveReporter(cross(cur), userR(initialAdmin), gAddr("rep3"))
	wantPanic(t, "removed reporter", func() { xSubmitPrice(cross(cur), userR(gAddr("rep3")), w.id, p0) }, string(ErrNotReporter))
	// only the admin can remove
	wantPanic(t, "non-admin remove", func() { xRemoveReporter(cross(cur), userR(gAddr("rep1")), gAddr("rep2")) }, string(ErrNotAdmin))
}

// With three fresh reporters one liar cannot move the median, whichever
// reporter (and so whichever position in address order) the liar is.
func TestOracleOneLiarAmongThreeCannotMovePrice(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	noCoins()
	names := []string{"rep1", "rep2", "rep3"}
	for _, liar := range names {
		for _, n := range names { // everybody honest again
			xSubmitPrice(cross(cur), userR(gAddr(n)), w.id, p0)
		}
		xSubmitPrice(cross(cur), userR(gAddr(liar)), w.id, p0*10)
		ms, _ := eng.getMarket(w.id)
		wantU(t, "accepted price is the honest median, liar "+liar, ms.Price.Price, p0)
		wantTrue(t, "breaker not tripped, liar "+liar, !ms.OracleTripped)
		xSubmitPrice(cross(cur), userR(gAddr(liar)), w.id, p0*1) // liar lowballs next
		xSubmitPrice(cross(cur), userR(gAddr(liar)), w.id, p0/10)
		ms, _ = eng.getMarket(w.id)
		wantU(t, "low-ball liar cannot move it either, liar "+liar, ms.Price.Price, p0)
		wantTrue(t, "breaker not tripped after low-ball, liar "+liar, !ms.OracleTripped)
	}
}

// With only TWO fresh reporters (quorum 2) one liar has half the weight: the
// mean jumps out of the band and trips the breaker. That is a denial of service
// (borrow/withdraw/liquidate blocked), not a price takeover, and it is
// recoverable: remove the liar, add an honest reporter, the next in-band
// aggregate clears the trip. THIS TEST DOCUMENTS A RESIDUAL RISK; it does not
// claim the oracle is manipulation-proof.
func TestOracleThinQuorumLiarTripsBreakerAndRecovery(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	noCoins()
	xRemoveReporter(cross(cur), userR(initialAdmin), gAddr("rep3"))
	xSubmitPrice(cross(cur), userR(gAddr("rep1")), w.id, p0)
	xSubmitPrice(cross(cur), userR(gAddr("rep2")), w.id, p0*3) // liar: mean = 2*p0, +100%
	ms, _ := eng.getMarket(w.id)
	wantTrue(t, "breaker tripped", ms.OracleTripped)
	wantU(t, "last accepted price kept", ms.Price.Price, p0)
	h := uint64(runtime.ChainHeight())
	_, err := eng.oraclePrice(ms, h)
	wantErr(t, "price unusable while tripped", err, ErrOracleUnavailable)
	wantHas(t, "view reports unusable", MarketJSON(w.id, h), `"tripped":true`)
	wantHas(t, "oracle view lists both reporters", OracleJSON(w.id, h), `"fresh":true`)

	// recovery cannot succeed while the liar's observation is the only other fresh one
	xRemoveReporter(cross(cur), userR(initialAdmin), gAddr("rep2"))
	wantPanic(t, "recover with quorum 1 of 2", func() { xRecoverOracle(cross(cur), userR(initialAdmin), w.id) }, string(ErrOracleQuorum))
	// an honest replacement restores quorum; an in-band aggregate clears the trip itself
	xAddReporter(cross(cur), userR(initialAdmin), gAddr("rep4"))
	xSubmitPrice(cross(cur), userR(gAddr("rep4")), w.id, p0)
	ms, _ = eng.getMarket(w.id)
	wantTrue(t, "trip cleared by in-band quorum price", !ms.OracleTripped)
	_, err = eng.oraclePrice(ms, h)
	wantTrue(t, "price usable again", err == nil)
}

// A first price is bounded only by what reporters submit (there is no previous
// price to compare with). If it is absurd the market is unusable until a sane
// quorum trips the breaker and the administrator recovers. Pinned so the
// behaviour is visible, not hidden.
func TestOracleAbsurdFirstPriceIsRecoverableOnlyByAdmin(cur realm, t *testing.T) {
	saved := eng
	defer func() { eng = saved; noCoins() }()
	eng = newEngine(initialAdmin)
	noCoins()
	id := xCreateMarketProd(cross(cur), userR(initialAdmin), keyCTK, tCfg(), 2)
	for _, n := range []string{"rep1", "rep2", "rep3"} {
		xAddReporter(cross(cur), userR(initialAdmin), gAddr(n))
	}
	huge := uint64(10_000_000_000_000_000_000)
	for _, n := range []string{"rep1", "rep2", "rep3"} {
		xSubmitPrice(cross(cur), userR(gAddr(n)), id, huge)
	}
	ms, _ := eng.getMarket(id)
	wantU(t, "absurd first price accepted (no baseline to compare)", ms.Price.Price, huge)

	// sane prices now look like a crash: breaker trips
	for _, n := range []string{"rep1", "rep2", "rep3"} {
		xSubmitPrice(cross(cur), userR(gAddr(n)), id, p0)
	}
	ms, _ = eng.getMarket(id)
	wantTrue(t, "tripped", ms.OracleTripped)
	wantPanic(t, "non-admin cannot recover", func() { xRecoverOracle(cross(cur), userR(gAddr("rep1")), id) }, string(ErrNotAdmin))
	xRecoverOracle(cross(cur), userR(initialAdmin), id)
	ms, _ = eng.getMarket(id)
	wantU(t, "recovered to the fresh quorum median", ms.Price.Price, p0)
	wantTrue(t, "no longer tripped", !ms.OracleTripped)
	// the recovery is on the audit trail
	last := eng.audit.Size()
	wantTrue(t, "audit has entries", last > 0)
}
