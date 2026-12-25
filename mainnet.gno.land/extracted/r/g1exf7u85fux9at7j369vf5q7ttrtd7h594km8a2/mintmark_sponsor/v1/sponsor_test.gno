package mintmark_sponsor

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
	jobOwner = "gno.land/r/test/jobowner"
	backing  = int64(1000)
	reward   = int64(5000)
)

var (
	self    = chain.PackageAddress(pkgPath)
	issuer  = testutils.TestAddress("sponsor_issuer")
	holder  = testutils.TestAddress("sponsor_holder")
	lighter = testutils.TestAddress("sponsor_lighter")
	thief   = testutils.TestAddress("sponsor_thief")
)

func balance(addr address, denom string) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denom)
}

func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

func noop(cur realm, id uint64) error { return nil }

// newJob registers a job for jobOwner. Balances are emptied before each test
// while the registry's books are not, so it first puts back the oil they hold.
func newJob(cur realm, interval int64) uint64 {
	if missing := -registry.Unaccounted(); missing > 0 {
		testing.IssueCoins(RegistryAddress(), ugnot(missing))
	}
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewCodeRealm(jobOwner))
	return registry.Register(cross(cur), "test job", 0, interval, reward, noop)
}

// newVouchers creates a matched, merchant-only series and gives units of it to
// holder, who paid half of the backing. It returns the voucher denom.
func newVouchers(cur realm, symbol string, units int64) string {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuer))
	denom := mintmark.CreateSeries(cross(cur), symbol, "Oil Voucher", uint8(banknote.ModeCoFunded), backing, 1000, 0, 5000, 1000, true, "")

	shop := "gno.land/r/test/shop"
	testing.SetRealm(testing.NewCodeRealm(shop))
	testing.IssueCoins(chain.PackageAddress(shop), ugnot(units*backing))
	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mintmark.TopUpMatchPoolWithBanker(cross(cur), rb, symbol, units*backing/2)
	mintmark.CoFundMintWithBanker(cross(cur), rb, symbol, units, holder)
	return denom
}

func accept(cur realm, symbol string, id uint64, payout address) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(issuer))
	mintmark.AddMerchant(cross(cur), symbol, JobAddress(id), payout)
}

// attachCoins models the holder attaching coins to a call: they leave the holder
// and arrive at this realm.
func attachCoins(coins chain.Coins) {
	for _, c := range coins {
		testing.IssueCoins(holder, chain.Coins{chain.Coin{Denom: c.Denom, Amount: -c.Amount}})
	}
	testing.IssueCoins(self, coins)
	// Overriding the realm with a code realm also moves the -send recipient,
	// so point it back at this realm after the setup ran as another one.
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
	testing.SetOriginSend(coins)
	testing.SetOriginSpend(nil)
}

func vouchers(denom string, units int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(denom, units))
}

// Vouchers become oil, and a stranger then runs the job and is paid with it.
func TestVouchersPayForAJob(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	denom := newVouchers(cur, "sgood", 20)
	uassert.False(t, Accepts("sgood", id))
	accept(cur, "sgood", id, RegistryAddress())
	uassert.True(t, Accepts("sgood", id))

	attachCoins(vouchers(denom, 12))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.Equal(t, 12*backing, Sponsor(cross(cur), "sgood", id))

	uassert.Equal(t, 12*backing, registry.Balance(id))
	uassert.Equal(t, 12*backing, balance(RegistryAddress(), "ugnot"))
	uassert.Equal(t, int64(0), registry.Unaccounted())
	uassert.Equal(t, int64(8), balance(holder, denom))
	uassert.Equal(t, int64(8), banker.NewReadonlyBanker().TotalCoin(denom), "spent vouchers are burned")
	for _, addr := range []address{self, JobAddress(id)} {
		uassert.Equal(t, int64(0), balance(addr, "ugnot"))
		uassert.Equal(t, int64(0), balance(addr, denom))
	}

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(lighter))
	registry.Exec(cross(cur), id)
	uassert.Equal(t, reward, balance(lighter, "ugnot"))
	uassert.Equal(t, 12*backing-reward, registry.Balance(id))
}

// Demurrage vouchers credit what they are worth now, not their face value.
func TestDemurrageVouchersCreditCurrentValue(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	testing.SetRealm(testing.NewUserRealm(issuer))
	commons := testutils.TestAddress("sponsor_commons")
	denom := mintmark.CreateSeries(cross(cur), "sdem", "Oil Freigeld", uint8(banknote.ModeDemurrage), backing, 1000, 6000, 0, 1000, false, commons)
	shop := "gno.land/r/test/shop"
	testing.SetRealm(testing.NewCodeRealm(shop))
	testing.IssueCoins(chain.PackageAddress(shop), ugnot(10*backing))
	mintmark.MintWithBanker(cross(cur), banker.NewBanker(banker.BankerTypeRealmSend, cur), "sdem", 10, holder)
	accept(cur, "sdem", id, RegistryAddress())

	testing.SkipHeights(500) // half way to the 60% floor
	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.Equal(t, int64(8000), Sponsor(cross(cur), "sdem", id))
	uassert.Equal(t, int64(8000), registry.Balance(id))
	uassert.Equal(t, int64(2000), balance(commons, "ugnot"))
	uassert.Equal(t, int64(0), registry.Unaccounted())
}

