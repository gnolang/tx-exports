// Package mintmark_sponsor lets MintMark vouchers pay for Lamplighter jobs.
// A holder attaches vouchers and names a job. The vouchers are burned, their
// backing goes to the Lamplighter registry, and the registry credits the job,
// all in one transaction.
//
// Every job gets its own sub-realm address (cur.Sub("job/"+id)). The issuer of
// a series decides which jobs its vouchers may pay for, and accepts one by
// binding that address to the registry:
//
//	mintmark.AddMerchant(symbol, JobAddress(id), RegistryAddress())
//
// The issuer has to choose because the owner of a job can cancel it and keep
// its balance. If any job were accepted, someone could buy matched vouchers at
// a discount, spend them on a job of their own, and cancel it for the full
// backing. Accept a job only if you would trust its owner as a merchant.
//
// Trusting the owner is not enough. The reward goes to whoever calls Exec, and
// that can be the person who bought the vouchers at a discount: they fill the
// job, run it and keep the reward. Accept only a job whose reward is close to
// what a run costs, and which runs only when there is real work to do.
//
// This realm has no admin and no state, and it never holds GNOT.
package mintmark_sponsor

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark/v2"
	"gno.land/r/g1zjumaghw5cgzhyj46eygvd452p6the6n56dppx/lamplighter/registry/v2"
)

const (
	pkgPath = "gno.land/r/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/mintmark_sponsor/v1"

	EventJobSponsored = "MintMarkSponsorJobSponsored"
)

// Sponsor burns the vouchers of symbol attached to the call and credits their
// current value to a job. It returns the ugnot credited.
//
// If the registry refuses the credit, for example because the job has already
// run, the whole transaction aborts and the holder keeps the vouchers.
func Sponsor(cur realm, symbol string, id uint64) int64 {
	if !cur.IsCurrent() {
		panic("realm handle is not current")
	}
	if !cur.Previous().IsUserCall() {
		panic("Sponsor must be called directly by an EOA")
	}
	if !Accepts(symbol, id) {
		panic("the issuer of " + symbol + " has not accepted job " + utoa(id))
	}
	denom := mintmark.SeriesDenom(symbol)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("attach only vouchers of this series: " + denom)
	}
	units := sent[0].Amount

	// Hand the vouchers to the job's identity and redeem as that job. MintMark
	// pays the registry directly, and Credit then books exactly that amount.
	sub := cur.Sub(jobSubpath(id))
	ob := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	ob.SendCoins(cur.Address(), sub.Address(), sent)
	sb := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	paid := mintmark.RedeemWithBanker(cross(sub), sb, symbol, units)
	registry.Credit(cross(cur), id, paid)

	chain.Emit(
		EventJobSponsored,
		"job", utoa(id),
		"symbol", symbol,
		"units", strconv.FormatInt(units, 10),
		"ugnot", strconv.FormatInt(paid, 10),
		"by", cur.Previous().Address().String(),
	)
	return paid
}

// JobAddress returns the address an issuer passes to mintmark.AddMerchant to
// accept a job. Never send coins to it directly: this realm has no function
// that could return them. It panics for a job the registry does not hold, so that nobody
// accepts an id that a stranger could still register.
func JobAddress(id uint64) address {
	if !registry.Exists(id) {
		panic("the registry holds no job " + utoa(id))
	}
	return jobAddress(id)
}

// RegistryAddress returns the payout address an issuer passes to
// mintmark.AddMerchant. A job bound to any other payout is not accepted.
func RegistryAddress() address { return chain.PackageAddress(registry.Path()) }

// Accepts reports whether vouchers of symbol can pay for a job: the registry
// holds the job, and the issuer bound its address to the registry.
func Accepts(symbol string, id uint64) bool {
	return registry.Exists(id) && mintmark.HasSeries(symbol) &&
		mintmark.MerchantPayout(symbol, jobAddress(id)) == RegistryAddress()
}

func jobAddress(id uint64) address { return chain.DerivePkgSubAddr(pkgPath, jobSubpath(id)) }

func jobSubpath(id uint64) string { return "job/" + utoa(id) }

func utoa(n uint64) string { return strconv.FormatUint(n, 10) }
