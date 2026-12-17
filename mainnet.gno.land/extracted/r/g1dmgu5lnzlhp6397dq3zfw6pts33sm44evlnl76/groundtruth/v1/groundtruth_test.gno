package groundtruth

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	operator = testutils.TestAddress("operator")
	witness1 = testutils.TestAddress("witness1")
	witness2 = testutils.TestAddress("witness2")
	witness3 = testutils.TestAddress("witness3")
	watcher  = testutils.TestAddress("watcher")
)

func TestRenderEmptyState(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "No sensors registered yet"))
}

func TestMultiWitnessMedianAndL2Matrix(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(operator))

	// L2 #2 / B2: minInterval < 0 or empty sensorID aborts.
	uassert.AbortsWithMessage(t, cur, "invalid sensor parameters", func() {
		RegisterSensor(cross(cur), "", "temp_c", "mC", 0, 3)
	})
	uassert.AbortsWithMessage(t, cur, "invalid sensor parameters", func() {
		RegisterSensor(cross(cur), "bad-sensor", "temp_c", "mC", -1, 3)
	})

	RegisterSensor(cross(cur), "insulin-fridge-1", "temp_c", "mC", 0, 3)

	// L2 #1: duplicate sensor aborts.
	uassert.AbortsWithMessage(t, cur, "sensor already registered", func() {
		RegisterSensor(cross(cur), "insulin-fridge-1", "temp_c", "mC", 0, 3)
	})

	stake := chain.NewCoins(chain.NewCoin("ugnot", MinWitnessStakeUgnot))
	lowStake := chain.NewCoins(chain.NewCoin("ugnot", MinWitnessStakeUgnot-1))
	realmAddr := chain.PackageAddress("gno.land/r/g1dmgu5lnzlhp6397dq3zfw6pts33sm44evlnl76/groundtruth/v1")
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", MinWitnessStakeUgnot*3)))

	// L2 #3: witness below MinWitnessStakeUgnot aborts.
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(lowStake)
	uassert.AbortsWithMessage(t, cur, "insufficient witness stake", func() {
		RegisterWitness(cross(cur), "insulin-fridge-1", witness1)
	})

	// L2 #5: non-owner cannot Sybil-register a witness.
	testing.SetRealm(testing.NewUserRealm(watcher))
	testing.SetOriginSend(stake)
	uassert.AbortsWithMessage(t, cur, "only sensor owner may register witnesses", func() {
		RegisterWitness(cross(cur), "insulin-fridge-1", watcher)
	})

	// Owner registers 3 witnesses.
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(stake)
	RegisterWitness(cross(cur), "insulin-fridge-1", witness1)
	testing.SetOriginSend(stake)
	RegisterWitness(cross(cur), "insulin-fridge-1", witness2)
	testing.SetOriginSend(stake)
	RegisterWitness(cross(cur), "insulin-fridge-1", witness3)

	// L2 #4: duplicate witness registration aborts.
	testing.SetOriginSend(stake)
	uassert.AbortsWithMessage(t, cur, "witness already registered", func() {
		RegisterWitness(cross(cur), "insulin-fridge-1", witness1)
	})

	h := runtime.ChainHeight()

	// L2 #6: unregistered address cannot submit.
	testing.SetRealm(testing.NewUserRealm(watcher))
	uassert.AbortsWithMessage(t, cur, "caller is not a registered witness", func() {
		SubmitReading(cross(cur), "insulin-fridge-1", 4100, h, 1)
	})

	// L2 #8: future height aborts.
	testing.SetRealm(testing.NewUserRealm(witness1))
	uassert.AbortsWithMessage(t, cur, "invalid reading height", func() {
		SubmitReading(cross(cur), "insulin-fridge-1", 4100, h+1, 1)
	})

	// Witness 1 & 2 report ~4.1-4.3 C; Witness 3 lies with 15.0 C.
	res := SubmitReading(cross(cur), "insulin-fridge-1", 4100, h, 1)
	uassert.Equal(t, "OK: recorded", res)

	// L2 #10: idempotent replay.
	res = SubmitReading(cross(cur), "insulin-fridge-1", 4100, h, 1)
	uassert.Equal(t, "OK: idempotent replay", res)

	testing.SetRealm(testing.NewUserRealm(witness2))
	SubmitReading(cross(cur), "insulin-fridge-1", 4300, h, 1)

	testing.SetRealm(testing.NewUserRealm(witness3))
	SubmitReading(cross(cur), "insulin-fridge-1", 15000, h, 1)

	// L2 #20: median across 3 witnesses rejects 15.0 C outlier -> 4300 mC.
	med, count, excursions, ok := Aggregate("insulin-fridge-1", h, h, 2000, 8000)
	uassert.True(t, ok)
	uassert.Equal(t, int64(4300), med)
	uassert.Equal(t, 1, count)
	uassert.Equal(t, int64(0), excursions)

	// L2 #18 & #19: unbounded or empty Aggregate returns ok=false without panicking.
	_, _, _, okBig := Aggregate("insulin-fridge-1", 1, 1+MaxHeightWindow+10, 2000, 8000)
	uassert.False(t, okBig)
	if h > 2 {
		_, _, _, okEmpty := Aggregate("insulin-fridge-1", h-2, h-1, 2000, 8000)
		uassert.False(t, okEmpty)
	}

	// L2 #14: honest witness cannot be framed.
	uassert.AbortsWithMessage(t, cur, "no equivocation conflict recorded for slot", func() {
		DisputeEquivocation(cross(cur), "insulin-fridge-1", witness1, h)
	})

	// L2 #11: Witness 3 submits conflicting reading -> conflict stored, reading unchanged!
	testing.SetRealm(testing.NewUserRealm(witness3))
	conflictRes := SubmitReading(cross(cur), "insulin-fridge-1", 4200, h, 2)
	uassert.Equal(t, "CONFLICT_RECORDED: ready for dispute", conflictRes)

	// Verify stored reading was NOT overwritten by conflict (median still 4300).
	medAfterConflict, _, _, okAfter := Aggregate("insulin-fridge-1", h, h, 2000, 8000)
	uassert.True(t, okAfter)
	uassert.Equal(t, int64(4300), medAfterConflict)

	// L2 #12: third submission on an already-conflicted slot aborts.
	uassert.AbortsWithMessage(t, cur, "slot already has recorded conflict", func() {
		SubmitReading(cross(cur), "insulin-fridge-1", 4250, h, 3)
	})

	// L2 #15: watcher slashes Witness 3 from on-chain conflict evidence.
	testing.SetRealm(testing.NewUserRealm(watcher))
	slashRes := DisputeEquivocation(cross(cur), "insulin-fridge-1", witness3, h)
	uassert.Equal(t, "SLASHED: equivocation proven", slashRes)

	// L2 #16: disputing twice aborts.
	uassert.AbortsWithMessage(t, cur, "witness already slashed", func() {
		DisputeEquivocation(cross(cur), "insulin-fridge-1", witness3, h)
	})

	// L2 #17: slashed witness cannot submit again.
	testing.SetRealm(testing.NewUserRealm(witness3))
	uassert.AbortsWithMessage(t, cur, "witness is slashed", func() {
		SubmitReading(cross(cur), "insulin-fridge-1", 4000, h, 4)
	})

	rendered := Render("")
	uassert.True(t, strings.Contains(rendered, "SLASHED"))
	uassert.True(t, strings.Contains(rendered, "Recent Attested Series"))
}

func TestMinIntervalEnforcement(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(operator))
	RegisterSensor(cross(cur), "interval-sensor", "temp_c", "mC", 10, 1)

	stake := chain.NewCoins(chain.NewCoin("ugnot", MinWitnessStakeUgnot))
	testing.SetOriginSend(stake)
	RegisterWitness(cross(cur), "interval-sensor", witness1)

	h := runtime.ChainHeight()
	if h < 15 {
		return
	}
	testing.SetRealm(testing.NewUserRealm(witness1))
	uassert.Equal(t, "OK: recorded", SubmitReading(cross(cur), "interval-sensor", 4200, h-10, 1))
	uassert.AbortsWithMessage(t, cur, "reading violates sensor MinInterval", func() {
		SubmitReading(cross(cur), "interval-sensor", 4250, h-5, 2)
	})
	uassert.Equal(t, "OK: recorded", SubmitReading(cross(cur), "interval-sensor", 4300, h, 3))
}