// Accepting one job does not accept another, so a holder cannot turn matched
// vouchers into GNOT by paying for a job of their own and cancelling it.
func TestOnlyAcceptedJobs(cur realm, t *testing.T) {
	accepted := newJob(cur, 3600)
	denom := newVouchers(cur, "sjobs", 10)
	accept(cur, "sjobs", accepted, RegistryAddress())
	own := newJob(cur, 3600)

	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "the issuer of sjobs has not accepted job "+utoa(own), func() {
		Sponsor(cross(cur), "sjobs", own)
	})
	uassert.Equal(t, int64(0), registry.Balance(own))

	// Only the issuer can accept a job, and the issuer can take it back.
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(thief))
	uassert.AbortsWithMessage(t, cur, "only series issuer can add merchants", func() {
		mintmark.AddMerchant(cross(cur), "sjobs", JobAddress(own), RegistryAddress())
	})
	testing.SetRealm(testing.NewUserRealm(issuer))
	mintmark.RemoveMerchant(cross(cur), "sjobs", JobAddress(accepted))
	uassert.False(t, Accepts("sjobs", accepted))
}

// If the issuer binds any payout but the registry, nothing would arrive there
// to credit, so the call stops before a voucher is burned.
func TestPayoutMustBeTheRegistry(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	denom := newVouchers(cur, "spay", 10)
	accept(cur, "spay", id, thief)
	uassert.False(t, Accepts("spay", id))

	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "the issuer of spay has not accepted job "+utoa(id), func() {
		Sponsor(cross(cur), "spay", id)
	})
	uassert.Equal(t, int64(10), banker.NewReadonlyBanker().TotalCoin(denom))
}

func TestOnlyVouchersOfTheSeries(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	denom := newVouchers(cur, "sdenom", 10)
	other := newVouchers(cur, "sother", 10)
	accept(cur, "sdenom", id, RegistryAddress())
	testing.IssueCoins(holder, ugnot(10))

	for _, sent := range []chain.Coins{
		nil,
		ugnot(5),
		vouchers(other, 5),
		chain.NewCoins(chain.NewCoin(denom, 5), chain.NewCoin("ugnot", 5)),
	} {
		attachCoins(sent)
		testing.SetRealm(testing.NewUserRealm(holder))
		uassert.AbortsWithMessage(t, cur, "attach only vouchers of this series: "+denom, func() {
			Sponsor(cross(cur), "sdenom", id)
		})
	}
	uassert.Equal(t, int64(0), registry.Balance(id))
}

// A realm in between could keep the caller's coins, so only wallets may call.
func TestRealmsCannotCall(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	denom := newVouchers(cur, "srealm", 10)
	accept(cur, "srealm", id, RegistryAddress())
	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/middleman"))
	uassert.AbortsWithMessage(t, cur, "Sponsor must be called directly by an EOA", func() {
		Sponsor(cross(cur), "srealm", id)
	})
}

func TestUnknownAndCancelledJobs(cur realm, t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "the registry holds no job 999999", func() { JobAddress(999999) })
	uassert.False(t, Accepts("sgood", 999999))

	id := newJob(cur, 3600)
	uassert.False(t, Accepts("nosuchseries", id))
	denom := newVouchers(cur, "sgone", 10)
	accept(cur, "sgone", id, RegistryAddress())
	testing.SetRealm(testing.NewCodeRealm(jobOwner))
	registry.Cancel(cross(cur), id, thief)
	uassert.False(t, Accepts("sgone", id))

	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "the issuer of sgone has not accepted job "+utoa(id), func() {
		Sponsor(cross(cur), "sgone", id)
	})
}

// The registry's own rules still apply: a job that runs once holds one reward.
// On chain these aborts undo the burn too; the test runtime does not revert,
// so scripts/verify_local_gnodev.sh checks that part on a real node.
func TestRegistryRefusalAborts(cur realm, t *testing.T) {
	id := newJob(cur, 0)
	denom := newVouchers(cur, "sonce", 20)
	accept(cur, "sonce", id, RegistryAddress())

	attachCoins(vouchers(denom, 5))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.Equal(t, reward, Sponsor(cross(cur), "sonce", id))
	attachCoins(vouchers(denom, 5))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "a job that runs once holds one reward, 5000 ugnot", func() {
		Sponsor(cross(cur), "sonce", id)
	})
	uassert.Equal(t, reward, registry.Balance(id))

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(lighter))
	registry.Exec(cross(cur), id)
	attachCoins(vouchers(denom, 5))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "job has already run", func() { Sponsor(cross(cur), "sonce", id) })
}

func TestExpiredVouchersAreRefused(cur realm, t *testing.T) {
	id := newJob(cur, 3600)
	denom := newVouchers(cur, "slate", 10)
	accept(cur, "slate", id, RegistryAddress())
	testing.SkipHeights(1000)
	attachCoins(vouchers(denom, 10))
	testing.SetRealm(testing.NewUserRealm(holder))
	uassert.AbortsWithMessage(t, cur, "series has expired", func() { Sponsor(cross(cur), "slate", id) })
	uassert.Equal(t, int64(0), registry.Balance(id))
}

func TestRender(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render(""), "# MintMark Sponsor"))
	id := newJob(cur, 3600)
	page := Render("job/" + utoa(id))
	uassert.True(t, strings.Contains(page, JobAddress(id).String()))
	uassert.True(t, strings.Contains(page, RegistryAddress().String()))
	uassert.True(t, strings.Contains(page, jobOwner))
	uassert.True(t, strings.Contains(page, "Before you accept"))
	uassert.True(t, strings.Contains(page, "Do not send GNOT to the merchantAddr"))
	for _, bad := range []string{"job/999999", "job/x", "job/-1"} {
		uassert.True(t, strings.Contains(Render(bad), "No such job"))
	}
}
