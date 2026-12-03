package feed

import (
	"chain/runtime"
)

// The leading sentinel keeps this a non-crossing helper, allowing the live
// realm guard to be exercised with a synthetic realm in same-package tests.
func requireDirectUserCall(_ int, rlm realm) {
	if !rlm.IsCurrent() || !rlm.Previous().IsUserCall() {
		panic("direct user call required")
	}
}

// ClaimAdmin hands the admin seat to the first direct user caller. The seat is
// claimed exactly once and cannot be transferred or revoked, so the operator
// behind every later submitter change is fixed from the first transaction.
func ClaimAdmin(cur realm) {
	requireDirectUserCall(0, cur)
	if admin == address("") {
		admin = cur.Previous().Address()
		return
	}
	panic("admin already claimed")
}

func AddSubmitter(cur realm, submitter address) {
	requireDirectUserCall(0, cur)
	requireAdmin(cur)
	if !submitter.IsValid() {
		panic("invalid submitter address")
	}
	if submitters.Has(submitter.String()) {
		panic("submitter already registered")
	}
	submitters.Set(submitter.String(), submitter)
}

func RemoveSubmitter(cur realm, submitter address) {
	requireDirectUserCall(0, cur)
	requireAdmin(cur)
	if _, removed := submitters.Remove(submitter.String()); !removed {
		panic("submitter not registered")
	}
}

func SubmitPrice(cur realm, symbol string, value int64, decimals uint8) {
	requireDirectUserCall(0, cur)
	caller := cur.Previous().Address()
	if !submitters.Has(caller.String()) {
		panic("unregistered submitter")
	}
	if !isValidSymbol(symbol) {
		panic("invalid symbol")
	}
	if value <= 0 {
		panic("invalid value")
	}
	if decimals > maxDecimals {
		panic("invalid decimals")
	}
	storeObservation(symbol, Observation{
		Submitter: caller,
		Value:     value,
		Decimals:  decimals,
		Height:    runtime.ChainHeight(),
	})
}

func SubmitResult(cur realm, matchID string, outcome string) {
	requireDirectUserCall(0, cur)
	caller := cur.Previous().Address()
	if !submitters.Has(caller.String()) {
		panic("unregistered submitter")
	}
	if !isValidMatchID(matchID) {
		panic("invalid match id")
	}
	if !isValidOutcome(outcome) {
		panic("invalid outcome")
	}
	if results.Has(matchID) {
		panic("result already stored")
	}
	results.Set(matchID, MatchResult{
		Outcome:   outcome,
		Submitter: caller,
		Height:    runtime.ChainHeight(),
	})
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

func isValidSymbol(symbol string) bool {
	if len(symbol) == 0 || len(symbol) > maxSymbolLength {
		return false
	}
	for i := 0; i < len(symbol); i++ {
		c := symbol[i]
		if (c < 'A' || c > 'Z') && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}

func isValidMatchID(matchID string) bool {
	if len(matchID) < 4 || len(matchID) > maxMatchIDLength {
		return false
	}
	for i := 0; i < len(matchID); i++ {
		c := matchID[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' {
			return false
		}
	}
	return true
}

func isValidOutcome(outcome string) bool {
	if len(outcome) == 0 || len(outcome) > maxOutcomeLength {
		return false
	}
	for i := 0; i < len(outcome); i++ {
		c := outcome[i]
		if (c < 'a' || c > 'z') && c != '-' {
			return false
		}
	}
	return true
}

// The window holds one observation per distinct submitter. A resubmission
// replaces the submitter's entry in place; a new submitter evicts the stalest
// entry only when the window is full, never dropping it below three sources.
func storeObservation(symbol string, observation Observation) {
	book, ok := prices.Get(symbol).(PriceData)
	if !ok {
		prices.Set(symbol, PriceData{Observations: []Observation{observation}})
		return
	}
	for i := range book.Observations {
		if book.Observations[i].Submitter == observation.Submitter {
			book.Observations[i] = observation
			prices.Set(symbol, book)
			return
		}
	}
	if len(book.Observations) >= maxObservations {
		stalest := 0
		for i := 1; i < len(book.Observations); i++ {
			if book.Observations[i].Height < book.Observations[stalest].Height {
				stalest = i
			}
		}
		book.Observations = append(book.Observations[:stalest], book.Observations[stalest+1:]...)
	}
	book.Observations = append(book.Observations, observation)
	prices.Set(symbol, book)
}
