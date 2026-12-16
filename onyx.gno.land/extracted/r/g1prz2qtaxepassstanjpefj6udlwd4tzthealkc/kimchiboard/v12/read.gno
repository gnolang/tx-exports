package kimchiboard

import (
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
)

// Read functions for other realms. They return plain values (never pointers
// into this realm's state) and only ever expose confirmed rounds, so a
// consumer cannot act on a round that a single reporter wrote alone.
//
// A confirmed round can still change until it ends: a later report in the
// same round moves its medians. A consumer that needs a final value waits
// until block time reaches RoundTime(round+1), as Kimchi Call does.

// Assets returns the tracked symbols, comma separated.
func Assets() string { return strings.Join(assets[:], ",") }

// Quorum returns how many reports confirm a round.
func Quorum() int { return quorum }

// KeepRounds returns how many rounds the history keeps.
func KeepRounds() int { return keepRounds }

// LatestRound returns the id of the newest confirmed round, or 0.
func LatestRound() int64 { return latestConfirmed }

// RoundTime returns the start of a round in unix seconds.
func RoundTime(id int64) int64 { return id * RoundSeconds }

func confirmedRound(id int64) (*Round, bool) {
	rd, found := loadSummary(id)
	if !found || !rd.Confirmed {
		return nil, false
	}
	return rd, true
}

// PremiumAt returns the kimchi premium in ppm (10_000 = 1%) of asset on
// venue ("upbit" or "bithumb") in a confirmed round. ok is false when the
// round is unknown, pruned, not confirmed, or the asset or venue is unknown.
func PremiumAt(asset, venue string, round int64) (ppm int64, ok bool) {
	i := assetIndex(asset)
	if i < 0 {
		return 0, false
	}
	rd, found := confirmedRound(round)
	if !found {
		return 0, false
	}
	switch venue {
	case VenueUpbit:
		return rd.UpbitPPM[i], true
	case VenueBithumb:
		return rd.BithumbPPM[i], true
	}
	return 0, false
}

// CoinPremiumAt returns the coin's own premium in a confirmed round: the
// won price against the dollar price converted at the Upbit USDT price
// instead of the USD/KRW rate. It leaves out the dollar premium, so it shows
// how much of the kimchi premium belongs to the coin itself.
func CoinPremiumAt(asset, venue string, round int64) (ppm int64, ok bool) {
	i := assetIndex(asset)
	if i < 0 {
		return 0, false
	}
	rd, found := confirmedRound(round)
	if !found {
		return 0, false
	}
	return coinPremium(rd, i, venue)
}

// coinPremium is CoinPremiumAt on a round already loaded.
func coinPremium(rd *Round, i int, venue string) (int64, bool) {
	won := rd.Med[i].Upbit
	if venue == VenueBithumb {
		won = rd.Med[i].Bithumb
	} else if venue != VenueUpbit {
		return 0, false
	}
	// USDT is in KRWScale; KimchiPPM takes the rate in FXScale
	p, err := kimchi.KimchiPPM(won, rd.Med[i].USD, rd.USDT*(kimchi.FXScale/kimchi.KRWScale))
	if err != nil {
		return 0, false
	}
	return p, true
}

// Premium returns the premium of asset on venue in the newest confirmed
// round, with that round's id and the block time of its last report, so the
// caller can check freshness (for example with kimchi.Fresh).
func Premium(asset, venue string) (ppm int64, round int64, updated int64, ok bool) {
	ppm, ok = PremiumAt(asset, venue, latestConfirmed)
	if !ok {
		return 0, 0, 0, false
	}
	rd, _ := confirmedRound(latestConfirmed)
	return ppm, latestConfirmed, rd.Updated, true
}

// FinalPremium is Premium for the newest confirmed round that has ended, so
// no later report can change the value it returns. Use it when the value
// decides something; Premium is the freshest number for display.
func FinalPremium(asset, venue string) (ppm int64, round int64, updated int64, ok bool) {
	now := time.Now().Unix()
	for i := len(order) - 1; i >= 0; i-- {
		id := order[i]
		if RoundTime(id+1) > now {
			continue // still in progress
		}
		rd, found := confirmedRound(id)
		if !found {
			continue
		}
		p, ok := PremiumAt(asset, venue, id)
		if !ok {
			return 0, 0, 0, false
		}
		return p, id, rd.Updated, true
	}
	return 0, 0, 0, false
}

// ReporterState returns whether addr is a registered reporter, active, and
// benched (left out of the medians after repeated starred reports).
func ReporterState(addr address) (known, active, benched bool) {
	v := reporters.Get(addr.String())
	if v == nil {
		return false, false, false
	}
	r := v.(*Reporter)
	return true, r.Active, r.Benched
}

// Prices returns the median prices of asset in a confirmed round: Upbit and
// Bithumb in won (KRWScale), abroad in dollars (USDScale), and the USD/KRW
// rate (FXScale).
func Prices(asset string, round int64) (upbit, bithumb, usd, fx int64, ok bool) {
	i := assetIndex(asset)
	if i < 0 {
		return 0, 0, 0, 0, false
	}
	rd, found := confirmedRound(round)
	if !found {
		return 0, 0, 0, 0, false
	}
	m := rd.Med[i]
	return m.Upbit, m.Bithumb, m.USD, rd.FX, true
}

// USDTPremium returns how far USDT on Upbit sits above the USD/KRW rate in
// a confirmed round, in ppm. Part of every coin's kimchi premium is this
// dollar premium; the rest is the coin's own.
func USDTPremium(round int64) (ppm int64, ok bool) {
	rd, found := confirmedRound(round)
	if !found {
		return 0, false
	}
	return rd.USDTPPM, true
}

// ReportCount returns how many reports a round has, confirmed or not.
func ReportCount(round int64) int {
	rd, found := loadRound(round)
	if !found {
		return 0
	}
	return rd.NReports
}
