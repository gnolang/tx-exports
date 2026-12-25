package mintmark_keeper

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

const (
	keeperPath = "gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark_keeper/v1"
	backing    = int64(1000)
	units      = int64(100)
	decay      = int64(1000) // blocks from full value to the 60% floor
)

var (
	registryAddr = chain.PackageAddress(registry.Path())
	issuer       = testutils.TestAddress("keeper_issuer")
	commons      = testutils.TestAddress("keeper_commons")
	patron       = testutils.TestAddress("keeper_patron")
	lighter      = testutils.TestAddress("keeper_lighter")
	thief        = testutils.TestAddress("keeper_thief")
)

func ugnotOf(addr address) int64 { return banker.NewReadonlyBanker().GetCoin(addr, "ugnot") }

func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

// newDemurrageSeries creates a series that loses 40% over decay blocks, and
// mints units notes of it with full backing.
func newDemurrageSeries(cur realm, symbol string) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuer))
	mintmark.CreateSeries(cross(cur), symbol, "Keeper Note", uint8(banknote.ModeDemurrage), backing, decay, 6000, 0, 1000, false, commons)

	shop := "gno.land/r/test/shop"
	testing.SetRealm(testing.NewCodeRealm(shop))
	testing.IssueCoins(chain.PackageAddress(shop), ugnot(units*backing))
	mintmark.MintWithBanker(cross(cur), banker.NewBanker(banker.BankerTypeRealmSend, cur), symbol, units, patron)
}

func open(cur realm, symbol string, interval, reward, minSweep int64) uint64 {
	testing.SetRealm(testing.NewUserRealm(operator))
	return Open(cross(cur), symbol, 0, interval, reward, minSweep)
}

// fund adds oil the way a realm does. Fund accepts only a direct wallet call,
// which a test helper cannot make.
func fund(cur realm, id uint64, amount int64) {
	testing.IssueCoins(registryAddr, ugnot(amount))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/patron"))
	registry.Credit(cross(cur), id, amount)
}

func TestOnlyTheOperatorOpensAndCloses(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "kauth")
	uassert.True(t, strings.Contains(Render(""), "No job is open"))

	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "only the operator can do this", func() {
		Open(cross(cur), "kauth", 0, 0, RewardWhileListFills, 1)
	})

	id := open(cur, "kauth", 0, RewardWhileListFills, 500)
	uassert.True(t, registry.Exists(id))
	uassert.Equal(t, keeperPath, registry.Owner(id))
	uassert.Equal(t, RewardWhileListFills, registry.Reward(id))
	symbol, minSweep, ok := JobInfo(id)
	uassert.Equal(t, "kauth", symbol)
	uassert.Equal(t, int64(500), minSweep)
	uassert.True(t, ok)

	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "only the operator can do this", func() { Close(cross(cur), id) })
	uassert.True(t, registry.Exists(id))

	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), id)
	uassert.False(t, registry.Exists(id))
	_, _, ok = JobInfo(id)
	uassert.False(t, ok)
	uassert.AbortsWithMessage(t, cur, "not a job of this keeper", func() { Close(cross(cur), id) })
}

func TestOpenRejectsBadParameters(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "kparam")
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "unknown series: nope", func() {
		Open(cross(cur), "nope", 0, 0, RewardWhileListFills, 1)
	})
	// With 0, a run that moves nothing would count as a success and be paid.
	for _, bad := range []int64{0, -1} {
		uassert.AbortsWithMessage(t, cur, "minSweep must be positive", func() {
			Open(cross(cur), "kparam", 0, 0, RewardWhileListFills, bad)
		})
	}
	uassert.Equal(t, 0, jobs.Size())
}

// Anyone can send GNOT to a vault to reach minSweep. In a repeating job that
// must never cost less than the reward it unlocks.
func TestRepeatingJobSweepsAtLeastItsReward(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "krepeat")
	const reward = RewardOnceListFull
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.AbortsWithMessage(t, cur, "a repeating job needs minSweep of at least its reward", func() {
		Open(cross(cur), "krepeat", 0, 3600, reward, reward-1)
	})
	uassert.Equal(t, 0, jobs.Size())

	once := open(cur, "krepeat", 0, reward, 1)
	repeating := open(cur, "krepeat", 3600, reward, reward)
	fund(cur, repeating, reward)

	// Nothing has decayed, so the whole sweep is what the runner sent.
	testing.IssueCoins(mintmark.SeriesSubAddr("krepeat"), ugnot(reward))
	testing.SetRealm(testing.NewUserRealm(lighter))
	registry.Exec(cross(cur), repeating)
	uassert.Equal(t, reward, ugnotOf(commons))
	uassert.Equal(t, reward, ugnotOf(lighter))

	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), once)
	Close(cross(cur), repeating)
}

