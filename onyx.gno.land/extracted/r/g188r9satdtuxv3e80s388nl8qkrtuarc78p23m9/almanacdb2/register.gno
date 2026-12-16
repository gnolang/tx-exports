package almanacdb2

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// Register seeds a new series with initial funding. Anyone can register an
// unused slug; the creator is the series' sole keeper (only the creator
// may Submit, preventing first-print race poisoning) and may CloseSeries
// to reclaim the unspent reserve. The realm derives Creator from the authenticated signer,
// Deposit = Paid = actual attached ugnot, Claimed = 0, Next = 1,
// LatestTime = 0. Registrants cannot set counters: Register takes no
// counter arguments.
//
// Funding: a single ugnot denomination of at least
// almanactypes_v1.RegistrationMinDeposit (5,000,000) ugnot must be
// attached; all attached ugnot is credited.
func Register(cur realm, id, title, sourceName, sourceURL, unit string,
	decimal, rangeMin, rangeMax, periodSec, maxAgeSec int64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("almanac: Register requires a direct user call")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 ||
		coins[0].Denom != almanactypes_v1.DenomUgnot ||
		coins[0].Amount < almanactypes_v1.RegistrationMinDeposit {
		panic("almanac: Register requires a single ugnot send of at least 5000000ugnot")
	}
	if reason := almanactypes_v1.CheckSeriesSpec(id, title, sourceName, sourceURL,
		unit, decimal, rangeMin, rangeMax, periodSec, maxAgeSec); reason != "" {
		panic("almanac: Register: " + reason)
	}
	if journal.Has(almanactypes_v1.KeySeries(id)) {
		panic("almanac: series already registered")
	}
	amount := coins[0].Amount
	s := almanactypes_v1.Series{
		Spec: almanactypes_v1.SeriesSpec{
			ID:         id,
			Title:      title,
			SourceName: sourceName,
			SourceURL:  sourceURL,
			Unit:       unit,
			Decimal:    decimal,
			RangeMin:   rangeMin,
			RangeMax:   rangeMax,
			PeriodSec:  periodSec,
			MaxAgeSec:  maxAgeSec,
		},
		Creator:    cur.Previous().Address(),
		Deposit:    amount,
		Paid:       amount,
		Claimed:    0,
		Next:       1,
		LatestTime: 0,
	}
	saveSeries(s)
	totalPaid += amount
}