// A stranger runs the job: the commons gets the decayed value and the stranger
// gets the reward. A repeating job then waits for its next slot.
func TestStrangerSweepsTheCommons(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "kgood")
	reward := units * backing / 5
	id := open(cur, "kgood", 3600, reward, reward)
	uassert.True(t, strings.Contains(Render(""), "Out of oil"))
	fund(cur, id, 2*reward)

	testing.SkipHeights(decay / 2) // half way to the floor: 20% has decayed
	uassert.True(t, strings.Contains(Render(""), "Due now"))
	uassert.Equal(t, int64(0), ugnotOf(commons))

	testing.SetRealm(testing.NewUserRealm(lighter))
	registry.Exec(cross(cur), id)
	uassert.Equal(t, units*backing/5, ugnotOf(commons))
	uassert.Equal(t, reward, ugnotOf(lighter))
	uassert.Equal(t, reward, registry.Balance(id))
	uassert.False(t, registry.IsDue(id))
	uassert.True(t, strings.Contains(Render(""), "Next due at Unix time"))

	uassert.AbortsWithMessage(t, cur, "job is not due yet", func() { registry.Exec(cross(cur), id) })

	// Closing returns the unspent oil to the operator, not to the caller's pick.
	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), id)
	uassert.Equal(t, reward, ugnotOf(operator))
}

// The live test uses a job that runs once and is closed afterwards.
func TestOneShotJob(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "konce")
	id := open(cur, "konce", 0, RewardOnceListFull, 1)
	fund(cur, id, RewardOnceListFull)
	testing.SkipHeights(10)

	testing.SetRealm(testing.NewUserRealm(lighter))
	registry.Exec(cross(cur), id)
	uassert.Equal(t, RewardOnceListFull, ugnotOf(lighter))
	uassert.True(t, registry.Done(id))
	uassert.True(t, strings.Contains(Render(""), "Finished"))

	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), id)
	uassert.False(t, registry.Exists(id))
	uassert.Equal(t, int64(0), ugnotOf(operator))
}

// A direct call to the callback by anything but the registry moves nothing.
func TestCallbackRefusesOtherCallers(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "kcall")
	id := open(cur, "kcall", 0, RewardOnceListFull, 1)
	testing.SkipHeights(10)

	const refused = "only the lamplighter registry may call this"
	testing.SetRealm(testing.NewUserRealm(operator))
	uassert.ErrorContains(t, sweep(cross(cur), id), refused)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/impostor"))
	uassert.ErrorContains(t, sweep(cross(cur), id), refused)

	testing.SetRealm(testing.NewCodeRealm(registry.Path()))
	uassert.ErrorContains(t, sweep(cross(cur), id+1), "not a job of this keeper")
	uassert.Equal(t, int64(0), ugnotOf(commons))

	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), id)
}

// The threshold is inclusive: exactly minSweep is enough.
func TestThreshold(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "kmin")
	testing.SkipHeights(decay / 4) // 10% has decayed
	accrued := units * backing / 10
	tooHigh := open(cur, "kmin", 0, RewardOnceListFull, accrued+1)
	exact := open(cur, "kmin", 0, RewardOnceListFull, accrued)

	// This calls the callback directly, so the transfer below is not undone.
	// The run through Exec is the last test, and a real chain is covered by
	// scripts/verify_local_gnodev.sh.
	vault := mintmark.SeriesSubAddr("kmin")
	testing.SetRealm(testing.NewCodeRealm(registry.Path()))
	uassert.ErrorContains(t, sweep(cross(cur), tooHigh), "too little to sweep yet")
	testing.IssueCoins(vault, ugnot(accrued))
	uassert.NoError(t, sweep(cross(cur), exact))

	testing.SetRealm(testing.NewUserRealm(operator))
	Close(cross(cur), tooHigh)
	Close(cross(cur), exact)
}

// A run that would move too little aborts, so the runner is not paid.
//
// This test is last because the run aborts part way. On chain that reverts the
// transaction; the test runtime reverts nothing and keeps the registry locked.
func TestTooLittleAbortsTheRun(cur realm, t *testing.T) {
	newDemurrageSeries(cur, "klow")
	id := open(cur, "klow", 0, RewardWhileListFills, units*backing)
	fund(cur, id, RewardWhileListFills)
	testing.SkipHeights(10)
	uassert.True(t, registry.IsDue(id))

	testing.SetRealm(testing.NewUserRealm(lighter))
	uassert.AbortsWithMessage(t, cur, "job failed: too little to sweep yet", func() {
		registry.Exec(cross(cur), id)
	})
	uassert.Equal(t, int64(0), ugnotOf(lighter))
}
